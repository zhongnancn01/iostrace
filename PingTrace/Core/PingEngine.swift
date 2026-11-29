import Foundation

/// ICMP Echo（Ping）引擎：在独立线程上阻塞收发，通过 AsyncThrowingStream 推送结果。
enum PingEngine {
    static func run(target: IPAddress, config: PingConfig) -> AsyncThrowingStream<PingReply, Error> {
        if config.mode == .tcp { return TCPPingEngine.run(target: target, config: config) }
        return AsyncThrowingStream { continuation in
            let flag = CancellationFlag()
            continuation.onTermination = { _ in flag.cancel() }

            let thread = Thread {
                do {
                    let socket = try ICMPSocket(family: target.family)
                    socket.setHopLimit(config.ttl)
                    let identifier = UInt16.random(in: 1...UInt16.max)
                    let token = UInt32.random(in: 1...UInt32.max)
                    let baseSequence = UInt16.random(in: 0...UInt16.max)
                    var index = 0

                    while !flag.isCancelled && (config.count <= 0 || index < config.count) {
                        let sequence = baseSequence &+ UInt16(truncatingIfNeeded: index)
                        let packet = ICMPPacket.echoRequest(family: target.family,
                                                            identifier: identifier,
                                                            sequence: sequence,
                                                            token: token,
                                                            payloadSize: config.payloadSize)
                        let wallClock = Date()
                        let sentAt = monotonicSeconds()
                        var reply: PingReply

                        do {
                            try socket.send(packet, to: target)
                            reply = PingReply(index: index, status: .timeout, rtt: nil, from: nil,
                                              ttl: nil, bytes: packet.count, date: wallClock)
                            let deadline = sentAt + config.timeout

                            waitLoop: while !flag.isCancelled {
                                let remaining = deadline - monotonicSeconds()
                                if remaining <= 0 { break }
                                guard let raw = socket.receive(timeout: min(remaining, 0.25)) else { continue }
                                guard let response = ICMPPacket.parse(raw.bytes, family: target.family, from: raw.from),
                                      response.sequence == sequence,
                                      response.identifier == identifier || response.token == token
                                else { continue }

                                let rtt = (monotonicSeconds() - sentAt) * 1000
                                switch response.kind {
                                case .echoReply:
                                    reply = PingReply(index: index, status: .ok, rtt: rtt, from: response.from,
                                                      ttl: response.replyTTL, bytes: response.size, date: wallClock)
                                case .timeExceeded:
                                    reply = PingReply(index: index, status: .ttlExceeded, rtt: rtt, from: response.from,
                                                      ttl: nil, bytes: response.size, date: wallClock)
                                case .unreachable(let code):
                                    reply = PingReply(index: index, status: .unreachable(code), rtt: rtt, from: response.from,
                                                      ttl: nil, bytes: response.size, date: wallClock)
                                }
                                break waitLoop
                            }
                        } catch {
                            reply = PingReply(index: index, status: .error(error.localizedDescription), rtt: nil,
                                              from: nil, ttl: nil, bytes: packet.count, date: wallClock)
                        }

                        if flag.isCancelled { break }
                        continuation.yield(reply)
                        index += 1
                        if config.count > 0 && index >= config.count { break }

                        // 按间隔等待下一次发送
                        let next = sentAt + max(0.05, config.interval)
                        while !flag.isCancelled {
                            let remaining = next - monotonicSeconds()
                            if remaining <= 0 { break }
                            Thread.sleep(forTimeInterval: min(remaining, 0.1))
                        }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            thread.name = "PingEngine"
            thread.qualityOfService = .userInitiated
            thread.start()
        }
    }
}
