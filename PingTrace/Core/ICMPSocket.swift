import Foundation
import Darwin

enum ICMPError: LocalizedError {
    case socketCreate(Int32)
    case send(Int32)
    case hopLimit(Int, Int32)

    var errorDescription: String? {
        switch self {
        case .socketCreate(let code):
            return "无法创建 ICMP 套接字：\(String(cString: strerror(code)))"
        case .hopLimit(let ttl, let code):
            return "无法把 TTL 设置为 \(ttl)：\(String(cString: strerror(code)))"
        case .send(let code):
            switch code {
            case EHOSTUNREACH: return "主机不可达（无路由）"
            case ENETUNREACH: return "网络不可达"
            case EADDRNOTAVAIL: return "当前网络不支持该协议族的地址"
            default: return "发送失败：\(String(cString: strerror(code)))"
            }
        }
    }
}

/// 线程安全的取消标记
final class CancellationFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false

    var isCancelled: Bool {
        lock.lock(); defer { lock.unlock() }
        return value
    }

    func cancel() {
        lock.lock(); value = true; lock.unlock()
    }
}

/// 单调时钟（秒）
@inline(__always)
func monotonicSeconds() -> Double {
    Double(DispatchTime.now().uptimeNanoseconds) / 1_000_000_000
}

/// 非特权 ICMP 套接字封装（SOCK_DGRAM），支持 IPv4 与 IPv6。
final class ICMPSocket {
    let family: IPFamily
    let fd: Int32

    init(family: IPFamily) throws {
        self.family = family
        let proto = family == .v4 ? Int32(IPPROTO_ICMP) : Int32(IPPROTO_ICMPV6)
        fd = Darwin.socket(family.addressFamily, SOCK_DGRAM, proto)
        guard fd >= 0 else { throw ICMPError.socketCreate(errno) }

        var on: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        var bufSize: Int32 = 256 * 1024
        _ = setsockopt(fd, SOL_SOCKET, SO_RCVBUF, &bufSize, socklen_t(MemoryLayout<Int32>.size))

        if family == .v6 {
            // ICMP6_FILTER（= 18）：放行所有 ICMPv6 类型，确保能收到 Time Exceeded / Unreachable
            var filter = [UInt32](repeating: 0xFFFF_FFFF, count: 8)
            let filterSize = socklen_t(MemoryLayout<UInt32>.size * 8)
            _ = filter.withUnsafeMutableBytes { buf in
                setsockopt(fd, Int32(IPPROTO_ICMPV6), 18, buf.baseAddress, filterSize)
            }
        }
    }

    deinit { close(fd) }

    /// 设置 TTL（IPv4）或 Hop Limit（IPv6），并读回校验确实生效
    @discardableResult
    func setHopLimit(_ ttl: Int) -> Bool {
        (try? applyHopLimit(ttl)) != nil
    }

    func applyHopLimit(_ ttl: Int) throws {
        var value = Int32(max(1, min(255, ttl)))
        let size = socklen_t(MemoryLayout<Int32>.size)
        let level = family == .v4 ? Int32(IPPROTO_IP) : Int32(IPPROTO_IPV6)
        let option = family == .v4 ? IP_TTL : IPV6_UNICAST_HOPS
        guard setsockopt(fd, level, option, &value, size) == 0 else {
            throw ICMPError.hopLimit(ttl, errno)
        }
        var readBack: Int32 = 0
        var length = size
        if getsockopt(fd, level, option, &readBack, &length) == 0, readBack != value {
            throw ICMPError.hopLimit(ttl, EINVAL)
        }
    }

    /// 读回当前 TTL / Hop Limit（诊断用）
    func currentHopLimit() -> Int? {
        var value: Int32 = 0
        var length = socklen_t(MemoryLayout<Int32>.size)
        let level = family == .v4 ? Int32(IPPROTO_IP) : Int32(IPPROTO_IPV6)
        let option = family == .v4 ? IP_TTL : IPV6_UNICAST_HOPS
        guard getsockopt(fd, level, option, &value, &length) == 0 else { return nil }
        return Int(value)
    }

    func send(_ packet: [UInt8], to address: IPAddress) throws {
        let (addr, length) = address.socketAddress()
        var storage = addr
        let socketFD = fd
        let sent: Int = packet.withUnsafeBytes { buf in
            withUnsafePointer(to: &storage) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                    sendto(socketFD, buf.baseAddress, buf.count, 0, sa, length)
                }
            }
        }
        if sent < 0 { throw ICMPError.send(errno) }
    }

    /// 在超时时间内等待一个数据报
    func receive(timeout: TimeInterval) -> (bytes: [UInt8], from: IPAddress)? {
        ICMPSocket.receive(from: [self], timeout: timeout)
    }

    /// 同时等待多个套接字，返回最先到达的数据报
    static func receive(from sockets: [ICMPSocket], timeout: TimeInterval) -> (bytes: [UInt8], from: IPAddress)? {
        guard !sockets.isEmpty else { return nil }
        var fds = sockets.map { pollfd(fd: $0.fd, events: Int16(POLLIN), revents: 0) }
        let ms = Int32(max(0, min(timeout, 60)) * 1000)
        guard poll(&fds, nfds_t(fds.count), ms) > 0 else { return nil }
        for (index, item) in fds.enumerated() where (item.revents & Int16(POLLIN)) != 0 {
            if let packet = sockets[index].readNow() { return packet }
        }
        return nil
    }

    /// 非阻塞读取一个数据报
    func readNow() -> (bytes: [UInt8], from: IPAddress)? {
        let capacity = 65_535
        var buffer = [UInt8](repeating: 0, count: capacity)
        var storage = sockaddr_storage()
        var length = socklen_t(MemoryLayout<sockaddr_storage>.size)
        let socketFD = fd
        let received: Int = buffer.withUnsafeMutableBytes { buf in
            withUnsafeMutablePointer(to: &storage) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                    recvfrom(socketFD, buf.baseAddress, capacity, MSG_DONTWAIT, sa, &length)
                }
            }
        }
        guard received > 0, let from = IPAddress(storage: storage) else { return nil }
        return (Array(buffer[0..<received]), from)
    }
}
