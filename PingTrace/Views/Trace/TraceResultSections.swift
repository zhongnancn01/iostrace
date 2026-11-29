import SwiftUI
import Charts
import UIKit

/// Traceroute 结果内容（实时页面与历史详情共用）
struct TraceResultSections: View {
    let target: String
    let address: IPAddress?
    let targetGeo: IPInfo?
    let dns: DNSInfo?
    let origin: IPInfo?
    let hops: [TraceHop]
    let reached: Bool
    var method: TraceMethod = .icmp
    var isRunning = false
    var progress: Double = 1
    var duration: TimeInterval?
    var onSelectHop: (TraceHop) -> Void
    var onExpandMap: () -> Void

    private var points: [MapPoint] { MapPoint.build(origin: origin, hops: hops, reached: reached) }

    var body: some View {
        VStack(spacing: 16) {
            summary
            mapCard
            if hops.count > 1 { HopLatencyChart(hops: hops) }
            hopList
        }
    }

    private var summary: some View {
        VStack(alignment: .leading, spacing: 12) {
            CardHeader("路由追踪", systemImage: "point.3.connected.trianglepath.dotted") {
                if isRunning {
                    Text("\(Int(progress * 100))%")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.cyan)
                } else if !hops.isEmpty {
                    Pill(text: reached ? "已到达" : "未到达",
                         color: reached ? .green : .orange,
                         systemImage: reached ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
                }
            }
            HStack(spacing: 8) {
                Text(target)
                    .font(.system(.title2, design: .rounded).weight(.bold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                Pill(text: method.title, color: method == .udp ? .orange : .cyan)
            }
            if let address { AddressSummary(address: address, geo: targetGeo) }
            if let dns { DNSInfoView(dns: dns, selected: address) }

            if isRunning {
                ProgressView(value: progress)
                    .tint(.cyan)
                    .animation(.smooth, value: progress)
            }

            HStack(spacing: 10) {
                StatTile(title: "跳数", value: "\(hops.last?.ttl ?? 0)")
                StatTile(title: "终点延迟", value: Format.ms(hops.last(where: { $0.isDestination })?.avgRTT), unit: "ms",
                         color: Theme.latency(hops.last(where: { $0.isDestination })?.avgRTT))
                StatTile(title: "耗时", value: Format.duration(duration))
            }
        }
        .glassCard()
    }

    private var mapCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            CardHeader("轨迹地图", systemImage: "map") {
                Text("\(points.count) 个位置").font(.caption).foregroundStyle(.secondary)
            }
            TraceMapView(points: points, onExpand: onExpandMap, onSelectHop: { ttl in
                if let hop = hops.first(where: { $0.ttl == ttl }) { onSelectHop(hop) }
            })
            .frame(height: 300)
            .clipShape(.rect(cornerRadius: 20))
        }
        .glassCard(padding: 12)
    }

    private var hopList: some View {
        VStack(alignment: .leading, spacing: 8) {
            CardHeader("逐跳详情", systemImage: "list.number")
            LazyVStack(spacing: 4) {
                ForEach(hops) { hop in
                    Button {
                        onSelectHop(hop)
                    } label: {
                        HopRow(hop: hop)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    if hop.id != hops.last?.id { Divider().opacity(0.35) }
                }
                if isRunning {
                    HStack {
                        ProgressView().controlSize(.small)
                        Text("探测中…").font(.caption).foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 8)
                }
            }
        }
        .glassCard()
    }
}

struct HopRow: View {
    let hop: TraceHop

    private var color: Color {
        if hop.isDestination { return .green }
        if hop.primary == nil { return .gray }
        return Theme.latency(hop.avgRTT)
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Text("\(hop.ttl)")
                .font(.system(.subheadline, design: .rounded).weight(.bold))
                .monospacedDigit()
                .frame(width: 34, height: 34)
                .glassEffect(.regular.tint(color.opacity(0.45)), in: .circle)

            VStack(alignment: .leading, spacing: 3) {
                if let ip = hop.primary {
                    HStack(spacing: 6) {
                        Text(ip.string)
                            .font(.system(.subheadline, design: .monospaced).weight(.semibold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.6)
                        if hop.responders.count > 1 {
                            Pill(text: "+\(hop.responders.count - 1)", color: .purple)
                        }
                    }
                    if let name = hop.hostnames[ip.string] {
                        Text(name)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    if let geo = hop.geo[ip.string] {
                        HStack(spacing: 4) {
                            Text("\(geo.flag) \(geo.placeText)")
                            if let asn = geo.asn { Text(asn).foregroundStyle(.cyan) }
                            if let org = geo.orgName { Text(org) }
                        }
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    }
                    if let code = hop.unreachableCode {
                        Text(ICMPPacket.unreachableDescription(code: code, family: ip.family))
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.red)
                    }
                } else if hop.isComplete {
                    Text("* * *  无响应")
                        .font(.subheadline.monospaced())
                        .foregroundStyle(.secondary)
                } else {
                    ProgressView().controlSize(.small)
                }
            }

            Spacer(minLength: 4)

            VStack(alignment: .trailing, spacing: 4) {
                HStack(spacing: 3) {
                    ForEach(hop.probes.indices, id: \.self) { i in
                        ProbeChip(probe: hop.probes[i])
                    }
                }
                if hop.lossPercent > 0 && hop.primary != nil {
                    Text("丢包 \(Format.percent(hop.lossPercent))")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                }
            }
        }
        .padding(.vertical, 4)
    }
}

struct ProbeChip: View {
    let probe: TraceProbe?

    var body: some View {
        Group {
            if let probe {
                if let rtt = probe.rtt {
                    Text(Format.ms(rtt))
                        .foregroundStyle(Theme.latency(rtt))
                } else {
                    Text("*").foregroundStyle(.secondary)
                }
            } else {
                Text("·").foregroundStyle(.tertiary)
            }
        }
        .font(.caption2.monospacedDigit().weight(.semibold))
        .frame(minWidth: 30)
        .padding(.vertical, 3)
        .padding(.horizontal, 2)
        .background(.quaternary.opacity(0.5), in: .capsule)
    }
}

/// 每跳平均延迟柱状图
struct HopLatencyChart: View {
    let hops: [TraceHop]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            CardHeader("逐跳延迟", systemImage: "chart.bar.xaxis")
            Chart(hops) { hop in
                if let avg = hop.avgRTT {
                    BarMark(x: .value("跳", "\(hop.ttl)"), y: .value("延迟", avg))
                        .foregroundStyle(Theme.latency(avg).gradient)
                        .cornerRadius(4)
                    if let best = hop.bestRTT, let worst = hop.worstRTT, worst > best {
                        RuleMark(x: .value("跳", "\(hop.ttl)"), yStart: .value("最小", best), yEnd: .value("最大", worst))
                            .foregroundStyle(Color.primary.opacity(0.5))
                            .lineStyle(StrokeStyle(lineWidth: 1.5))
                    }
                } else {
                    BarMark(x: .value("跳", "\(hop.ttl)"), y: .value("延迟", 0))
                }
            }
            .chartYAxisLabel("ms")
            .frame(height: 150)
        }
        .glassCard()
    }
}

/// 节点详情
struct HopDetailSheet: View {
    let hop: TraceHop
    var onPing: ((IPAddress) -> Void)?
    var onTrace: ((IPAddress) -> Void)?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    ForEach(hop.responders) { ip in
                        responderCard(ip)
                    }
                    if hop.responders.isEmpty {
                        EmptyStateView(systemImage: "eye.slash", title: "该跳无响应",
                                       message: "路由器可能丢弃了 TTL 超时报文，或对 ICMP 进行了限速。")
                    }
                    probesCard
                }
                .padding()
            }
            .navigationTitle("第 \(hop.ttl) 跳")
            .navigationBarTitleDisplayMode(.inline)
        }
        .presentationDetents([.medium, .large])
    }

    private func responderCard(_ ip: IPAddress) -> some View {
        let geo = hop.geo[ip.string]
        return VStack(alignment: .leading, spacing: 12) {
            AddressSummary(address: ip, geo: nil)
            if let name = hop.hostnames[ip.string] {
                LabeledContent("PTR", value: name)
            }
            if let geo, !geo.isBogon {
                Group {
                    LabeledContent("位置", value: "\(geo.flag) \(geo.placeText)")
                    if let org = geo.orgName { LabeledContent("组织", value: org) }
                    if let asn = geo.asn { LabeledContent("ASN", value: asn) }
                    if let tz = geo.timezone { LabeledContent("时区", value: tz) }
                    if let postal = geo.postal { LabeledContent("邮编", value: postal) }
                    if let loc = geo.loc { LabeledContent("坐标", value: loc) }
                    if geo.anycast == true { LabeledContent("Anycast", value: "是") }
                }
                .font(.subheadline)
            } else if geo?.isBogon == true {
                Label("私有 / 保留地址，无公网归属地", systemImage: "house")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            GlassEffectContainer(spacing: 8) {
                HStack(spacing: 8) {
                    if let onPing {
                        Button { onPing(ip) } label: { Label("Ping", systemImage: "dot.radiowaves.left.and.right") }
                    }
                    if let onTrace {
                        Button { onTrace(ip) } label: { Label("追踪", systemImage: "point.3.connected.trianglepath.dotted") }
                    }
                    Button {
                        UIPasteboard.general.string = ip.string
                    } label: {
                        Label("复制", systemImage: "doc.on.doc")
                    }
                }
                .buttonStyle(.glass)
                .controlSize(.small)
            }
        }
        .glassCard()
    }

    private var probesCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            CardHeader("探测结果", systemImage: "waveform")
            ForEach(hop.probes.indices, id: \.self) { i in
                HStack {
                    Text("探测 \(i + 1)").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    if let p = hop.probes[i] {
                        Text(p.from?.string ?? "*").font(.caption.monospaced())
                        Text(p.rtt.map { "\(Format.ms($0)) ms" } ?? "超时")
                            .font(.caption.monospacedDigit().weight(.semibold))
                            .foregroundStyle(Theme.latency(p.rtt))
                    } else {
                        Text("等待中").font(.caption).foregroundStyle(.tertiary)
                    }
                }
            }
        }
        .glassCard()
    }
}
