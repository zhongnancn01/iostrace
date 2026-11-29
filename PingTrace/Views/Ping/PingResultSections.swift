import SwiftUI
import Charts

/// Ping 结果内容（实时页面与历史详情共用）
struct PingResultSections: View {
    let target: String
    let address: IPAddress?
    let dns: DNSInfo?
    let geo: IPInfo?
    let replies: [PingReply]
    var mode: PingMode = .icmp
    var port: Int?
    var isRunning = false
    var onPickAddress: ((IPAddress) -> Void)?

    private var stats: PingStats { PingStats(replies: replies) }

    var body: some View {
        VStack(spacing: 16) {
            header
            if !replies.isEmpty {
                statsGrid
                PingChartCard(replies: replies, average: stats.avgRTT)
                repliesCard
            }
        }
    }

    // MARK: 目标信息

    private var header: some View {
        VStack(alignment: .leading, spacing: 12) {
            CardHeader("目标", systemImage: "target") {
                if isRunning {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.mini)
                        Text(address == nil ? "解析中" : "测量中").font(.caption)
                    }
                    .foregroundStyle(.cyan)
                }
            }
            HStack(spacing: 8) {
                Text(target)
                    .font(.system(.title2, design: .rounded).weight(.bold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                Pill(text: mode == .tcp ? "TCP :\(port ?? 0)" : "ICMP",
                     color: mode == .tcp ? .orange : .cyan,
                     systemImage: mode == .tcp ? "arrow.left.arrow.right" : "dot.radiowaves.left.and.right")
            }
            if let address {
                AddressSummary(address: address, geo: geo)
            }
            if let dns {
                DNSInfoView(dns: dns, selected: address, onPick: onPickAddress)
            }
        }
        .glassCard()
    }

    // MARK: 统计

    private var statsGrid: some View {
        let s = stats
        return LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 4), spacing: 10) {
            StatTile(title: "发送", value: "\(s.sent)")
            StatTile(title: "接收", value: "\(s.received)", color: .green)
            StatTile(title: "丢包", value: Format.percent(s.loss), color: s.loss > 0 ? .orange : .green)
            StatTile(title: "抖动", value: Format.ms(s.jitter), unit: "ms")
            StatTile(title: "最小", value: Format.ms(s.minRTT), unit: "ms", color: Theme.latency(s.minRTT))
            StatTile(title: "平均", value: Format.ms(s.avgRTT), unit: "ms", color: Theme.latency(s.avgRTT))
            StatTile(title: "最大", value: Format.ms(s.maxRTT), unit: "ms", color: Theme.latency(s.maxRTT))
            StatTile(title: "标准差", value: Format.ms(s.stddev), unit: "ms")
        }
        .animation(.snappy, value: s.sent)
    }

    // MARK: 明细

    private var repliesCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            CardHeader("回复明细", systemImage: "list.bullet.rectangle") {
                Text("最近 \(min(replies.count, 200)) 条").font(.caption).foregroundStyle(.secondary)
            }
            LazyVStack(spacing: 6) {
                ForEach(replies.suffix(200).reversed()) { reply in
                    PingReplyRow(reply: reply, family: address?.family ?? .v4, port: mode == .tcp ? port : nil)
                    if reply.id != replies.first?.id { Divider().opacity(0.4) }
                }
            }
        }
        .glassCard()
    }
}

struct PingReplyRow: View {
    let reply: PingReply
    let family: IPFamily
    var port: Int? = nil

    var body: some View {
        HStack(spacing: 10) {
            Circle()
                .fill(color)
                .frame(width: 8, height: 8)
                .shadow(color: color.opacity(0.8), radius: 4)
            Text("#\(reply.index)")
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
                .frame(width: 44, alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
                Text(primaryText)
                    .font(.caption.monospaced())
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                if let detail {
                    Text(detail).font(.caption2).foregroundStyle(.secondary)
                }
            }
            Spacer()
            Text(reply.rtt.map { "\(Format.ms($0)) ms" } ?? (reply.status == .timeout ? "超时" : "失败"))
                .font(.system(.subheadline, design: .rounded).weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(color)
        }
        .padding(.vertical, 2)
    }

    private var color: Color {
        switch reply.status {
        case .ok: return Theme.latency(reply.rtt)
        case .ttlExceeded, .refused: return .orange
        default: return .red
        }
    }

    private var primaryText: String {
        switch reply.status {
        case .ok:
            let ip = reply.from?.string ?? "—"
            return port.map { "\(ip) :\($0)" } ?? ip
        case .refused: return "端口关闭（RST）· \(reply.from?.string ?? "?")"
        case .timeout: return port == nil ? "请求超时" : "连接超时（端口被过滤或主机不可达）"
        case .ttlExceeded: return "TTL 超时 · \(reply.from?.string ?? "?")"
        case .unreachable(let code): return ICMPPacket.unreachableDescription(code: code, family: family)
        case .error(let message): return message
        }
    }

    private var detail: String? {
        guard reply.status == .ok else { return nil }
        if port != nil { return "TCP 三次握手完成 · 端口开放" }
        var parts = ["\(reply.bytes) 字节"]
        if let ttl = reply.ttl { parts.append("TTL \(ttl)") }
        return parts.joined(separator: " · ")
    }
}

/// DNS 解析结果
struct DNSInfoView: View {
    let dns: DNSInfo
    let selected: IPAddress?
    var onPick: ((IPAddress) -> Void)?
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                withAnimation(.snappy) { expanded.toggle() }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "server.rack")
                    Text("\(dns.server) · \(dns.mode.shortTitle) · \(Format.ms(dns.durationMs)) ms · \(dns.addresses.count) 条记录")
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.down")
                        .rotationEffect(.degrees(expanded ? 180 : 0))
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)

            if expanded {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(dns.cnames, id: \.self) { name in
                        Label(name, systemImage: "arrow.turn.down.right")
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                    }
                    ForEach(dns.addresses) { ip in
                        Button {
                            onPick?(ip)
                        } label: {
                            HStack {
                                Pill(text: ip.family == .v4 ? "A" : "AAAA", color: ip.family == .v4 ? .cyan : .purple)
                                Text(ip.string).font(.caption.monospaced())
                                Spacer()
                                if ip == selected {
                                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                                } else if onPick != nil {
                                    Image(systemName: "arrow.right.circle").foregroundStyle(.secondary)
                                }
                            }
                        }
                        .buttonStyle(.plain)
                        .disabled(onPick == nil)
                    }
                }
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
    }
}

/// RTT 实时折线图
struct PingChartCard: View {
    let replies: [PingReply]
    let average: Double?

    private var window: [PingReply] { Array(replies.suffix(120)) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            CardHeader("延迟曲线", systemImage: "waveform.path.ecg") {
                if let average {
                    Text("平均 \(Format.ms(average)) ms").font(.caption).foregroundStyle(.secondary)
                }
            }
            Chart {
                ForEach(window) { reply in
                    if let rtt = reply.rtt, reply.status == .ok {
                        AreaMark(x: .value("序号", reply.index), y: .value("延迟", rtt))
                            .interpolationMethod(.catmullRom)
                            .foregroundStyle(LinearGradient(colors: [.cyan.opacity(0.35), .cyan.opacity(0.0)],
                                                            startPoint: .top, endPoint: .bottom))
                        LineMark(x: .value("序号", reply.index), y: .value("延迟", rtt))
                            .interpolationMethod(.catmullRom)
                            .foregroundStyle(Color.cyan)
                            .lineStyle(StrokeStyle(lineWidth: 2))
                    } else {
                        PointMark(x: .value("序号", reply.index), y: .value("延迟", 0))
                            .foregroundStyle(Color.red)
                            .symbol(.cross)
                            .symbolSize(40)
                    }
                }
                if let average {
                    RuleMark(y: .value("平均", average))
                        .foregroundStyle(Color.secondary)
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 4]))
                }
            }
            .chartYAxisLabel("ms")
            .chartXAxis(.hidden)
            .frame(height: 170)
            .animation(.smooth, value: replies.count)
        }
        .glassCard()
    }
}
