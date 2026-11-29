import SwiftUI
import SwiftData

struct TraceView: View {
    @Environment(TraceViewModel.self) private var model
    @Environment(AppSettings.self) private var settings
    @Environment(NetworkMonitor.self) private var network
    @Environment(AppRouter.self) private var router
    @Environment(\.modelContext) private var context

    @State private var selectedHopTTL: Int?
    @State private var showMap = false

    private var selectedHop: TraceHop? {
        selectedHopTTL.flatMap { ttl in model.hops.first { $0.ttl == ttl } }
    }

    var body: some View {
        @Bindable var model = model
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    TargetInputCard(host: $model.host,
                                    isRunning: model.isRunning,
                                    placeholder: "域名或 IP，如 1.1.1.1",
                                    onStart: start,
                                    onStop: model.stop)

                    if case .failed(let message) = model.phase {
                        ErrorBanner(message: message)
                    }

                    if let warning = model.warning {
                        ErrorBanner(message: warning)
                    } else if network.isVPNActive {
                        Label("检测到 VPN 已开启。VPN / 代理可能接管 ICMP 流量，导致每一跳显示相同 IP，建议关闭后再追踪。",
                              systemImage: "lock.shield")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .glassCard(cornerRadius: 20, padding: 14, tint: .yellow)
                    }

                    if model.phase == .idle {
                        EmptyStateView(systemImage: "point.3.connected.trianglepath.dotted",
                                       title: "ICMP Traceroute",
                                       message: "并行多跳探测，自动查询 PTR 与 ipinfo 归属地，并在地图上绘制动态轨迹。")
                    } else {
                        TraceResultSections(target: model.queriedHost,
                                            address: model.target,
                                            targetGeo: model.targetGeo,
                                            dns: model.dns,
                                            origin: model.origin,
                                            hops: model.hops,
                                            reached: model.hops.last?.isDestination == true,
                                            isRunning: model.isRunning,
                                            progress: model.progress,
                                            duration: model.duration,
                                            onSelectHop: { selectedHopTTL = $0.ttl },
                                            onExpandMap: { showMap = true })
                    }
                }
                .padding(.horizontal)
                .padding(.bottom, 24)
            }
            .scrollDismissesKeyboard(.interactively)
            .background { TechBackground() }
            .navigationTitle("路由追踪")
            .toolbar {
                if let snapshot = model.snapshot, !model.isRunning {
                    ToolbarItem(placement: .topBarTrailing) {
                        ShareMenu(text: ReportExporter.text(snapshot),
                                  jsonData: try? JSONEncoder.snapshot.encode(snapshot),
                                  geoJSONData: ReportExporter.geoJSON(snapshot),
                                  baseName: "PingTrace-trace-\(snapshot.target)")
                    }
                }
            }
            .sheet(isPresented: Binding(get: { selectedHop != nil }, set: { if !$0 { selectedHopTTL = nil } })) {
                if let hop = selectedHop {
                    HopDetailSheet(hop: hop,
                                   onPing: { ip in selectedHopTTL = nil; router.ping(ip.string) },
                                   onTrace: { ip in selectedHopTTL = nil; model.host = ip.string; start() })
                }
            }
            .fullScreenCover(isPresented: $showMap) {
                TraceMapScreen(points: MapPoint.build(origin: model.origin, hops: model.hops,
                                                      reached: model.hops.last?.isDestination == true),
                               hops: model.hops,
                               onSelectHop: { ttl in showMap = false; selectedHopTTL = ttl })
            }
        }
        .sensoryFeedback(.selection, trigger: model.hops.count) { _, _ in settings.haptics }
        .sensoryFeedback(.success, trigger: model.phase) { _, new in settings.haptics && new == .finished }
        .onChange(of: router.pendingTrace, initial: true) { _, target in
            guard let target else { return }
            router.pendingTrace = nil
            model.host = target
            start()
        }
    }

    private func start() {
        model.start(settings: settings, network: network, context: context)
    }
}
