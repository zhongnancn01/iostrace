import Foundation
import SwiftData
import Observation

@Observable
@MainActor
final class TraceViewModel {
    enum Phase: Equatable {
        case idle, resolving, running, finished
        case failed(String)
    }

    var host = ""
    private(set) var phase: Phase = .idle
    private(set) var queriedHost = ""
    private(set) var dns: DNSInfo?
    private(set) var target: IPAddress?
    private(set) var targetGeo: IPInfo?
    private(set) var origin: IPInfo?
    private(set) var hops: [TraceHop] = []
    private(set) var reachedTTL: Int?
    /// 追踪过程中的异常提示（例如疑似 VPN 接管导致每跳相同）
    private(set) var warning: String?
    /// 诊断日志（原始回包摘要）
    private(set) var debugLog: [String] = []
    private(set) var startDate: Date?
    private(set) var endDate: Date?
    private(set) var maxHops = 30
    private(set) var probesPerHop = 3
    private(set) var method: TraceMethod = .icmp

    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var session = UUID()
    @ObservationIgnored private var persistedSession: UUID?
    @ObservationIgnored private var lookedUp: Set<String> = []
    @ObservationIgnored private var hostnameCache: [String: String] = [:]
    @ObservationIgnored private var geoCache: [String: IPInfo] = [:]

    var isRunning: Bool { phase == .resolving || phase == .running }

    /// 进度（0...1）
    var progress: Double {
        if phase == .finished { return 1 }
        let total = Double(reachedTTL ?? maxHops)
        let done = Double(hops.filter(\.isComplete).count)
        return total > 0 ? min(1, done / total) : 0
    }

    var duration: TimeInterval? {
        guard let startDate else { return nil }
        return (endDate ?? Date()).timeIntervalSince(startDate)
    }

    var snapshot: TraceSnapshot? {
        guard let target, let startDate, !hops.isEmpty else { return nil }
        return TraceSnapshot(target: queriedHost, address: target, dns: dns, origin: origin, hops: hops,
                             reached: reachedTTL != nil && hops.last?.isDestination == true,
                             startDate: startDate, endDate: endDate ?? Date(),
                             maxHops: maxHops, probesPerHop: probesPerHop, method: method)
    }

    func start(settings: AppSettings, network: NetworkMonitor, context: ModelContext) {
        let input = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !input.isEmpty else { return }
        if isRunning { persist(settings: settings, context: context) }
        task?.cancel()

        let id = UUID()
        session = id
        settings.addRecent(input)
        queriedHost = TargetResolver.sanitize(input)
        dns = nil
        target = nil
        targetGeo = nil
        hops = []
        reachedTTL = nil
        warning = nil
        debugLog = ["PingTrace 诊断日志 \(Date().formatted(date: .numeric, time: .standard))",
                    "输入: \(input)  网络: \(network.interfaceName) \(network.stackDescription)  VPN: \(network.isVPNActive ? "是" : "否")"]
        lookedUp = []
        startDate = Date()
        endDate = nil
        phase = .resolving

        let resolver = settings.resolver
        let preference = settings.ipPreference
        let config = settings.traceConfig
        let hasIPv6 = network.hasIPv6
        let geoEnabled = settings.geoEnabled
        let resolvePTR = settings.resolvePTR
        let token = settings.ipinfoToken
        maxHops = config.maxHops
        probesPerHop = config.probesPerHop
        method = config.method

        if geoEnabled && origin == nil {
            Task {
                if let info = try? await IPInfoService.shared.myInfo(token: token) { self.origin = info }
            }
        }

        task = Task {
            do {
                let (ip, info) = try await TargetResolver.resolve(input, resolver: resolver,
                                                                  preference: preference, hasIPv6: hasIPv6)
                guard session == id, !Task.isCancelled else { return }
                target = ip
                dns = info
                phase = .running
                debugLog.append("解析结果: \(ip.string) (\(ip.family.displayName))" + (info.map { " DNS=\($0.server) 全部=\($0.addresses.map(\.string).joined(separator: ","))" } ?? ""))
                if geoEnabled {
                    Task {
                        let g = await IPInfoService.shared.lookup(ip, token: token)
                        if self.session == id { self.targetGeo = g }
                    }
                }

                for try await event in TracerouteEngine.run(target: ip, config: config) {
                    guard session == id else { break }
                    handle(event, resolver: resolver, geoEnabled: geoEnabled, resolvePTR: resolvePTR, token: token)
                }
                guard session == id else { return }
                endDate = Date()
                phase = .finished
            } catch {
                guard session == id else { return }
                endDate = Date()
                phase = Task.isCancelled ? .finished : .failed(error.localizedDescription)
            }
            persist(settings: settings, context: context)
        }
    }

    func stop() {
        task?.cancel()
        if phase == .resolving { phase = .idle }
    }

    // MARK: - 事件处理

    private func handle(_ event: TraceEvent, resolver: DNSResolver, geoEnabled: Bool, resolvePTR: Bool, token: String) {
        switch event {
        case .probe(let ttl, let index, let probe):
            if let reachedTTL, ttl > reachedTTL { return }
            let i = hopIndex(for: ttl)
            guard index < hops[i].probes.count else { return }
            hops[i].probes[index] = probe
            if let ip = probe.from {
                enrich(hopAt: i, ip: ip)
                lookup(ip, resolver: resolver, geoEnabled: geoEnabled, resolvePTR: resolvePTR, token: token)
            }
            if probe.kind == .echoReply || probe.kind == .unreachable {
                markReached(ttl)
            }
        case .reached(let ttl):
            markReached(ttl)
        case .log(let line):
            debugLog.append(line)
        case .stalled(let ttl, let responder):
            hops.removeAll { $0.ttl > ttl }
            warning = "连续 \(TracerouteEngine.stallThreshold) 跳都由 \(responder.string) 回应，结果异常，已自动停止。"
                + "请点右上角的诊断按钮（瓢虫图标），复制日志后发给开发者。"
        }
    }

    private func markReached(_ ttl: Int) {
        let finalTTL = min(reachedTTL ?? ttl, ttl)
        reachedTTL = finalTTL
        hops.removeAll { $0.ttl > finalTTL }
    }

    private func hopIndex(for ttl: Int) -> Int {
        if let i = hops.firstIndex(where: { $0.ttl == ttl }) { return i }
        // 补齐中间缺失的跳，保证列表连续
        let start = (hops.last?.ttl ?? 0) + 1
        if ttl >= start {
            for t in start...ttl { hops.append(TraceHop(ttl: t, probeCount: probesPerHop)) }
            return hops.count - 1
        }
        let hop = TraceHop(ttl: ttl, probeCount: probesPerHop)
        let insertAt = hops.firstIndex(where: { $0.ttl > ttl }) ?? hops.count
        hops.insert(hop, at: insertAt)
        return insertAt
    }

    private func enrich(hopAt i: Int, ip: IPAddress) {
        if let name = hostnameCache[ip.string] { hops[i].hostnames[ip.string] = name }
        if let geo = geoCache[ip.string] { hops[i].geo[ip.string] = geo }
    }

    private func lookup(_ ip: IPAddress, resolver: DNSResolver, geoEnabled: Bool, resolvePTR: Bool, token: String) {
        guard lookedUp.insert(ip.string).inserted else { return }
        let id = session
        if resolvePTR {
            Task {
                guard let name = await resolver.reverse(ip), self.session == id else { return }
                self.hostnameCache[ip.string] = name
                for i in self.hops.indices where self.hops[i].responders.contains(ip) {
                    self.hops[i].hostnames[ip.string] = name
                }
            }
        }
        if geoEnabled {
            Task {
                guard let info = await IPInfoService.shared.lookup(ip, token: token), self.session == id else { return }
                self.geoCache[ip.string] = info
                for i in self.hops.indices where self.hops[i].responders.contains(ip) {
                    self.hops[i].geo[ip.string] = info
                }
            }
        }
    }

    private func persist(settings: AppSettings, context: ModelContext) {
        guard settings.saveHistory, persistedSession != session, let snapshot,
              let record = SessionRecord.make(from: snapshot) else { return }
        persistedSession = session
        context.insert(record)
        try? context.save()
    }
}
