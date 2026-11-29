import Foundation

extension TracerouteEngine {
    /// 经典 UDP Traceroute（与 macOS / Linux 的 `traceroute` 默认方式相同）。
    ///
    /// 每个 TTL 用独立的 UDP 套接字向目标的高位端口（默认从 33434 起递增）发送数据报；
    /// 中间路由器返回 ICMP Time Exceeded，目标主机返回 ICMP Port Unreachable 表示已到达。
    /// ICMP 差错报文通过非特权 ICMP 套接字接收，按引用的 UDP 源端口 + 目的端口匹配探测包。
    static func runUDP(target: IPAddress, config: TraceConfig) -> AsyncThrowingStream<TraceEvent, Error> {
        AsyncThrowingStream { continuation in
            let flag = CancellationFlag()
            continuation.onTermination = { _ in flag.cancel() }

            let thread = Thread {
                do {
                    let receiver = try ICMPSocket(family: target.family)
                    let token = UInt32.random(in: 1...UInt32.max)
                    let basePort = max(1024, min(config.udpBasePort, 65_000))
                    var portCounter = 0
                    var ttl = max(1, config.firstHop)
                    var reached: Int?
                    let parallel = max(1, config.parallelHops)
                    let probes = max(1, config.probesPerHop)
                    let payloadSize = max(12, min(config.payloadSize, 1400))
                    var hopResponders: [Int: IPAddress] = [:]
                    var lastAnsweredTTL = 0

                    var logCount = 0
                    let start = monotonicSeconds()
                    func log(_ text: String) {
                        guard logCount < 300 else { return }
                        logCount += 1
                        continuation.yield(.log(String(format: "%7.3f ", monotonicSeconds() - start) + text))
                    }
                    log("UDP 模式 目标 \(target.string) 起始端口=\(basePort) 并行=\(parallel) 每跳=\(probes)")

                    var payload = [UInt8](repeating: 0, count: payloadSize)
                    payload[0] = UInt8((token >> 24) & 0xFF)
                    payload[1] = UInt8((token >> 16) & 0xFF)
                    payload[2] = UInt8((token >> 8) & 0xFF)
                    payload[3] = UInt8(token & 0xFF)
                    for i in 4..<payloadSize { payload[i] = UInt8(truncatingIfNeeded: i) }

                    while ttl <= config.maxHops, reached == nil, !flag.isCancelled {
                        let upper = min(ttl + parallel - 1, config.maxHops)

                        var senders: [Int: UDPProbeSocket] = [:]
                        for hop in ttl...upper {
                            let socket = try UDPProbeSocket(family: target.family)
                            try socket.applyHopLimit(hop)
                            senders[hop] = socket
                        }

                        // key = 目的端口
                        var pending: [UInt16: (ttl: Int, index: Int, sentAt: Double)] = [:]
                        for probeIndex in 0..<probes {
                            for hop in ttl...upper {
                                guard let socket = senders[hop] else { continue }
                                let port = UInt16(basePort + portCounter % 2000)
                                portCounter += 1
                                let sentAt = monotonicSeconds()
                                do {
                                    try socket.send(payload, to: target, port: port)
                                    pending[port] = (hop, probeIndex, sentAt)
                                    log("→ UDP TTL=\(hop) 端口=\(port) 本地端口=\(socket.localPort.map(String.init) ?? "?")")
                                } catch {
                                    log("✗ 发送失败 TTL=\(hop): \(error.localizedDescription)")
                                    continuation.yield(.probe(ttl: hop, index: probeIndex, probe: .timedOut))
                                }
                            }
                            if probeIndex < probes - 1 { Thread.sleep(forTimeInterval: 0.02) }
                        }
                        let localPorts = Set(senders.values.compactMap(\.localPort))

                        let deadline = monotonicSeconds() + config.timeout
                        while !pending.isEmpty, !flag.isCancelled {
                            let remaining = deadline - monotonicSeconds()
                            if remaining <= 0 { break }
                            guard let raw = receiver.receive(timeout: min(remaining, 0.25)) else { continue }
                            guard let quote = ICMPPacket.parseError(raw.bytes, family: target.family, from: raw.from),
                                  quote.innerProtocol == 17, quote.innerPayload.count >= 4 else { continue }
                            if let inner = quote.innerDestination, inner != target { continue }
                            let sourcePort = ICMPPacket.be16(quote.innerPayload, 0)
                            let destinationPort = ICMPPacket.be16(quote.innerPayload, 2)
                            guard localPorts.contains(sourcePort) else {
                                log("← 忽略(非本次探测 源端口=\(sourcePort)) 来源=\(quote.from.string)")
                                continue
                            }
                            guard let info = pending.removeValue(forKey: destinationPort) else { continue }

                            let rtt = (monotonicSeconds() - info.sentAt) * 1000
                            let probe: TraceProbe
                            switch quote.kind {
                            case .timeExceeded:
                                probe = TraceProbe(kind: .timeExceeded, rtt: rtt, from: quote.from, code: nil)
                                if hopResponders[info.ttl] == nil { hopResponders[info.ttl] = quote.from }
                            case .unreachable(let code):
                                if ICMPPacket.isPortUnreachable(code: code, family: target.family) && quote.from == target {
                                    // 目标返回端口不可达 = 已到达
                                    probe = TraceProbe(kind: .echoReply, rtt: rtt, from: quote.from, code: nil)
                                } else {
                                    probe = TraceProbe(kind: .unreachable, rtt: rtt, from: quote.from, code: code)
                                }
                            case .echoReply:
                                continue
                            }
                            log("← 匹配 TTL=\(info.ttl) 端口=\(destinationPort) 来源=\(quote.from.string) 类型=\(probe.kind.rawValue)")
                            lastAnsweredTTL = max(lastAnsweredTTL, info.ttl)
                            continuation.yield(.probe(ttl: info.ttl, index: info.index, probe: probe))

                            if probe.kind != .timeExceeded {
                                let finalTTL = min(reached ?? info.ttl, info.ttl)
                                reached = finalTTL
                                pending = pending.filter { $0.value.ttl <= finalTTL }
                            }
                        }
                        senders.values.forEach { $0.drain() }
                        if flag.isCancelled { break }

                        for (_, info) in pending.sorted(by: { ($0.value.ttl, $0.value.index) < ($1.value.ttl, $1.value.index) }) {
                            continuation.yield(.probe(ttl: info.ttl, index: info.index, probe: .timedOut))
                        }
                        if let reached {
                            continuation.yield(.reached(ttl: reached))
                            break
                        }
                        if let stall = detectStall(hopResponders, upTo: upper) {
                            log("连续多跳来源相同（\(stall.ip.string)），停止")
                            continuation.yield(.stalled(ttl: stall.ttl, responder: stall.ip))
                            break
                        }
                        // 许多主机和防火墙不回应 UDP 端口不可达：末尾连续 silentHopLimit 跳无响应即结束
                        if lastAnsweredTTL > 0 && upper - lastAnsweredTTL >= silentHopLimit {
                            log("末尾连续 \(upper - lastAnsweredTTL) 跳无响应，结束")
                            break
                        }
                        ttl = upper + 1
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            thread.name = "UDPTracerouteEngine"
            thread.qualityOfService = .userInitiated
            thread.start()
        }
    }

    /// 末尾连续无响应多少跳后停止
    static let silentHopLimit = 8
}
