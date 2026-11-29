import Foundation
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// 导出：文本报告 / JSON / GeoJSON
enum ReportExporter {
    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return f
    }()

    static func text(_ s: PingSnapshot) -> String {
        var lines: [String] = []
        if s.mode == .tcp {
            lines.append("TCPING \(s.target) (\(s.address.string)) 端口 \(s.port ?? 0)")
        } else {
            lines.append("PING \(s.target) (\(s.address.string)) \(s.payloadSize) 字节负载, TTL \(s.ttl)")
        }
        lines.append("时间: \(dateFormatter.string(from: s.startDate))")
        if let dns = s.dns {
            lines.append("DNS: \(dns.server) [\(dns.mode.shortTitle)] \(Format.ms(dns.durationMs)) ms → \(dns.addresses.map(\.string).joined(separator: ", "))")
        }
        if let geo = s.geo {
            lines.append("归属地: \(geo.flag) \(geo.placeText) \(geo.org ?? "")")
        }
        lines.append("")
        for r in s.replies {
            switch r.status {
            case .ok where s.mode == .tcp:
                lines.append("Connected to \(s.address.string):\(s.port ?? 0) seq=\(r.index) time=\(Format.ms(r.rtt)) ms")
            case .refused:
                lines.append("Connection refused (RST) from \(s.address.string):\(s.port ?? 0) seq=\(r.index) time=\(Format.ms(r.rtt)) ms")
            case .ok:
                lines.append("\(r.bytes) bytes from \(r.from?.string ?? s.address.string): icmp_seq=\(r.index)\(r.ttl.map { " ttl=\($0)" } ?? "") time=\(Format.ms(r.rtt)) ms")
            case .timeout:
                lines.append("Request timeout for icmp_seq \(r.index)")
            case .ttlExceeded:
                lines.append("From \(r.from?.string ?? "?") icmp_seq=\(r.index) Time to live exceeded")
            case .unreachable(let code):
                lines.append("From \(r.from?.string ?? "?") icmp_seq=\(r.index) \(ICMPPacket.unreachableDescription(code: code, family: s.address.family))")
            case .error(let message):
                lines.append("icmp_seq=\(r.index) 错误: \(message)")
            }
        }
        let st = s.stats
        lines.append("")
        lines.append("--- \(s.target) ping 统计 ---")
        lines.append("已发送 \(st.sent), 已接收 \(st.received), 丢包 \(Format.percent(st.loss))")
        lines.append("往返 min/avg/max/stddev = \(Format.ms(st.minRTT))/\(Format.ms(st.avgRTT))/\(Format.ms(st.maxRTT))/\(Format.ms(st.stddev)) ms, 抖动 \(Format.ms(st.jitter)) ms")
        lines.append("")
        lines.append("— 由 PingTrace 生成")
        return lines.joined(separator: "\n")
    }

    static func text(_ s: TraceSnapshot) -> String {
        var lines: [String] = []
        lines.append("traceroute [\((s.method ?? .icmp).title)] to \(s.target) (\(s.address.string)), 最多 \(s.maxHops) 跳, 每跳 \(s.probesPerHop) 个探测")
        lines.append("时间: \(dateFormatter.string(from: s.startDate))  耗时: \(Format.duration(s.endDate.timeIntervalSince(s.startDate)))")
        if let dns = s.dns {
            lines.append("DNS: \(dns.server) [\(dns.mode.shortTitle)] \(Format.ms(dns.durationMs)) ms")
        }
        if let origin = s.origin {
            lines.append("出口: \(origin.ip) \(origin.flag) \(origin.placeText) \(origin.org ?? "")")
        }
        lines.append("")
        for hop in s.hops {
            let ttl = String(hop.ttl).leftPad(3)
            guard let ip = hop.primary else {
                lines.append("\(ttl)  * * *")
                continue
            }
            let probes = hop.probes.map { p -> String in
                guard let p, let rtt = p.rtt else { return "*" }
                return "\(Format.ms(rtt)) ms"
            }.joined(separator: "  ")
            var line = "\(ttl)  "
            if let name = hop.hostnames[ip.string] { line += "\(name) (\(ip.string))" } else { line += ip.string }
            line += "  \(probes)"
            if let code = hop.unreachableCode {
                line += "  \(ICMPPacket.unreachableDescription(code: code, family: ip.family))"
            }
            if let geo = hop.geo[ip.string] {
                line += "  [\(geo.flag) \(geo.placeText)\(geo.asn.map { " \($0)" } ?? "")\(geo.orgName.map { " \($0)" } ?? "")]"
            }
            lines.append(line)
            for extra in hop.responders.dropFirst() {
                lines.append("     \(extra.string)")
            }
        }
        lines.append("")
        lines.append(s.reached ? "✓ 已到达目标" : "✗ 未到达目标")
        lines.append("— 由 PingTrace 生成")
        return lines.joined(separator: "\n")
    }

    /// 轨迹的 GeoJSON（LineString + 每跳 Point），可导入 geojson.io / QGIS 等
    static func geoJSON(_ s: TraceSnapshot) -> Data {
        var features: [[String: Any]] = []
        var line: [[Double]] = []
        if let origin = s.origin, let c = origin.coordinate {
            line.append([c.longitude, c.latitude])
            features.append([
                "type": "Feature",
                "geometry": ["type": "Point", "coordinates": [c.longitude, c.latitude]],
                "properties": ["hop": 0, "ip": origin.ip, "name": "origin", "place": origin.placeText]
            ])
        }
        for hop in s.hops {
            guard let ip = hop.primary, let geo = hop.geo[ip.string], let c = geo.coordinate else { continue }
            line.append([c.longitude, c.latitude])
            var props: [String: Any] = ["hop": hop.ttl, "ip": ip.string, "place": geo.placeText]
            if let rtt = hop.avgRTT { props["rtt_ms"] = (rtt * 100).rounded() / 100 }
            if let org = geo.org { props["org"] = org }
            if let name = hop.hostnames[ip.string] { props["hostname"] = name }
            features.append([
                "type": "Feature",
                "geometry": ["type": "Point", "coordinates": [c.longitude, c.latitude]],
                "properties": props
            ])
        }
        if line.count > 1 {
            features.insert([
                "type": "Feature",
                "geometry": ["type": "LineString", "coordinates": line],
                "properties": ["target": s.target, "address": s.address.string]
            ], at: 0)
        }
        let collection: [String: Any] = ["type": "FeatureCollection", "features": features]
        return (try? JSONSerialization.data(withJSONObject: collection, options: [.prettyPrinted, .sortedKeys])) ?? Data()
    }

    static func fileName(_ target: String, _ ext: String) -> String {
        let safe = target.replacingOccurrences(of: ":", with: "-").replacingOccurrences(of: "/", with: "-")
        return "PingTrace-\(safe).\(ext)"
    }
}

/// 可分享的导出文件
struct ExportFile: Transferable {
    let data: Data
    let name: String
    let type: UTType

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .data) { file in
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(file.name)
            try file.data.write(to: url, options: .atomic)
            return SentTransferredFile(url)
        }
    }
}

/// 工具栏中的分享菜单
struct ShareMenu: View {
    let text: String
    let jsonData: Data?
    let geoJSONData: Data?
    let baseName: String

    var body: some View {
        Menu {
            ShareLink(item: text) {
                Label("分享文本报告", systemImage: "doc.plaintext")
            }
            if let jsonData {
                ShareLink(item: ExportFile(data: jsonData, name: "\(baseName).json", type: .json),
                          preview: SharePreview("\(baseName).json")) {
                    Label("导出 JSON", systemImage: "curlybraces")
                }
            }
            if let geoJSONData {
                ShareLink(item: ExportFile(data: geoJSONData, name: "\(baseName).geojson", type: .json),
                          preview: SharePreview("\(baseName).geojson")) {
                    Label("导出 GeoJSON 轨迹", systemImage: "map")
                }
            }
            Button {
                UIPasteboard.general.string = text
            } label: {
                Label("复制报告", systemImage: "doc.on.doc")
            }
        } label: {
            Image(systemName: "square.and.arrow.up")
        }
    }
}

private extension String {
    func leftPad(_ width: Int) -> String {
        count >= width ? self : String(repeating: " ", count: width - count) + self
    }
}
