import Foundation
import SwiftData
import Observation

@Observable
@MainActor
final class PingViewModel {
    enum Phase: Equatable {
        case idle, resolving, running, finished
        case failed(String)
    }

    var host = ""
    private(set) var phase: Phase = .idle
    private(set) var queriedHost = ""
    private(set) var dns: DNSInfo?
    private(set) var target: IPAddress?
    private(set) var geo: IPInfo?
    private(set) var replies: [PingReply] = []
    private(set) var startDate: Date?
    private(set) var payloadSize = 56
    private(set) var ttl = 64
    private(set) var mode: PingMode = .icmp
    private(set) var port: UInt16 = 443

    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var session = UUID()
    @ObservationIgnored private var persistedSession: UUID?

    var isRunning: Bool { phase == .resolving || phase == .running }
    var stats: PingStats { PingStats(replies: replies) }

    var snapshot: PingSnapshot? {
        guard let target, let startDate, !replies.isEmpty else { return nil }
        return PingSnapshot(target: queriedHost, address: target, dns: dns, geo: geo, replies: replies,
                            startDate: startDate, payloadSize: payloadSize, ttl: ttl,
                            mode: mode, port: mode == .tcp ? Int(port) : nil)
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
        replies = []
        dns = nil
        target = nil
        geo = nil
        startDate = Date()
        phase = .resolving

        let resolver = settings.resolver
        let preference = settings.ipPreference
        var config = settings.pingConfig
        if config.mode == .tcp, let explicit = TargetResolver.explicitPort(input), explicit > 0 {
            config.port = explicit
        }
        mode = config.mode
        port = config.port
        let engineConfig = config
        let hasIPv6 = network.hasIPv6
        let geoEnabled = settings.geoEnabled
        let token = settings.ipinfoToken
        payloadSize = engineConfig.payloadSize
        ttl = engineConfig.ttl

        task = Task {
            do {
                let (ip, info) = try await TargetResolver.resolve(input, resolver: resolver,
                                                                  preference: preference, hasIPv6: hasIPv6)
                guard session == id, !Task.isCancelled else { return }
                target = ip
                dns = info
                phase = .running

                if geoEnabled {
                    Task {
                        let result = await IPInfoService.shared.lookup(ip, token: token)
                        if self.session == id { self.geo = result }
                    }
                }

                for try await reply in PingEngine.run(target: ip, config: engineConfig) {
                    guard session == id else { break }
                    replies.append(reply)
                }
                guard session == id else { return }
                phase = .finished
            } catch {
                guard session == id else { return }
                phase = Task.isCancelled ? .finished : .failed(error.localizedDescription)
            }
            persist(settings: settings, context: context)
        }
    }

    func stop() {
        task?.cancel()
        if phase == .resolving { phase = .idle }
    }

    /// 直接 Ping 指定地址（例如从解析结果中挑选）
    func restart(with address: IPAddress, settings: AppSettings, network: NetworkMonitor, context: ModelContext) {
        host = address.string
        start(settings: settings, network: network, context: context)
    }

    private func persist(settings: AppSettings, context: ModelContext) {
        guard settings.saveHistory, persistedSession != session, let snapshot,
              let record = SessionRecord.make(from: snapshot) else { return }
        persistedSession = session
        context.insert(record)
        try? context.save()
    }
}
