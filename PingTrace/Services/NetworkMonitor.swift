import Foundation
import Network
import CFNetwork
import Observation

/// 网络状态监控：连接类型、IPv4 / IPv6 可用性
@Observable
final class NetworkMonitor {
    private(set) var isConnected = true
    private(set) var interfaceName = "—"
    private(set) var symbol = "network"
    private(set) var hasIPv4 = true
    private(set) var hasIPv6 = false
    private(set) var isExpensive = false
    private(set) var isConstrained = false
    /// 是否检测到 VPN / 代理隧道（utun、ipsec、ppp 等）
    private(set) var isVPNActive = false

    @ObservationIgnored private let monitor = NWPathMonitor()

    init() {
        monitor.pathUpdateHandler = { [weak self] path in
            DispatchQueue.main.async { self?.update(path) }
        }
        monitor.start(queue: DispatchQueue(label: "PingTrace.NetworkMonitor"))
    }

    deinit { monitor.cancel() }

    private func update(_ path: NWPath) {
        isConnected = path.status == .satisfied
        hasIPv4 = path.supportsIPv4
        hasIPv6 = path.supportsIPv6
        isExpensive = path.isExpensive
        isConstrained = path.isConstrained
        isVPNActive = Self.detectVPN()
        if path.usesInterfaceType(.wifi) {
            interfaceName = "Wi‑Fi"; symbol = "wifi"
        } else if path.usesInterfaceType(.cellular) {
            interfaceName = "蜂窝网络"; symbol = "antenna.radiowaves.left.and.right"
        } else if path.usesInterfaceType(.wiredEthernet) {
            interfaceName = "有线网络"; symbol = "cable.connector"
        } else if path.status == .satisfied {
            interfaceName = "其他"; symbol = "network"
        } else {
            interfaceName = "未连接"; symbol = "wifi.slash"
        }
    }

    /// 通过系统代理设置中的 __SCOPED__ 接口判断 VPN 是否开启
    static func detectVPN() -> Bool {
        guard let settings = CFNetworkCopySystemProxySettings()?.takeRetainedValue() as? [String: Any],
              let scoped = settings["__SCOPED__"] as? [String: Any] else { return false }
        let prefixes = ["tap", "tun", "utun", "ipsec", "ppp"]
        return scoped.keys.contains { key in prefixes.contains { key.hasPrefix($0) } }
    }

    var stackDescription: String {
        switch (hasIPv4, hasIPv6) {
        case (true, true): return "双栈"
        case (true, false): return "仅 IPv4"
        case (false, true): return "仅 IPv6"
        default: return "无"
        }
    }
}
