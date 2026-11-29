import Foundation
import Darwin

/// TCP Ping（类似 tcping）：测量与目标指定端口完成 TCP 三次握手所需的时间。
///
/// - 握手成功：端口开放，记录 RTT
/// - 收到 RST（ECONNREFUSED）：主机可达但端口关闭，同样记录 RTT
/// - 超时：端口被过滤或主机不可达
enum TCPPingEngine {
    static func run(target: IPAddress, config: PingConfig) -> AsyncThrowingStream<PingReply, Error> {
        AsyncThrowingStream { continuation in
            let flag = CancellationFlag()
            continuation.onTermination = { _ in flag.cancel() }

            let thread = Thread {
                var index = 0
                while !flag.isCancelled && (config.count <= 0 || index < config.count) {
                    let wallClock = Date()
                    let sentAt = monotonicSeconds()
                    let reply = attempt(target: target, port: config.port, timeout: config.timeout,
                                        index: index, date: wallClock, flag: flag)
                    if flag.isCancelled { break }
                    continuation.yield(reply)
                    index += 1
                    if config.count > 0 && index >= config.count { break }

                    let next = sentAt + max(0.05, config.interval)
                    while !flag.isCancelled {
                        let remaining = next - monotonicSeconds()
                        if remaining <= 0 { break }
                        Thread.sleep(forTimeInterval: min(remaining, 0.1))
                    }
                }
                continuation.finish()
            }
            thread.name = "TCPPingEngine"
            thread.qualityOfService = .userInitiated
            thread.start()
        }
    }

    private static func attempt(target: IPAddress, port: UInt16, timeout: Double, index: Int,
                                date: Date, flag: CancellationFlag) -> PingReply {
        func reply(_ status: PingReply.Status, _ rtt: Double?) -> PingReply {
            PingReply(index: index, status: status, rtt: rtt, from: target, ttl: nil, bytes: 0, date: date)
        }

        let fd = Darwin.socket(target.family.addressFamily, SOCK_STREAM, Int32(IPPROTO_TCP))
        guard fd >= 0 else { return reply(.error("无法创建 TCP 套接字：\(String(cString: strerror(errno)))"), nil) }
        defer {
            // SO_LINGER = 0：关闭时直接发送 RST，避免大量 TIME_WAIT
            var linger = Darwin.linger(l_onoff: 1, l_linger: 0)
            _ = setsockopt(fd, SOL_SOCKET, SO_LINGER, &linger, socklen_t(MemoryLayout<Darwin.linger>.size))
            close(fd)
        }
        var on: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        _ = setsockopt(fd, Int32(IPPROTO_TCP), TCP_NODELAY, &on, socklen_t(MemoryLayout<Int32>.size))
        let flags = fcntl(fd, F_GETFL, 0)
        _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)

        let (addr, length) = target.socketAddress(port: port)
        var storage = addr
        let start = monotonicSeconds()
        let rc = withUnsafePointer(to: &storage) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, length) }
        }
        if rc == 0 {
            return reply(.ok, (monotonicSeconds() - start) * 1000)
        }
        let connectError = errno
        if connectError == ECONNREFUSED {
            return reply(.refused, (monotonicSeconds() - start) * 1000)
        }
        guard connectError == EINPROGRESS else {
            return reply(.error(describe(connectError)), nil)
        }

        let deadline = start + timeout
        while !flag.isCancelled {
            let remaining = deadline - monotonicSeconds()
            if remaining <= 0 { return reply(.timeout, nil) }
            var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
            let ready = poll(&pfd, 1, Int32(min(remaining, 0.25) * 1000))
            if ready < 0 && errno != EINTR { return reply(.error(describe(errno)), nil) }
            guard ready > 0 else { continue }

            let rtt = (monotonicSeconds() - start) * 1000
            var soError: Int32 = 0
            var size = socklen_t(MemoryLayout<Int32>.size)
            _ = getsockopt(fd, SOL_SOCKET, SO_ERROR, &soError, &size)
            switch soError {
            case 0: return reply(.ok, rtt)
            case ECONNREFUSED: return reply(.refused, rtt)
            case ETIMEDOUT: return reply(.timeout, nil)
            default: return reply(.error(describe(soError)), nil)
            }
        }
        return reply(.timeout, nil)
    }

    private static func describe(_ code: Int32) -> String {
        switch code {
        case EHOSTUNREACH: return "主机不可达"
        case ENETUNREACH: return "网络不可达"
        case EADDRNOTAVAIL: return "当前网络不支持该地址族"
        case ECONNRESET: return "连接被重置"
        default: return String(cString: strerror(code))
        }
    }
}
