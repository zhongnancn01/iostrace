import Foundation

enum TraceEvent: Sendable {
    /// 某一跳的第 index 个探测结果
    case probe(ttl: Int, index: Int, probe: TraceProbe)
    /// 已到达目标（或收到终止性的不可达），ttl 为最终跳
    case reached(ttl: Int)
    /// 连续多跳都由同一节点回应 Time Exceeded，说明 TTL 未真正生效（常见于 VPN / 代理接管流量），已停止
    case stalled(ttl: Int, responder: IPAddress)
    /// 诊断日志
    case log(String)
}

/// ICMP Traceroute 引擎。
///
/// 通过逐步增加 TTL / Hop Limit 发送 ICMP Echo Request，
/// 收集中间路由器返回的 Time Exceeded 以及目标返回的 Echo Reply。
///
/// 每个 TTL 使用独立的套接字（TTL 只设置一次并读回校验），
/// 避免在同一套接字上频繁切换 TTL 时被内核缓存或复用导致所有探测包使用相同 TTL。
/// 支持“并行跳”模式：一次同时探测多个 TTL，大幅缩短总耗时。
enum TracerouteEngine {
    /// 连续多少跳出现相同的 Time Exceeded 来源即判定为异常并停止
    static let stallThreshold = 4

    static func run(target: IPAddress, config: TraceConfig) -> AsyncThrowingStream<TraceEvent, Error> {
        switch config.method {
        case .icmp: return runICMP(target: target, config: config)
        case .udp: return runUDP(target: target, config: config)
        }
    }

    private static func runICMP(target: IPAddress, config: TraceConfig) -> AsyncThrowingStream<TraceEvent, Error> {
        AsyncThrowingStream { continuation in
            let flag = CancellationFlag()
            continuation.onTermination = { _ in flag.cancel() }

            let thread = Thread {
                do {
                    let identifier = UInt16.random(in: 1...UInt16.max)
                    let token = UInt32.random(in: 1...UInt32.max)
                    var nextSequence = UInt16.random(in: 0...UInt16.max)
                    var ttl = max(1, config.firstHop)
                    var reached: Int?
                    let parallel = max(1, config.parallelHops)
                    let probes = max(1, config.probesPerHop)

                    // 每跳的 Time Exceeded 来源（取首个应答），用于检测异常
                    var hopResponders: [Int: IPAddress] = [:]
                    var logCount = 0
                    let logLimit = 300
                    let start = monotonicSeconds()
                    func log(_ text: String) {
                        guard logCount < logLimit else { return }
                        logCount += 1
                        continuation.yield(.log(String(format: "%7.3f ", monotonicSeconds() - start) + text))
                    }
                    log("目标 \(target.string) id=\(identifier) token=\(token) 并行=\(parallel) 每跳=\(probes)")

                    while ttl <= config.maxHops, reached == nil, !flag.isCancelled {
                        let upper = min(ttl + parallel - 1, config.maxHops)

                        // 为本轮每个 TTL 创建独立套接字
                        var sockets: [Int: ICMPSocket] = [:]
                        for hop in ttl...upper {
                            let socket = try ICMPSocket(family: target.family)
                            try socket.applyHopLimit(hop)
                            sockets[hop] = socket
                            log("创建套接字 fd=\(socket.fd) TTL=\(hop) 读回=\(socket.currentHopLimit().map(String.init) ?? "?")")
                        }
                        let allSockets = Array(sockets.values)

                        var pending: [UInt16: (ttl: Int, index: Int, sentAt: Double)] = [:]
                        for probeIndex in 0..<probes {
                            for hop in ttl...upper {
                                guard let socket = sockets[hop] else { continue }
                                let sequence = nextSequence
                                nextSequence &+= 1
                                let packet = ICMPPacket.echoRequest(family: target.family,
                                                                    identifier: identifier,
                                                                    sequence: sequence,
                                                                    token: token,
                                                                    payloadSize: config.payloadSize)
                                let sentAt = monotonicSeconds()
                                do {
                                    try socket.send(packet, to: target)
                                    pending[sequence] = (hop, probeIndex, sentAt)
                                    log("→ 发送 TTL=\(hop) seq=\(sequence)")
                                } catch {
                                    log("✗ 发送失败 TTL=\(hop): \(error.localizedDescription)")
                                    continuation.yield(.probe(ttl: hop, index: probeIndex, probe: .timedOut))
                                }
                            }
                            // 轮次之间稍作间隔，减少被路由器 ICMP 限速丢弃
                            if probeIndex < probes - 1 { Thread.sleep(forTimeInterval: 0.02) }
                        }

                        let deadline = monotonicSeconds() + config.timeout
                        while !pending.isEmpty, !flag.isCancelled {
                            let remaining = deadline - monotonicSeconds()
                            if remaining <= 0 { break }
                            guard let raw = ICMPSocket.receive(from: allSockets, timeout: min(remaining, 0.25)) else { continue }
                            let summary = ICMPPacket.describe(raw.bytes, family: target.family, socketSource: raw.from)
                            guard let response = ICMPPacket.parse(raw.bytes, family: target.family, from: raw.from) else {
                                log("← 忽略(无法解析/非本程序) " + summary)
                                continue
                            }
                            guard response.identifier == identifier || response.token == token else {
                                log("← 忽略(id/token 不匹配) " + summary)
                                continue
                            }

                            // 差错报文必须引用发往目标的探测包；回显应答必须来自目标本身
                            switch response.kind {
                            case .echoReply:
                                guard response.from == target else {
                                    log("← 忽略(回显来源不是目标) " + summary)
                                    continue
                                }
                            case .timeExceeded, .unreachable:
                                if let inner = response.innerDestination, inner != target {
                                    log("← 忽略(内层目的地址不是目标) " + summary)
                                    continue
                                }
                            }
                            guard let info = pending.removeValue(forKey: response.sequence) else {
                                log("← 忽略(重复或已超时 seq=\(response.sequence)) " + summary)
                                continue
                            }
                            log("← 匹配 TTL=\(info.ttl) 来源=\(response.from.string) " + summary)

                            let rtt = (monotonicSeconds() - info.sentAt) * 1000
                            let kind: ProbeKind
                            var code: UInt8?
                            switch response.kind {
                            case .echoReply: kind = .echoReply
                            case .timeExceeded: kind = .timeExceeded
                            case .unreachable(let c): kind = .unreachable; code = c
                            }
                            continuation.yield(.probe(ttl: info.ttl, index: info.index,
                                                      probe: TraceProbe(kind: kind, rtt: rtt, from: response.from, code: code)))

                            if kind == .timeExceeded, hopResponders[info.ttl] == nil {
                                hopResponders[info.ttl] = response.from
                            }
                            if kind != .timeExceeded {
                                let finalTTL = min(reached ?? info.ttl, info.ttl)
                                reached = finalTTL
                                // 目标之后的跳无需再等待
                                pending = pending.filter { $0.value.ttl <= finalTTL }
                            }
                        }
                        if flag.isCancelled { break }

                        for (_, info) in pending.sorted(by: { ($0.value.ttl, $0.value.index) < ($1.value.ttl, $1.value.index) }) {
                            continuation.yield(.probe(ttl: info.ttl, index: info.index, probe: .timedOut))
                        }
                        if let reached {
                            continuation.yield(.reached(ttl: reached))
                            break
                        }

                        // 检测“每一跳都是同一个节点”的异常情况
                        if let stall = detectStall(hopResponders, upTo: upper) {
                            log("连续多跳来源相同（\(stall.ip.string)），停止")
                            continuation.yield(.stalled(ttl: stall.ttl, responder: stall.ip))
                            break
                        }
                        ttl = upper + 1
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            thread.name = "TracerouteEngine"
            thread.qualityOfService = .userInitiated
            thread.start()
        }
    }

    /// 若连续 stallThreshold 跳的 Time Exceeded 都来自同一地址，返回该段的最后一跳
    static func detectStall(_ responders: [Int: IPAddress], upTo upper: Int) -> (ttl: Int, ip: IPAddress)? {
        var streak = 0
        var last: IPAddress?
        for hop in 1...max(1, upper) {
            guard let ip = responders[hop] else {
                streak = 0
                last = nil
                continue
            }
            if ip == last {
                streak += 1
            } else {
                streak = 1
                last = ip
            }
            if streak >= stallThreshold { return (hop, ip) }
        }
        return nil
    }
}
