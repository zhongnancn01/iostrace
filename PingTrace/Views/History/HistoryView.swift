import SwiftUI
import SwiftData

struct HistoryView: View {
    enum Filter: String, CaseIterable, Identifiable {
        case all, ping, trace, favorite
        var id: String { rawValue }
        var title: String {
            switch self {
            case .all: return "全部"
            case .ping: return "Ping"
            case .trace: return "追踪"
            case .favorite: return "收藏"
            }
        }
    }

    @Environment(\.modelContext) private var context
    @Query(sort: \SessionRecord.date, order: .reverse) private var records: [SessionRecord]
    @State private var filter: Filter = .all
    @State private var search = ""
    @State private var confirmClear = false

    private var filtered: [SessionRecord] {
        records.filter { record in
            let matchesFilter: Bool
            switch filter {
            case .all: matchesFilter = true
            case .ping: matchesFilter = record.kind == .ping
            case .trace: matchesFilter = record.kind == .trace
            case .favorite: matchesFilter = record.isFavorite
            }
            guard matchesFilter else { return false }
            guard !search.isEmpty else { return true }
            return record.target.localizedCaseInsensitiveContains(search)
                || record.address.localizedCaseInsensitiveContains(search)
        }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Picker("类型", selection: $filter) {
                        ForEach(Filter.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
                }

                if filtered.isEmpty {
                    ContentUnavailableView(LocalizedStringKey(search.isEmpty ? "暂无记录" : "无匹配结果"),
                                           systemImage: "clock.arrow.circlepath",
                                           description: Text("完成的 Ping 与路由追踪会自动保存在这里。"))
                        .listRowBackground(Color.clear)
                } else {
                    ForEach(filtered) { record in
                        NavigationLink(value: record) {
                            HistoryRow(record: record)
                        }
                        .swipeActions(edge: .leading) {
                            Button {
                                record.isFavorite.toggle()
                            } label: {
                                Label("收藏", systemImage: record.isFavorite ? "star.slash" : "star")
                            }
                            .tint(.yellow)
                        }
                    }
                    .onDelete { offsets in
                        for index in offsets { context.delete(filtered[index]) }
                        try? context.save()
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background { TechBackground() }
            .navigationTitle("历史")
            .searchable(text: $search, prompt: "搜索目标或 IP")
            .navigationDestination(for: SessionRecord.self) { record in
                HistoryDetailView(record: record)
            }
            .toolbar {
                if !records.isEmpty {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button(role: .destructive) {
                            confirmClear = true
                        } label: {
                            Image(systemName: "trash")
                        }
                    }
                }
            }
            .confirmationDialog("清空全部历史记录？", isPresented: $confirmClear, titleVisibility: .visible) {
                Button("清空", role: .destructive) {
                    try? context.delete(model: SessionRecord.self)
                    try? context.save()
                }
            }
        }
    }
}

struct HistoryRow: View {
    let record: SessionRecord

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: record.kind == .ping ? "dot.radiowaves.left.and.right" : "point.3.connected.trianglepath.dotted")
                .font(.headline)
                .foregroundStyle(record.kind == .ping ? Color.cyan : Color.purple)
                .frame(width: 40, height: 40)
                .glassEffect(.regular.tint((record.kind == .ping ? Color.cyan : Color.purple).opacity(0.25)), in: .circle)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(record.target).font(.headline).lineLimit(1)
                    if record.isFavorite { Image(systemName: "star.fill").font(.caption).foregroundStyle(.yellow) }
                }
                Text(record.address).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1)
                Text(record.summary).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Text(record.date, format: .relative(presentation: .named))
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
        .padding(.vertical, 4)
    }
}

struct HistoryDetailView: View {
    let record: SessionRecord
    @Environment(AppRouter.self) private var router
    @State private var selectedHop: TraceHop?
    @State private var showMap = false

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                if let ping = record.pingSnapshot {
                    PingResultSections(target: ping.target, address: ping.address, dns: ping.dns,
                                       geo: ping.geo, replies: ping.replies,
                                       mode: ping.mode ?? .icmp, port: ping.port)
                } else if let trace = record.traceSnapshot {
                    TraceResultSections(target: trace.target, address: trace.address, targetGeo: nil,
                                        dns: trace.dns, origin: trace.origin, hops: trace.hops,
                                        reached: trace.reached,
                                        method: trace.method ?? .icmp,
                                        duration: trace.endDate.timeIntervalSince(trace.startDate),
                                        onSelectHop: { selectedHop = $0 },
                                        onExpandMap: { showMap = true })
                } else {
                    ErrorBanner(message: "记录数据已损坏，无法读取。")
                }
            }
            .padding(.horizontal)
            .padding(.bottom, 24)
        }
        .background { TechBackground() }
        .navigationTitle(record.date.formatted(date: .abbreviated, time: .shortened))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    if record.kind == .ping { router.ping(record.target) } else { router.trace(record.target) }
                } label: {
                    Label("重新运行", systemImage: "arrow.clockwise")
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                shareMenu
            }
        }
        .sheet(item: $selectedHop) { hop in
            HopDetailSheet(hop: hop,
                           onPing: { ip in selectedHop = nil; router.ping(ip.string) },
                           onTrace: { ip in selectedHop = nil; router.trace(ip.string) })
        }
        .fullScreenCover(isPresented: $showMap) {
            if let trace = record.traceSnapshot {
                TraceMapScreen(points: MapPoint.build(origin: trace.origin, hops: trace.hops, reached: trace.reached),
                               hops: trace.hops,
                               onSelectHop: { ttl in
                                   showMap = false
                                   selectedHop = trace.hops.first { $0.ttl == ttl }
                               })
            }
        }
    }

    @ViewBuilder
    private var shareMenu: some View {
        if let ping = record.pingSnapshot {
            ShareMenu(text: ReportExporter.text(ping), jsonData: record.payload, geoJSONData: nil,
                      baseName: "PingTrace-ping-\(ping.target)")
        } else if let trace = record.traceSnapshot {
            ShareMenu(text: ReportExporter.text(trace), jsonData: record.payload,
                      geoJSONData: ReportExporter.geoJSON(trace),
                      baseName: "PingTrace-trace-\(trace.target)")
        }
    }
}
