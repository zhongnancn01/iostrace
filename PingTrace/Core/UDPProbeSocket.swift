import Foundation
import Darwin

/// 用于 UDP Traceroute 的发送套接字：每个 TTL 一个，发送到高位端口，等待路由器返回 ICMP 差错。
final class UDPProbeSocket {
    let family: IPFamily
    let fd: Int32

    init(family: IPFamily) throws {
        self.family = family
        fd = Darwin.socket(family.addressFamily, SOCK_DGRAM, Int32(IPPROTO_UDP))
        guard fd >= 0 else { throw ICMPError.socketCreate(errno) }
        var on: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))

        // 绑定到随机本地端口，便于在 ICMP 差错报文中识别自己的探测包
        let any = IPAddress(family == .v4 ? "0.0.0.0" : "::")!
        let (addr, length) = any.socketAddress(port: 0)
        var storage = addr
        let socketFD = fd
        let rc = withUnsafePointer(to: &storage) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(socketFD, $0, length) }
        }
        if rc != 0 { throw ICMPError.socketCreate(errno) }
    }

    deinit { close(fd) }

    func applyHopLimit(_ ttl: Int) throws {
        var value = Int32(max(1, min(255, ttl)))
        let size = socklen_t(MemoryLayout<Int32>.size)
        let level = family == .v4 ? Int32(IPPROTO_IP) : Int32(IPPROTO_IPV6)
        let option = family == .v4 ? IP_TTL : IPV6_UNICAST_HOPS
        guard setsockopt(fd, level, option, &value, size) == 0 else { throw ICMPError.hopLimit(ttl, errno) }
    }

    /// 本地绑定端口
    var localPort: UInt16? {
        var storage = sockaddr_storage()
        var length = socklen_t(MemoryLayout<sockaddr_storage>.size)
        let socketFD = fd
        let rc = withUnsafeMutablePointer(to: &storage) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(socketFD, $0, &length) }
        }
        guard rc == 0 else { return nil }
        switch Int32(storage.ss_family) {
        case AF_INET:
            return UInt16(bigEndian: withUnsafeBytes(of: storage) { $0.load(as: sockaddr_in.self) }.sin_port)
        case AF_INET6:
            return UInt16(bigEndian: withUnsafeBytes(of: storage) { $0.load(as: sockaddr_in6.self) }.sin6_port)
        default:
            return nil
        }
    }

    func send(_ payload: [UInt8], to address: IPAddress, port: UInt16) throws {
        let (addr, length) = address.socketAddress(port: port)
        var storage = addr
        let socketFD = fd
        let sent: Int = payload.withUnsafeBytes { buf in
            withUnsafePointer(to: &storage) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                    sendto(socketFD, buf.baseAddress, buf.count, 0, sa, length)
                }
            }
        }
        if sent < 0 { throw ICMPError.send(errno) }
    }

    /// 丢弃可能收到的 UDP 数据（极少数目标会真的回应 UDP）
    func drain() {
        var buffer = [UInt8](repeating: 0, count: 2048)
        let socketFD = fd
        while buffer.withUnsafeMutableBytes({ recv(socketFD, $0.baseAddress, 2048, MSG_DONTWAIT) }) > 0 {}
    }
}
