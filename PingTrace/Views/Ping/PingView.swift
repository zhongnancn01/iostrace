import SwiftUI
import SwiftData

struct PingView: View {
    @Environment(PingViewModel.self) private var model
    @Environment(AppSettings.self) private var settings
    @Environment(NetworkMonitor.self) private var network
    @Environment(AppRouter.self) private var router
    @Environment(\.modelContext) private var context

    var body: some View {
        @Bindable var model = model
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    TargetInputCard(host: $model.host,
                                    isRunning: model.isRunning,
                                    placeholder: "域名或 IP，如 apple.com",
                                    onStart: start,
                                    onStop: model.stop)

                    PingModeBar(disabled: model.isRunning)

                    if case .failed(let message) = model.phase {
                        ErrorBanner(message: message)
                    }

                    if model.phase == .idle {
                        EmptyStateView(systemImage: "dot.radiowaves.left.and.right",
                                       title: "ICMP Ping",
                                       message: "支持 ICMP 与 TCP（自定义端口）两种方式，IPv4 / IPv6 双栈、自定义 DNS、持续 Ping 与实时延迟曲线。TCP 模式下也可直接输入 host:port。")
                    } else if model.target != nil || model.isRunning {
                        PingResultSections(target: model.queriedHost,
                                           address: model.target,
                                           dns: model.dns,
                                           geo: model.geo,
                                           replies: model.replies,
                                           mode: model.mode,
                                           port: Int(model.port),
                                           isRunning: model.isRunning,
                                           onPickAddress: { ip in
                                               model.restart(with: ip, settings: settings, network: network, context: context)
                                           })
                    }
                }
                .padding(.horizontal)
                .padding(.bottom, 24)
            }
            .scrollDismissesKeyboard(.interactively)
            .background { TechBackground() }
            .navigationTitle("Ping")
            .toolbar {
                if let snapshot = model.snapshot, !model.isRunning {
                    ToolbarItem(placement: .topBarTrailing) {
                        ShareMenu(text: ReportExporter.text(snapshot),
                                  jsonData: try? JSONEncoder.snapshot.encode(snapshot),
                                  geoJSONData: nil,
                                  baseName: "PingTrace-ping-\(snapshot.target)")
                    }
                }
            }
        }
        .sensoryFeedback(.impact(weight: .light, intensity: 0.5), trigger: model.replies.count) { _, _ in
            settings.haptics
        }
        .sensoryFeedback(.success, trigger: model.phase) { _, new in
            settings.haptics && new == .finished
        }
        .onChange(of: router.pendingPing, initial: true) { _, target in
            guard let target else { return }
            router.pendingPing = nil
            model.host = target
            start()
        }
    }

    private func start() {
        model.start(settings: settings, network: network, context: context)
    }
}
