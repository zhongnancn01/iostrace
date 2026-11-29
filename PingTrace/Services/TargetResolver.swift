import Foundation

enum TargetError: LocalizedError {
    case empty
    case familyMismatch(IPFamily)
    case noAddress(IPFamily)

    var errorDescription: String? {
        switch self {
        case .empty: return "请输入域名或 IP 地址"
        case .familyMismatch(let family): return "输入的是 \(family.displayName) 地址，与当前协议偏好不一致"
        case .noAddress(let family): return "该域名没有 \(family.displayName) 地址"
        }
    }
}

/// 将用户输入（域名 / IP / URL）解析为最终目标地址
enum TargetResolver {
    /// 从 "https://www.apple.com/cn"、"apple.com:443"、"[2001:db8::1]" 等输入中提取主机
    static func sanitize(_ input: String) -> String {
        var s = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.contains("://"), let host = URL(string: s)?.host { return host.lowercased() }
        if IPAddress(s) != nil { return s }
        if let slash = s.firstIndex(of: "/") { s = String(s[..<slash]) }
        if s.filter({ $0 == ":" }).count == 1, let colon = s.firstIndex(of: ":") { s = String(s[..<colon]) }
        if s.hasSuffix(".") { s.removeLast() }
        return s.lowercased()
    }

    /// 输入中显式带的端口，例如 "apple.com:8443"、"[2001:db8::1]:22"、"https://example.com"
    static func explicitPort(_ input: String) -> UInt16? {
        let s = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.contains("://"), let url = URL(string: s) {
            if let port = url.port { return UInt16(exactly: port) }
            switch url.scheme?.lowercased() {
            case "https": return 443
            case "http": return 80
            case "ssh": return 22
            case "ftp": return 21
            default: return nil
            }
        }
        if s.hasPrefix("["), let close = s.firstIndex(of: "]") {
            let rest = s[s.index(after: close)...]
            return rest.hasPrefix(":") ? UInt16(rest.dropFirst()) : nil
        }
        if IPAddress(s) != nil { return nil }
        let hostPart = s.split(separator: "/", maxSplits: 1).first.map(String.init) ?? s
        if hostPart.filter({ $0 == ":" }).count == 1, let colon = hostPart.firstIndex(of: ":") {
            return UInt16(hostPart[hostPart.index(after: colon)...])
        }
        return nil
    }

    static func resolve(_ input: String, resolver: DNSResolver, preference: IPPreference,
                        hasIPv6: Bool) async throws -> (IPAddress, DNSInfo?) {
        let host = sanitize(input)
        guard !host.isEmpty else { throw TargetError.empty }

        if let ip = IPAddress(host) {
            if preference == .v4 && ip.family == .v6 { throw TargetError.familyMismatch(.v6) }
            if preference == .v6 && ip.family == .v4 { throw TargetError.familyMismatch(.v4) }
            return (ip, nil)
        }

        let result = try await resolver.resolve(host, preference: preference)
        let chosen: IPAddress?
        switch preference {
        case .v4: chosen = result.addresses.first { $0.family == .v4 }
        case .v6: chosen = result.addresses.first { $0.family == .v6 }
        case .auto:
            if resolver.mode == .system {
                // 系统解析结果已按 RFC 6724 排序
                chosen = result.addresses.first
            } else if hasIPv6, let v6 = result.addresses.first(where: { $0.family == .v6 }) {
                chosen = v6
            } else {
                chosen = result.addresses.first { $0.family == .v4 } ?? result.addresses.first
            }
        }
        guard let target = chosen else { throw TargetError.noAddress(preference == .v6 ? .v6 : .v4) }

        let info = DNSInfo(query: host, server: result.server, mode: resolver.mode,
                           addresses: result.addresses, cnames: result.cnames, durationMs: result.durationMs)
        return (target, info)
    }
}
