import Foundation
import Darwin

/// IP 协议族
enum IPFamily: String, Codable, Sendable, CaseIterable, Hashable {
    case v4, v6

    var displayName: String { self == .v4 ? "IPv4" : "IPv6" }
    var addressFamily: Int32 { self == .v4 ? AF_INET : AF_INET6 }
}

/// 轻量 IP 地址类型（IPv4 / IPv6），以规范化字符串存储，便于 Codable 与展示。
struct IPAddress: Hashable, Codable, Sendable, CustomStringConvertible, Identifiable {
    let string: String
    let family: IPFamily

    var id: String { string }
    var description: String { string }

    // MARK: - 初始化

    init?(_ text: String) {
        var s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("["), s.hasSuffix("]") { s = String(s.dropFirst().dropLast()) }
        if let pct = s.firstIndex(of: "%") { s = String(s[..<pct]) } // 去掉 zone id
        var a4 = in_addr()
        var a6 = in6_addr()
        if inet_pton(AF_INET, s, &a4) == 1 {
            self.init(v4: a4)
        } else if inet_pton(AF_INET6, s, &a6) == 1 {
            self.init(v6: a6)
        } else {
            return nil
        }
    }

    init(v4 addr: in_addr) {
        var a = addr
        let capacity = Int(INET_ADDRSTRLEN)
        var buf = [CChar](repeating: 0, count: capacity)
        _ = inet_ntop(AF_INET, &a, &buf, socklen_t(capacity))
        string = String(cString: buf)
        family = .v4
    }

    init(v6 addr: in6_addr) {
        var a = addr
        let capacity = Int(INET6_ADDRSTRLEN)
        var buf = [CChar](repeating: 0, count: capacity)
        _ = inet_ntop(AF_INET6, &a, &buf, socklen_t(capacity))
        string = String(cString: buf)
        family = .v6
    }

    init?(bytes: [UInt8]) {
        if bytes.count == 4 {
            var a = in_addr()
            withUnsafeMutableBytes(of: &a) { $0.copyBytes(from: bytes) }
            self.init(v4: a)
        } else if bytes.count == 16 {
            var a = in6_addr()
            withUnsafeMutableBytes(of: &a) { $0.copyBytes(from: bytes) }
            self.init(v6: a)
        } else {
            return nil
        }
    }

    init?(storage: sockaddr_storage) {
        switch Int32(storage.ss_family) {
        case AF_INET:
            let sin = withUnsafeBytes(of: storage) { $0.load(as: sockaddr_in.self) }
            self.init(v4: sin.sin_addr)
        case AF_INET6:
            let sin6 = withUnsafeBytes(of: storage) { $0.load(as: sockaddr_in6.self) }
            self.init(v6: sin6.sin6_addr)
        default:
            return nil
        }
    }

    // MARK: - 转换

    /// 生成 BSD socket 地址结构
    func socketAddress(port: UInt16 = 0) -> (sockaddr_storage, socklen_t) {
        var storage = sockaddr_storage()
        switch family {
        case .v4:
            var sin = sockaddr_in()
            sin.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            sin.sin_family = sa_family_t(AF_INET)
            sin.sin_port = port.bigEndian
            _ = inet_pton(AF_INET, string, &sin.sin_addr)
            withUnsafeBytes(of: sin) { src in
                withUnsafeMutableBytes(of: &storage) { dst in dst.copyMemory(from: src) }
            }
            return (storage, socklen_t(MemoryLayout<sockaddr_in>.size))
        case .v6:
            var sin6 = sockaddr_in6()
            sin6.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
            sin6.sin6_family = sa_family_t(AF_INET6)
            sin6.sin6_port = port.bigEndian
            _ = inet_pton(AF_INET6, string, &sin6.sin6_addr)
            withUnsafeBytes(of: sin6) { src in
                withUnsafeMutableBytes(of: &storage) { dst in dst.copyMemory(from: src) }
            }
            return (storage, socklen_t(MemoryLayout<sockaddr_in6>.size))
        }
    }

    /// 原始字节
    var bytes: [UInt8] {
        switch family {
        case .v4:
            var a = in_addr()
            _ = inet_pton(AF_INET, string, &a)
            return withUnsafeBytes(of: a) { Array($0) }
        case .v6:
            var a = in6_addr()
            _ = inet_pton(AF_INET6, string, &a)
            return withUnsafeBytes(of: a) { Array($0) }
        }
    }

    /// 是否为私有 / 保留 / 本地地址（这类地址无法查询归属地）
    var isPrivate: Bool {
        let b = bytes
        switch family {
        case .v4:
            guard b.count == 4 else { return false }
            switch b[0] {
            case 0, 10, 127: return true
            case 100 where (b[1] & 0xC0) == 64: return true          // 100.64.0.0/10 CGNAT
            case 169 where b[1] == 254: return true                   // 链路本地
            case 172 where (16...31).contains(b[1]): return true
            case 192 where b[1] == 168: return true
            case 192 where b[1] == 0 && b[2] == 0: return true
            case 198 where b[1] == 18 || b[1] == 19: return true       // 基准测试
            case 224...255: return true                               // 组播 / 保留
            default: return false
            }
        case .v6:
            guard b.count == 16 else { return false }
            if b.allSatisfy({ $0 == 0 }) { return true }                              // ::
            if b[0..<15].allSatisfy({ $0 == 0 }) && b[15] == 1 { return true }         // ::1
            if b[0] == 0xFE && (b[1] & 0xC0) == 0x80 { return true }                   // fe80::/10
            if (b[0] & 0xFE) == 0xFC { return true }                                    // fc00::/7 ULA
            if b[0] == 0xFF { return true }                                             // 组播
            if b[0] == 0x20 && b[1] == 0x01 && b[2] == 0x0D && b[3] == 0xB8 { return true } // 文档
            return false
        }
    }

    /// 反向解析域名（PTR）
    var reverseDNSName: String {
        let b = bytes
        switch family {
        case .v4:
            return b.reversed().map(String.init).joined(separator: ".") + ".in-addr.arpa"
        case .v6:
            var nibbles: [String] = []
            for byte in b.reversed() {
                nibbles.append(String(byte & 0x0F, radix: 16))
                nibbles.append(String(byte >> 4, radix: 16))
            }
            return nibbles.joined(separator: ".") + ".ip6.arpa"
        }
    }
}
