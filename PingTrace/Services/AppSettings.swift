import SwiftUI
import MapKit
import Security

enum AppearanceMode: String, CaseIterable, Identifiable {
    case system, dark, light

    var id: String { rawValue }
    var title: String {
        switch self {
        case .system: return "跟随系统"
        case .dark: return "深色"
        case .light: return "浅色"
        }
    }
    var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .dark: return .dark
        case .light: return .light
        }
    }
}

enum MapStyleOption: String, CaseIterable, Identifiable {
    case standard, hybrid, imagery

    var id: String { rawValue }
    var title: String {
        switch self {
        case .standard: return "标准"
        case .hybrid: return "混合"
        case .imagery: return "卫星"
        }
    }
    var systemImage: String {
        switch self {
        case .standard: return "map"
        case .hybrid: return "map.fill"
        case .imagery: return "globe.asia.australia.fill"
        }
    }
    var style: MapStyle {
        switch self {
        case .standard: return .standard(elevation: .realistic, emphasis: .muted, pointsOfInterest: .excludingAll)
        case .hybrid: return .hybrid(elevation: .realistic, pointsOfInterest: .excludingAll)
        case .imagery: return .imagery(elevation: .realistic)
        }
    }
}

/// 全局设置，持久化到 UserDefaults；ipinfo Token 存储在钥匙串中。
@Observable
final class AppSettings {
    static let shared = AppSettings()

    private enum Key {
        static let ipPreference = "ipPreference"
        static let pingCount = "pingCount"
        static let pingInterval = "pingInterval"
        static let pingTimeout = "pingTimeout"
        static let payloadSize = "payloadSize"
        static let pingTTL = "pingTTL"
        static let traceMaxHops = "traceMaxHops"
        static let traceProbes = "traceProbes"
        static let traceTimeout = "traceTimeout"
        static let traceParallel = "traceParallel"
        static let dnsMode = "dnsMode"
        static let dnsServer = "dnsServer"
        static let dohURL = "dohURL"
        static let dnsTimeout = "dnsTimeout"
        static let resolvePTR = "resolvePTR"
        static let geoEnabled = "geoEnabled"
        static let haptics = "haptics"
        static let appearance = "appearance"
        static let mapStyle = "mapStyle"
        static let saveHistory = "saveHistory"
        static let recentTargets = "recentTargets"
        static let tokenAccount = "ipinfo.token"
        static let pingMode = "pingMode"
        static let tcpPort = "tcpPort"
        static let traceMethod = "traceMethod"
        static let udpBasePort = "udpBasePort"
    }

    @ObservationIgnored private let defaults = UserDefaults.standard

    // 通用
    var ipPreference: IPPreference { didSet { defaults.set(ipPreference.rawValue, forKey: Key.ipPreference) } }
    var haptics: Bool { didSet { defaults.set(haptics, forKey: Key.haptics) } }
    var appearance: AppearanceMode { didSet { defaults.set(appearance.rawValue, forKey: Key.appearance) } }
    var saveHistory: Bool { didSet { defaults.set(saveHistory, forKey: Key.saveHistory) } }
    var recentTargets: [String] { didSet { defaults.set(recentTargets, forKey: Key.recentTargets) } }

    // Ping
    var pingMode: PingMode { didSet { defaults.set(pingMode.rawValue, forKey: Key.pingMode) } }
    var tcpPort: Int { didSet { defaults.set(tcpPort, forKey: Key.tcpPort) } }
    var pingCount: Int { didSet { defaults.set(pingCount, forKey: Key.pingCount) } }
    var pingInterval: Double { didSet { defaults.set(pingInterval, forKey: Key.pingInterval) } }
    var pingTimeout: Double { didSet { defaults.set(pingTimeout, forKey: Key.pingTimeout) } }
    var payloadSize: Int { didSet { defaults.set(payloadSize, forKey: Key.payloadSize) } }
    var pingTTL: Int { didSet { defaults.set(pingTTL, forKey: Key.pingTTL) } }

    // Traceroute
    var traceMethod: TraceMethod { didSet { defaults.set(traceMethod.rawValue, forKey: Key.traceMethod) } }
    var udpBasePort: Int { didSet { defaults.set(udpBasePort, forKey: Key.udpBasePort) } }
    var traceMaxHops: Int { didSet { defaults.set(traceMaxHops, forKey: Key.traceMaxHops) } }
    var traceProbes: Int { didSet { defaults.set(traceProbes, forKey: Key.traceProbes) } }
    var traceTimeout: Double { didSet { defaults.set(traceTimeout, forKey: Key.traceTimeout) } }
    var traceParallel: Int { didSet { defaults.set(traceParallel, forKey: Key.traceParallel) } }
    var resolvePTR: Bool { didSet { defaults.set(resolvePTR, forKey: Key.resolvePTR) } }

    // DNS
    var dnsMode: DNSMode { didSet { defaults.set(dnsMode.rawValue, forKey: Key.dnsMode) } }
    var dnsServer: String { didSet { defaults.set(dnsServer, forKey: Key.dnsServer) } }
    var dohURL: String { didSet { defaults.set(dohURL, forKey: Key.dohURL) } }
    var dnsTimeout: Double { didSet { defaults.set(dnsTimeout, forKey: Key.dnsTimeout) } }

    // 归属地与地图
    var geoEnabled: Bool { didSet { defaults.set(geoEnabled, forKey: Key.geoEnabled) } }
    var ipinfoToken: String { didSet { Keychain.set(ipinfoToken, account: Key.tokenAccount) } }
    var mapStyle: MapStyleOption { didSet { defaults.set(mapStyle.rawValue, forKey: Key.mapStyle) } }

    init() {
        let d = UserDefaults.standard
        func value<T>(_ key: String, _ fallback: T) -> T { (d.object(forKey: key) as? T) ?? fallback }

        ipPreference = IPPreference(rawValue: value(Key.ipPreference, "auto")) ?? .auto
        haptics = value(Key.haptics, true)
        appearance = AppearanceMode(rawValue: value(Key.appearance, "system")) ?? .system
        saveHistory = value(Key.saveHistory, true)
        recentTargets = value(Key.recentTargets, [String]())

        pingMode = PingMode(rawValue: value(Key.pingMode, "icmp")) ?? .icmp
        tcpPort = value(Key.tcpPort, 443)
        traceMethod = TraceMethod(rawValue: value(Key.traceMethod, "icmp")) ?? .icmp
        udpBasePort = value(Key.udpBasePort, 33434)
        pingCount = value(Key.pingCount, 10)
        pingInterval = value(Key.pingInterval, 1.0)
        pingTimeout = value(Key.pingTimeout, 2.0)
        payloadSize = value(Key.payloadSize, 56)
        pingTTL = value(Key.pingTTL, 64)

        traceMaxHops = value(Key.traceMaxHops, 30)
        traceProbes = value(Key.traceProbes, 3)
        traceTimeout = value(Key.traceTimeout, 1.5)
        traceParallel = value(Key.traceParallel, 5)
        resolvePTR = value(Key.resolvePTR, true)

        dnsMode = DNSMode(rawValue: value(Key.dnsMode, "system")) ?? .system
        dnsServer = value(Key.dnsServer, "223.5.5.5")
        dohURL = value(Key.dohURL, "https://cloudflare-dns.com/dns-query")
        dnsTimeout = value(Key.dnsTimeout, 3.0)

        geoEnabled = value(Key.geoEnabled, true)
        ipinfoToken = Keychain.get(account: Key.tokenAccount) ?? ""
        mapStyle = MapStyleOption(rawValue: value(Key.mapStyle, "standard")) ?? .standard
    }

    // MARK: - 派生配置

    var resolver: DNSResolver {
        DNSResolver(mode: dnsMode, server: dnsServer, dohURL: dohURL, timeout: dnsTimeout)
    }

    var pingConfig: PingConfig {
        PingConfig(mode: pingMode, port: UInt16(max(1, min(65_535, tcpPort))),
                   count: pingCount, interval: pingInterval, timeout: pingTimeout, payloadSize: payloadSize, ttl: pingTTL)
    }

    var traceConfig: TraceConfig {
        TraceConfig(method: traceMethod, udpBasePort: udpBasePort, maxHops: traceMaxHops, probesPerHop: traceProbes, timeout: traceTimeout,
                    payloadSize: payloadSize, parallelHops: traceParallel)
    }

    func addRecent(_ target: String) {
        var list = recentTargets.filter { $0.caseInsensitiveCompare(target) != .orderedSame }
        list.insert(target, at: 0)
        recentTargets = Array(list.prefix(10))
    }

    func resetToDefaults() {
        ipPreference = .auto; haptics = true
        pingMode = .icmp; tcpPort = 443; traceMethod = .icmp; udpBasePort = 33434
        pingCount = 10; pingInterval = 1; pingTimeout = 2; payloadSize = 56; pingTTL = 64
        traceMaxHops = 30; traceProbes = 3; traceTimeout = 1.5; traceParallel = 5; resolvePTR = true
        dnsMode = .system; dnsServer = "223.5.5.5"; dohURL = "https://cloudflare-dns.com/dns-query"; dnsTimeout = 3
        geoEnabled = true; mapStyle = .standard
    }
}

/// 极简钥匙串封装
enum Keychain {
    private static let service = "PingTrace"

    static func set(_ value: String, account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
        guard !value.isEmpty else { return }
        var item = query
        item[kSecValueData as String] = Data(value.utf8)
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(item as CFDictionary, nil)
    }

    static func get(account: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var out: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess,
              let data = out as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }
}
