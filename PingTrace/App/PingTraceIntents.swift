import AppIntents
import Foundation

/// 快捷指令：Ping 指定主机并返回统计结果
struct PingHostIntent: AppIntent {
    static let title: LocalizedStringResource = "Ping 主机"
    static let description = IntentDescription("使用 ICMP Ping 测试指定主机的延迟与丢包。")

    @Parameter(title: "主机或 IP")
    var host: String

    @Parameter(title: "次数", default: 4)
    var count: Int

    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let settings = AppSettings.shared
        let (ip, _) = try await TargetResolver.resolve(host, resolver: settings.resolver,
                                                       preference: settings.ipPreference, hasIPv6: true)
        var config = settings.pingConfig
        config.count = max(1, min(count, 50))
        config.interval = 0.5

        var replies: [PingReply] = []
        for try await reply in PingEngine.run(target: ip, config: config) {
            replies.append(reply)
        }
        let stats = PingStats(replies: replies)
        let text = "\(host)（\(ip.string)）：收到 \(stats.received)/\(stats.sent)，平均 \(Format.ms(stats.avgRTT)) ms，丢包 \(Format.percent(stats.loss))"
        return .result(value: text, dialog: "\(text)")
    }
}

/// 快捷指令：在 App 中打开路由追踪
struct TraceHostIntent: AppIntent {
    static let title: LocalizedStringResource = "路由追踪"
    static let description = IntentDescription("打开 PingTrace 并对指定主机执行 Traceroute。")

    @Parameter(title: "主机或 IP")
    var host: String

    func perform() async throws -> some IntentResult & OpensIntent {
        let encoded = host.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? host
        guard let url = URL(string: "pingtrace://trace/\(encoded)") else { throw URLError(.badURL) }
        return .result(opensIntent: OpenURLIntent(url))
    }
}

struct PingTraceShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: PingHostIntent(),
                    phrases: ["用 \(.applicationName) Ping", "\(.applicationName) 测试延迟"],
                    shortTitle: "Ping 主机",
                    systemImageName: "dot.radiowaves.left.and.right")
        AppShortcut(intent: TraceHostIntent(),
                    phrases: ["用 \(.applicationName) 追踪路由"],
                    shortTitle: "路由追踪",
                    systemImageName: "point.3.connected.trianglepath.dotted")
    }
}
