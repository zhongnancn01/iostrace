import Foundation

// MARK: - Ping

struct PingReply: Identifiable, Codable, Hashable, Sendable {
    enum Status: Codable, Hashable, Sendable {
        case ok
        case timeout
        case ttlExceeded
        case unreachable(UInt8)
        /// TCP：收到 RST，主机可达但端口关闭
        case refused
        case error(String)
    }

    var id: Int { index }
    let index: Int
    let status: Status
    /// 往返时延（毫秒）
    let rtt: Double?
    let from: IPAddress?
    let ttl: Int?
    let bytes: Int
    let date: Date

    var isSuccess: Bool { status == .ok }
}

struct PingStats: Sendable {
    let sent: Int
    let received: Int
    let minRTT: Double?
    let avgRTT: Double?
    let maxRTT: Double?
    let stddev: Double?
    let jitter: Double?

    var loss: Double { sent == 0 ? 0 : Double(sent - received) / Double(sent) * 100 }

    init(replies: [PingReply]) {
        sent = replies.count
        let rtts = replies.compactMap { $0.status == .ok ? $0.rtt : nil }
        received = rtts.count
        minRTT = rtts.min()
        maxRTT = rtts.max()
        if rtts.isEmpty {
            avgRTT = nil
            stddev = nil
        } else {
            let mean = rtts.reduce(0, +) / Double(rtts.count)
            avgRTT = mean
            stddev = (rtts.map { ($0 - mean) * ($0 - mean) }.reduce(0, +) / Double(rtts.count)).squareRoot()
        }
        if rtts.count > 1 {
            let diffs = zip(rtts.dropFirst(), rtts).map { Swift.abs($0 - $1) }
            jitter = diffs.reduce(0, +) / Double(diffs.count)
        } else {
            jitter = nil
        }
    }
}

/// Ping 方式
enum PingMode: String, Codable, Sendable, CaseIterable, Identifiable {
    case icmp, tcp
    var id: String { rawValue }
    var title: String { self == .icmp ? "ICMP" : "TCP" }
}

/// Traceroute 探测协议
enum TraceMethod: String, Codable, Sendable, CaseIterable, Identifiable {
    case icmp, udp
    var id: String { rawValue }
    var title: String { self == .icmp ? "ICMP" : "UDP" }
}

struct PingConfig: Sendable {
    var mode: PingMode = .icmp
    /// TCP Ping 端口
    var port: UInt16 = 443
    /// 0 表示持续 Ping
    var count: Int
    var interval: Double
    var timeout: Double
    var payloadSize: Int
    var ttl: Int
}

// MARK: - Traceroute

enum ProbeKind: String, Codable, Sendable {
    case timeExceeded, echoReply, unreachable, timeout
}

struct TraceProbe: Codable, Hashable, Sendable {
    var kind: ProbeKind
    var rtt: Double?
    var from: IPAddress?
    var code: UInt8?

    static let timedOut = TraceProbe(kind: .timeout, rtt: nil, from: nil, code: nil)
}

struct TraceHop: Identifiable, Codable, Hashable, Sendable {
    var id: Int { ttl }
    let ttl: Int
    var probes: [TraceProbe?]
    /// ip -> PTR 主机名
    var hostnames: [String: String] = [:]
    /// ip -> 归属地
    var geo: [String: IPInfo] = [:]

    init(ttl: Int, probeCount: Int) {
        self.ttl = ttl
        self.probes = Array(repeating: nil, count: max(1, probeCount))
    }

    /// 按首次出现顺序的应答节点（ECMP 负载均衡时一跳可能有多个）
    var responders: [IPAddress] {
        var out: [IPAddress] = []
        for case let probe? in probes {
            if let ip = probe.from, !out.contains(ip) { out.append(ip) }
        }
        return out
    }

    var primary: IPAddress? { responders.first }
    var primaryGeo: IPInfo? { primary.flatMap { geo[$0.string] } }
    var primaryHostname: String? { primary.flatMap { hostnames[$0.string] } }

    var rtts: [Double] { probes.compactMap { $0?.rtt } }
    var avgRTT: Double? { rtts.isEmpty ? nil : rtts.reduce(0, +) / Double(rtts.count) }
    var bestRTT: Double? { rtts.min() }
    var worstRTT: Double? { rtts.max() }

    var completedCount: Int { probes.compactMap { $0 }.count }
    var isComplete: Bool { completedCount == probes.count }
    var lossPercent: Double {
        let done = probes.compactMap { $0 }
        guard !done.isEmpty else { return 0 }
        return Double(done.filter { $0.kind == .timeout }.count) / Double(done.count) * 100
    }

    var isDestination: Bool { probes.contains { $0?.kind == .echoReply } }
    var unreachableCode: UInt8? { probes.compactMap { $0 }.first { $0.kind == .unreachable }?.code }
}

struct TraceConfig: Sendable {
    var method: TraceMethod = .icmp
    var udpBasePort: Int = 33434
    var maxHops: Int
    var probesPerHop: Int
    var timeout: Double
    var payloadSize: Int
    /// 同时并发探测的跳数（1 = 经典逐跳模式）
    var parallelHops: Int
    var firstHop: Int = 1
}

// MARK: - DNS

struct DNSInfo: Codable, Hashable, Sendable {
    var query: String
    var server: String
    var mode: DNSMode
    var addresses: [IPAddress]
    var cnames: [String]
    var durationMs: Double
}

// MARK: - 快照（用于历史与导出）

struct PingSnapshot: Codable, Hashable, Sendable {
    var target: String
    var address: IPAddress
    var dns: DNSInfo?
    var geo: IPInfo?
    var replies: [PingReply]
    var startDate: Date
    var payloadSize: Int
    var ttl: Int
    var mode: PingMode? = nil
    var port: Int? = nil

    var stats: PingStats { PingStats(replies: replies) }
}

struct TraceSnapshot: Codable, Hashable, Sendable {
    var target: String
    var address: IPAddress
    var dns: DNSInfo?
    var origin: IPInfo?
    var hops: [TraceHop]
    var reached: Bool
    var startDate: Date
    var endDate: Date
    var maxHops: Int
    var probesPerHop: Int
    var method: TraceMethod? = nil
}

enum SessionKind: String, Codable, Sendable {
    case ping, trace
}
