import SwiftUI
import SwiftData

@main
struct PingTraceApp: App {
    @State private var settings = AppSettings.shared
    @State private var network = NetworkMonitor()
    @State private var router = AppRouter()
    @State private var pingModel = PingViewModel()
    @State private var traceModel = TraceViewModel()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(settings)
                .environment(network)
                .environment(router)
                .environment(pingModel)
                .environment(traceModel)
                .preferredColorScheme(settings.appearance.colorScheme)
                .tint(.cyan)
                .onOpenURL { router.handle(url: $0) }
        }
        .modelContainer(for: SessionRecord.self)
    }
}

enum AppTab: Hashable {
    case ping, trace, history, settings
}

/// 跨页面导航：例如从历史 / 节点详情中“再次 Ping / 追踪”
@Observable
@MainActor
final class AppRouter {
    var tab: AppTab = .ping
    var pendingPing: String?
    var pendingTrace: String?

    func ping(_ target: String) {
        tab = .ping
        pendingPing = target
    }

    func trace(_ target: String) {
        tab = .trace
        pendingTrace = target
    }

    /// 支持 pingtrace://ping/1.1.1.1 与 pingtrace://trace/apple.com
    func handle(url: URL) {
        guard url.scheme == "pingtrace", let action = url.host else { return }
        let target = url.pathComponents.dropFirst().joined(separator: "/")
        guard !target.isEmpty else { return }
        switch action {
        case "ping": ping(target)
        case "trace", "traceroute": trace(target)
        default: break
        }
    }
}

struct RootView: View {
    @Environment(AppRouter.self) private var router

    var body: some View {
        @Bindable var router = router
        TabView(selection: $router.tab) {
            Tab("Ping", systemImage: "dot.radiowaves.left.and.right", value: AppTab.ping) {
                PingView()
            }
            Tab("追踪", systemImage: "point.3.connected.trianglepath.dotted", value: AppTab.trace) {
                TraceView()
            }
            Tab("历史", systemImage: "clock.arrow.circlepath", value: AppTab.history) {
                HistoryView()
            }
            Tab("设置", systemImage: "gearshape", value: AppTab.settings) {
                SettingsView()
            }
        }
        .tabBarMinimizeBehavior(.onScrollDown)
    }
}
