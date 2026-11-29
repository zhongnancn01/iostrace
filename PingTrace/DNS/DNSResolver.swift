import Foundation
import Darwin

enum DNSMode: String, CaseIterable, Codable, Sendable, Identifiable {
    case system, udp, doh

    var id: String { rawValue }
    var title: String {
        switch self {
        case .system: return "系统默认"
        case .udp: return "自定义 DNS（UDP 53）"
        case .doh: return "DNS over HTTPS"
        }
    }
    var shortTitle: String {
        switch self {
        case .system: return "系统"
        case .udp: return "UDP"
        case .doh: return "DoH"
        }
    }
}

enum IPPreference: String, CaseIterable, Codable, Sendable, Identifiable {
    case auto, v4, v6

    var id: String { rawValue }
    var title: String {
        switch self {
        case .auto: return "自动"
        case .v4: return "IPv4"
        case .v6: return "IPv6"
        }
    }
}

struct DNSResult: Sendable {
    let addresses: [IPAddress]
    let cnames: [String]
    let server: String
    let durationMs: Double
}

/// 在全局队列上执行阻塞调用，避免占用 Swift 并发协作线程池
func runBlocking<T>(_ work: @escaping () throws -> T) async throws -> T {
    try await withCheckedThrowingContinuation { continuation in
        DispatchQueue.global(qos: .userInitiated).async {
            do { continuation.resume(returning: try work()) }
            catch { continuation.resume(throwing: error) }
        }
    }
}

/// DNS 解析器：系统解析 / 自定义 UDP DNS 服务器 / DoH
struct DNSResolver: Sendable {
    var mode: DNSMode
    var server: String
    var dohURL: String
    var timeout: Double

    static let udpPresets: [(name: String, address: String)] = [
        ("阿里 AliDNS", "223.5.5.5"),
        ("腾讯 DNSPod", "119.29.29.29"),
        ("114 DNS", "114.114.114.114"),
        ("Cloudflare", "1.1.1.1"),
        ("Google", "8.8.8.8"),
        ("Quad9", "9.9.9.9"),
        ("AliDNS IPv6", "2400:3200::1"),
        ("Cloudflare IPv6", "2606:4700:4700::1111"),
        ("Google IPv6", "2001:4860:4860::8888")
    ]

    static let dohPresets: [(name: String, url: String)] = [
        ("Cloudflare", "https://cloudflare-dns.com/dns-query"),
        ("Google", "https://dns.google/dns-query"),
        ("阿里 AliDNS", "https://dns.alidns.com/dns-query"),
        ("腾讯 DNSPod", "https://doh.pub/dns-query"),
        ("Quad9", "https://dns.quad9.net/dns-query")
    ]

    var serverDescription: String {
        switch mode {
        case .system: return "系统解析器"
        case .udp: return server
        case .doh: return URL(string: dohURL)?.host ?? dohURL
        }
    }

    // MARK: - 正向解析

    func resolve(_ host: String, preference: IPPreference) async throws -> DNSResult {
        let start = monotonicSeconds()
        switch mode {
        case .system:
            let addresses = try await Self.systemResolve(host, preference: preference)
            return DNSResult(addresses: addresses, cnames: [], server: serverDescription,
                             durationMs: (monotonicSeconds() - start) * 1000)
        case .udp, .doh:
            var types: [UInt16] = []
            if preference != .v6 { types.append(DNSMessage.typeA) }
            if preference != .v4 { types.append(DNSMessage.typeAAAA) }

            let results = await withTaskGroup(of: Result<DNSMessage.Response, Error>.self,
                                              returning: [Result<DNSMessage.Response, Error>].self) { group in
                for type in types {
                    group.addTask {
                        do { return .success(try await self.query(host, type: type)) }
                        catch { return .failure(error) }
                    }
                }
                var collected: [Result<DNSMessage.Response, Error>] = []
                for await result in group { collected.append(result) }
                return collected
            }

            var v4: [IPAddress] = []
            var v6: [IPAddress] = []
            var cnames: [String] = []
            var firstError: Error?
            for result in results {
                switch result {
                case .success(let response):
                    for ip in response.addresses {
                        if ip.family == .v4 { if !v4.contains(ip) { v4.append(ip) } }
                        else if !v6.contains(ip) { v6.append(ip) }
                    }
                    for name in response.cnames where !cnames.contains(name) { cnames.append(name) }
                    if response.rcode != 0, firstError == nil { firstError = DNSError.rcode(response.rcode) }
                case .failure(let error):
                    if firstError == nil { firstError = error }
                }
            }
            let addresses = v4 + v6
            if addresses.isEmpty { throw firstError ?? DNSError.noRecords }
            return DNSResult(addresses: addresses, cnames: cnames, server: serverDescription,
                             durationMs: (monotonicSeconds() - start) * 1000)
        }
    }

    // MARK: - 反向解析（PTR）

    func reverse(_ ip: IPAddress) async -> String? {
        switch mode {
        case .system:
            return try? await Self.systemReverse(ip)
        case .udp, .doh:
            guard let response = try? await query(ip.reverseDNSName, type: DNSMessage.typePTR) else { return nil }
            return response.answers.first { $0.type == DNSMessage.typePTR }?.value
        }
    }

    // MARK: - 单次查询

    func query(_ name: String, type: UInt16) async throws -> DNSMessage.Response {
        switch mode {
        case .system:
            throw DNSError.invalidServer
        case .udp:
            let (ip, port) = try Self.parseServer(server)
            let id = UInt16.random(in: 0...UInt16.max)
            let packet = try DNSMessage.query(name: name, type: type, id: id)
            let timeout = self.timeout
            let data = try await runBlocking {
                try UDPTransport.exchange(packet, server: ip, port: port, timeout: timeout)
            }
            let response = try DNSMessage.parse(data)
            guard response.id == id else { throw DNSError.malformed }
            if response.rcode != 0 && response.rcode != 3 { throw DNSError.rcode(response.rcode) }
            return response
        case .doh:
            guard let url = URL(string: dohURL.trimmingCharacters(in: .whitespaces)), url.scheme == "https" else {
                throw DNSError.invalidServer
            }
            let packet = try DNSMessage.query(name: name, type: type, id: 0)
            var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
            request.httpMethod = "POST"
            request.setValue("application/dns-message", forHTTPHeaderField: "Content-Type")
            request.setValue("application/dns-message", forHTTPHeaderField: "Accept")
            request.httpBody = Data(packet)
            let (data, response) = try await URLSession.shared.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard status == 200 else { throw DNSError.http(status) }
            return try DNSMessage.parse([UInt8](data))
        }
    }

    // MARK: - 系统解析

    static func systemResolve(_ host: String, preference: IPPreference) async throws -> [IPAddress] {
        try await runBlocking {
            var hints = addrinfo()
            switch preference {
            case .auto: hints.ai_family = AF_UNSPEC
            case .v4: hints.ai_family = AF_INET
            case .v6: hints.ai_family = AF_INET6
            }
            hints.ai_socktype = SOCK_DGRAM
            var result: UnsafeMutablePointer<addrinfo>?
            let rc = getaddrinfo(host, nil, &hints, &result)
            guard rc == 0 else { throw DNSError.system(String(cString: gai_strerror(rc))) }
            defer { freeaddrinfo(result) }

            var out: [IPAddress] = []
            var cursor = result
            while let info = cursor {
                if let sa = info.pointee.ai_addr {
                    var storage = sockaddr_storage()
                    let length = min(Int(info.pointee.ai_addrlen), MemoryLayout<sockaddr_storage>.size)
                    memcpy(&storage, sa, length)
                    if let ip = IPAddress(storage: storage), !out.contains(ip) { out.append(ip) }
                }
                cursor = info.pointee.ai_next
            }
            if out.isEmpty { throw DNSError.noRecords }
            return out
        }
    }

    static func systemReverse(_ ip: IPAddress) async throws -> String? {
        try await runBlocking {
            let (addr, length) = ip.socketAddress()
            var storage = addr
            let capacity = 1025 // NI_MAXHOST
            var host = [CChar](repeating: 0, count: capacity)
            let rc = withUnsafePointer(to: &storage) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                    getnameinfo(sa, length, &host, socklen_t(capacity), nil, 0, NI_NAMEREQD)
                }
            }
            guard rc == 0 else { return nil }
            let name = String(cString: host)
            return name == ip.string ? nil : name
        }
    }

    /// 解析 "1.1.1.1"、"1.1.1.1:5353"、"[2606:4700::1111]:53"、"2606:4700::1111"
    static func parseServer(_ text: String) throws -> (IPAddress, UInt16) {
        let s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let ip = IPAddress(s) { return (ip, 53) }
        if s.hasPrefix("["), let close = s.firstIndex(of: "]") {
            let hostPart = String(s[s.index(after: s.startIndex)..<close])
            let rest = s[s.index(after: close)...]
            let port = rest.hasPrefix(":") ? UInt16(rest.dropFirst()) ?? 53 : 53
            if let ip = IPAddress(hostPart) { return (ip, port) }
        }
        if s.filter({ $0 == ":" }).count == 1, let colon = s.firstIndex(of: ":") {
            let hostPart = String(s[..<colon])
            if let ip = IPAddress(hostPart), let port = UInt16(s[s.index(after: colon)...]) { return (ip, port) }
        }
        throw DNSError.invalidServer
    }
}

/// 基于 BSD socket 的 UDP DNS 收发
enum UDPTransport {
    static func exchange(_ packet: [UInt8], server: IPAddress, port: UInt16, timeout: Double) throws -> [UInt8] {
        let fd = Darwin.socket(server.family.addressFamily, SOCK_DGRAM, Int32(IPPROTO_UDP))
        guard fd >= 0 else { throw DNSError.socket(errno) }
        defer { close(fd) }

        let (addr, length) = server.socketAddress(port: port)
        var storage = addr
        let attempts = 2
        let perAttempt = max(0.5, timeout / Double(attempts))

        for _ in 0..<attempts {
            let sent: Int = packet.withUnsafeBytes { buf in
                withUnsafePointer(to: &storage) { ptr in
                    ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                        sendto(fd, buf.baseAddress, buf.count, 0, sa, length)
                    }
                }
            }
            guard sent >= 0 else { throw DNSError.socket(errno) }

            var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            if poll(&pfd, 1, Int32(perAttempt * 1000)) > 0 {
                let capacity = 4096
                var buffer = [UInt8](repeating: 0, count: capacity)
                let n = recv(fd, &buffer, capacity, 0)
                if n > 0 { return Array(buffer[0..<n]) }
            }
        }
        throw DNSError.timeout
    }
}
