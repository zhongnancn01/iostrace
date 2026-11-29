import Foundation
import CoreLocation

/// ipinfo.io 返回的 IP 归属地信息
struct IPInfo: Codable, Hashable, Sendable {
    var ip: String
    var hostname: String?
    var city: String?
    var region: String?
    var country: String?
    var loc: String?
    var org: String?
    var postal: String?
    var timezone: String?
    var bogon: Bool?
    var anycast: Bool?

    var isBogon: Bool { bogon == true }

    var coordinate: CLLocationCoordinate2D? {
        guard let loc else { return nil }
        let parts = loc.split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
        guard parts.count == 2 else { return nil }
        return CLLocationCoordinate2D(latitude: parts[0], longitude: parts[1])
    }

    /// 例如 "AS13335"
    var asn: String? {
        guard let org, org.hasPrefix("AS") else { return nil }
        return org.split(separator: " ").first.map(String.init)
    }

    /// 去掉 ASN 前缀的运营商 / 组织名称
    var orgName: String? {
        guard let org, !org.isEmpty else { return nil }
        if asn != nil {
            let parts = org.split(separator: " ", maxSplits: 1)
            return parts.count > 1 ? String(parts[1]) : nil
        }
        return org
    }

    var flag: String {
        guard let code = country?.uppercased(), code.count == 2 else { return isBogon ? "🏠" : "🌐" }
        return code.unicodeScalars.compactMap { UnicodeScalar(127_397 + $0.value) }.map { String($0) }.joined()
    }

    var countryName: String? {
        guard let country else { return nil }
        return Locale.current.localizedString(forRegionCode: country) ?? country
    }

    var placeText: String {
        if isBogon { return "私有 / 保留地址" }
        var parts: [String] = []
        for item in [city, region, countryName] {
            if let item, !item.isEmpty, !parts.contains(item) { parts.append(item) }
        }
        return parts.isEmpty ? "未知位置" : parts.joined(separator: " · ")
    }
}

enum IPInfoError: LocalizedError {
    case http(Int, String?)

    var errorDescription: String? {
        switch self {
        case .http(429, _): return "ipinfo 请求过于频繁或额度已用完（HTTP 429）"
        case .http(401, _), .http(403, _): return "ipinfo Token 无效或无权限（HTTP 403）"
        case .http(let code, let message): return message ?? "ipinfo 请求失败（HTTP \(code)）"
        }
    }
}

/// ipinfo.io 查询服务（带内存缓存与请求合并）
actor IPInfoService {
    static let shared = IPInfoService()

    private var cache: [String: IPInfo] = [:]
    private var inflight: [String: Task<IPInfo?, Never>] = [:]
    private(set) var lastError: String?

    private let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 8
        config.urlCache = URLCache(memoryCapacity: 4 << 20, diskCapacity: 32 << 20)
        config.requestCachePolicy = .useProtocolCachePolicy
        return URLSession(configuration: config)
    }()

    func lookup(_ ip: IPAddress, token: String) async -> IPInfo? {
        if ip.isPrivate { return IPInfo(ip: ip.string, bogon: true) }
        if let cached = cache[ip.string] { return cached }
        if let running = inflight[ip.string] { return await running.value }

        let task = Task<IPInfo?, Never> {
            do {
                return try await self.fetch(path: ip.string, token: token)
            } catch {
                self.recordError(error)
                return nil
            }
        }
        inflight[ip.string] = task
        let result = await task.value
        inflight[ip.string] = nil
        if let result { cache[ip.string] = result }
        return result
    }

    /// 查询本机公网出口 IP
    func myInfo(token: String) async throws -> IPInfo {
        try await fetch(path: nil, token: token, bypassCache: true)
    }

    func clearCache() {
        cache.removeAll()
        session.configuration.urlCache?.removeAllCachedResponses()
    }

    private func recordError(_ error: Error) {
        lastError = error.localizedDescription
    }

    private func fetch(path: String?, token: String, bypassCache: Bool = false) async throws -> IPInfo {
        var components = URLComponents()
        components.scheme = "https"
        components.host = "ipinfo.io"
        components.path = path.map { "/\($0)/json" } ?? "/json"
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { components.queryItems = [URLQueryItem(name: "token", value: trimmed)] }
        guard let url = components.url else { throw URLError(.badURL) }

        var request = URLRequest(url: url)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if bypassCache { request.cachePolicy = .reloadIgnoringLocalCacheData }

        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            throw IPInfoError.http(status, Self.errorMessage(from: data))
        }
        return try JSONDecoder().decode(IPInfo.self, from: data)
    }

    private static func errorMessage(from data: Data) -> String? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        if let error = object["error"] as? [String: Any] {
            return (error["message"] as? String) ?? (error["title"] as? String)
        }
        return object["error"] as? String
    }
}
