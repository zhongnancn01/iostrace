import Foundation

enum TraceEvent: Sendable {
    /// 某一跳的第 index 个探测结果
    case probe(ttl: Int, index: Int, probe: TraceProbe)
    /// 已到达目标（或收到终止性的不可达），ttl 为最终跳
    case reached(ttl: Int)
}

/// ICMP Traceroute 引擎。
///
/// 通过逐步增加 TTL / Hop Limit 发送 ICMP Echo Request，
/// 收集中间路由器返回的 Time Exceeded 以及目标返回的 Echo Reply。
/// 支持“并行跳”模式：一次同时探测多个 TTL，大幅缩短总耗时。
enum TracerouteEngine {
    static func run(target: IPAddress, config: TraceConfig) -> AsyncThrowingStream<TraceEvent, Error> {
        AsyncThrowingStream { continuation in
            let flag = CancellationFlag()
            continuation.onTermination = { _ in flag.cancel() }

            let thread = Thread {
                do {
                    let socket = try ICMPSocket(family: target.family)
                    let identifier = UInt16.random(in: 1...UInt16.max)
                    let token = UInt32.random(in: 1...UInt32.max)
                    var nextSequence = UInt16.random(in: 0...UInt16.max)
                    var ttl = max(1, config.firstHop)
                    var reached: Int?
                    let parallel = max(1, config.parallelHops)
                    let probes = max(1, config.probesPerHop)

                    while ttl <= config.maxHops, reached == nil, !flag.isCancelled {
                        let upper = min(ttl + parallel - 1, config.maxHops)
                        var pending: [UInt16: (ttl: Int, index: Int, sentAt: Double)] = [:]

                        for probeIndex in 0..<probes {
                            for hop in ttl...upper {
                                socket.setHopLimit(hop)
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
                                } catch {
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
                            guard let raw = socket.receive(timeout: min(remaining, 0.25)) else { continue }
                            guard let response = ICMPPacket.parse(raw.bytes, family: target.family, from: raw.from),
                                  response.identifier == identifier || response.token == token,
                                  let info = pending.removeValue(forKey: response.sequence)
                            else { continue }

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
                        if let reached { continuation.yield(.reached(ttl: reached)) }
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
}
