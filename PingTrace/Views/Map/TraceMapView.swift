import SwiftUI
import MapKit
import CoreLocation

/// 地图上的一个节点（相近位置的连续跳会合并为一个点）
struct MapPoint: Identifiable, Equatable {
    enum Kind: Equatable { case origin, hop, destination }

    let id: String
    let latitude: Double
    let longitude: Double
    var hops: [Int]
    let title: String
    var subtitle: String
    var rtt: Double?
    var kind: Kind

    var coordinate: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: latitude, longitude: longitude) }

    var label: String {
        guard let first = hops.first, let last = hops.last else { return "" }
        return first == last ? "\(first)" : "\(first)-\(last)"
    }

    static func build(origin: IPInfo?, hops: [TraceHop], reached: Bool) -> [MapPoint] {
        var points: [MapPoint] = []
        if let origin, let c = origin.coordinate {
            points.append(MapPoint(id: "origin", latitude: c.latitude, longitude: c.longitude, hops: [],
                                   title: "我的出口 \(origin.ip)", subtitle: "\(origin.flag) \(origin.placeText)",
                                   rtt: nil, kind: .origin))
        }
        let finalTTL = reached ? hops.last?.ttl : nil
        for hop in hops {
            guard let ip = hop.primary, let geo = hop.geo[ip.string], !geo.isBogon, let c = geo.coordinate else { continue }
            let isFinal = hop.ttl == finalTTL
            if var last = points.last, GeoMath.distance(last.coordinate, c) < 30_000 {
                last.hops.append(hop.ttl)
                if let rtt = hop.avgRTT { last.rtt = rtt }
                if isFinal { last.kind = .destination }
                points[points.count - 1] = last
            } else {
                points.append(MapPoint(id: "hop-\(hop.ttl)", latitude: c.latitude, longitude: c.longitude,
                                       hops: [hop.ttl], title: ip.string,
                                       subtitle: "\(geo.flag) \(geo.placeText)",
                                       rtt: hop.avgRTT, kind: isFinal ? .destination : .hop))
            }
        }
        return points
    }
}

enum GeoMath {
    static func distance(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> Double {
        CLLocation(latitude: a.latitude, longitude: a.longitude)
            .distance(from: CLLocation(latitude: b.latitude, longitude: b.longitude))
    }

    /// 大圆插值（与 geodesic 折线保持一致）
    static func interpolate(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D, _ f: Double) -> CLLocationCoordinate2D {
        let φ1 = a.latitude * .pi / 180, λ1 = a.longitude * .pi / 180
        let φ2 = b.latitude * .pi / 180, λ2 = b.longitude * .pi / 180
        let h = pow(sin((φ2 - φ1) / 2), 2) + cos(φ1) * cos(φ2) * pow(sin((λ2 - λ1) / 2), 2)
        let d = 2 * asin(min(1, sqrt(h)))
        guard d > 1e-9 else { return a }
        let A = sin((1 - f) * d) / sin(d)
        let B = sin(f * d) / sin(d)
        let x = A * cos(φ1) * cos(λ1) + B * cos(φ2) * cos(λ2)
        let y = A * cos(φ1) * sin(λ1) + B * cos(φ2) * sin(λ2)
        let z = A * sin(φ1) + B * sin(φ2)
        let φ = atan2(z, sqrt(x * x + y * y))
        let λ = atan2(y, x)
        return CLLocationCoordinate2D(latitude: φ * 180 / .pi, longitude: λ * 180 / .pi)
    }

    static func easeInOut(_ t: Double) -> Double {
        t < 0.5 ? 4 * t * t * t : 1 - pow(-2 * t + 2, 3) / 2
    }
}

/// 可视化路由轨迹地图：节点依次点亮，渐变光束沿大圆路径推进
struct TraceMapView: View {
    let points: [MapPoint]
    var showsControls = true
    var onExpand: (() -> Void)?
    var onSelectHop: ((Int) -> Void)?

    @Environment(AppSettings.self) private var settings
    @State private var position: MapCameraPosition = .automatic
    @State private var progress: Double = 0
    @State private var isAnimating = false
    @State private var animation: Task<Void, Never>?

    private var coordinates: [CLLocationCoordinate2D] { points.map(\.coordinate) }

    private var revealed: [CLLocationCoordinate2D] {
        guard !points.isEmpty else { return [] }
        let p = max(0, min(progress, Double(points.count - 1)))
        let whole = Int(p.rounded(.down))
        var coords = Array(coordinates[0...whole])
        let fraction = p - Double(whole)
        if fraction > 0.001, whole + 1 < points.count {
            coords.append(GeoMath.interpolate(coordinates[whole], coordinates[whole + 1], fraction))
        }
        return coords
    }

    var body: some View {
        Map(position: $position) {
            if coordinates.count > 1 {
                MapPolyline(coordinates: coordinates, contourStyle: .geodesic)
                    .stroke(Color.white.opacity(0.35),
                            style: StrokeStyle(lineWidth: 2, lineCap: .round, dash: [4, 6]))
            }
            if revealed.count > 1 {
                MapPolyline(coordinates: revealed, contourStyle: .geodesic)
                    .stroke(Theme.accentGradient,
                            style: StrokeStyle(lineWidth: 4, lineCap: .round, lineJoin: .round))
            }
            ForEach(Array(points.enumerated()), id: \.element.id) { index, point in
                Annotation(point.title, coordinate: point.coordinate, anchor: .center) {
                    HopPin(point: point, active: Double(index) <= progress + 0.05)
                        .onTapGesture {
                            if let first = point.hops.first { onSelectHop?(first) }
                        }
                }
                .annotationTitles(.hidden)
            }
            if isAnimating, let head = revealed.last {
                Annotation("", coordinate: head, anchor: .center) {
                    PulseDot()
                }
                .annotationTitles(.hidden)
            }
        }
        .mapStyle(settings.mapStyle.style)
        .mapControls {
            MapCompass()
            MapScaleView()
        }
        .overlay(alignment: .topTrailing) {
            if showsControls { controls.padding(10) }
        }
        .overlay {
            if points.isEmpty {
                Label("等待归属地数据…", systemImage: "location.magnifyingglass")
                    .font(.footnote.weight(.medium))
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .glassEffect(.regular, in: .capsule)
            }
        }
        .onAppear {
            progress = 0
            animate(to: Double(max(0, points.count - 1)))
        }
        .onDisappear { animation?.cancel() }
        .onChange(of: points) { old, new in
            guard old.count != new.count || old.map(\.id) != new.map(\.id) else { return }
            withAnimation(.smooth(duration: 0.8)) { position = .automatic }
            animate(to: Double(max(0, new.count - 1)))
        }
    }

    private var controls: some View {
        GlassEffectContainer(spacing: 8) {
            VStack(spacing: 8) {
                Button {
                    progress = 0
                    animate(to: Double(max(0, points.count - 1)), from: 0)
                    withAnimation(.smooth) { position = .automatic }
                } label: {
                    Image(systemName: "play.circle").frame(width: 22, height: 22)
                }
                .accessibilityLabel("重播轨迹")

                Menu {
                    Picker("地图样式", selection: Bindable(settings).mapStyle) {
                        ForEach(MapStyleOption.allCases) { Label($0.title, systemImage: $0.systemImage).tag($0) }
                    }
                } label: {
                    Image(systemName: "square.3.layers.3d").frame(width: 22, height: 22)
                }
                .accessibilityLabel("地图样式")

                if let onExpand {
                    Button(action: onExpand) {
                        Image(systemName: "arrow.up.left.and.arrow.down.right").frame(width: 22, height: 22)
                    }
                    .accessibilityLabel("全屏地图")
                }
            }
            .buttonStyle(.glass)
            .buttonBorderShape(.circle)
        }
    }

    private func animate(to target: Double, from start: Double? = nil) {
        animation?.cancel()
        let begin = start ?? min(progress, target)
        let distance = max(0, target - begin)
        guard distance > 0 else {
            progress = target
            isAnimating = false
            return
        }
        let duration = min(8, max(0.9, distance * 0.75))
        isAnimating = true
        animation = Task { @MainActor in
            let t0 = Date()
            while !Task.isCancelled {
                let t = min(1, Date().timeIntervalSince(t0) / duration)
                progress = begin + distance * GeoMath.easeInOut(t)
                if t >= 1 { break }
                try? await Task.sleep(for: .milliseconds(30))
            }
            if !Task.isCancelled { isAnimating = false }
        }
    }
}

struct HopPin: View {
    let point: MapPoint
    let active: Bool

    private var color: Color {
        switch point.kind {
        case .origin: return .blue
        case .destination: return .green
        case .hop: return Theme.latency(point.rtt)
        }
    }

    var body: some View {
        Group {
            switch point.kind {
            case .origin: Image(systemName: "location.fill")
            case .destination: Image(systemName: "flag.checkered")
            case .hop: Text(point.label)
            }
        }
        .font(.caption.weight(.heavy))
        .foregroundStyle(.white)
        .frame(minWidth: 30, minHeight: 30)
        .padding(.horizontal, point.label.count > 2 ? 6 : 0)
        .glassEffect(.regular.tint(color.opacity(0.8)), in: .capsule)
        .shadow(color: color.opacity(active ? 0.7 : 0), radius: 8)
        .scaleEffect(active ? 1 : 0.55)
        .opacity(active ? 1 : 0.4)
        .animation(.spring(duration: 0.45, bounce: 0.45), value: active)
    }
}

struct PulseDot: View {
    @State private var pulse = false

    var body: some View {
        ZStack {
            Circle()
                .stroke(Color.cyan, lineWidth: 2)
                .frame(width: 14, height: 14)
                .scaleEffect(pulse ? 2.8 : 1)
                .opacity(pulse ? 0 : 0.9)
            Circle()
                .fill(Color.white)
                .frame(width: 10, height: 10)
                .shadow(color: .cyan, radius: 6)
        }
        .onAppear {
            withAnimation(.easeOut(duration: 1).repeatForever(autoreverses: false)) { pulse = true }
        }
    }
}

/// 全屏地图
struct TraceMapScreen: View {
    let points: [MapPoint]
    let hops: [TraceHop]
    var onSelectHop: ((Int) -> Void)?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ZStack(alignment: .bottom) {
            TraceMapView(points: points, onSelectHop: onSelectHop)
                .ignoresSafeArea()

            ScrollView(.horizontal, showsIndicators: false) {
                GlassEffectContainer(spacing: 10) {
                    HStack(spacing: 10) {
                        ForEach(hops) { hop in
                            Button {
                                onSelectHop?(hop.ttl)
                            } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("第 \(hop.ttl) 跳").font(.caption2).foregroundStyle(.secondary)
                                    Text(hop.primary?.string ?? "* * *")
                                        .font(.caption.monospaced().weight(.semibold))
                                        .lineLimit(1)
                                    Text("\(hop.primaryGeo?.flag ?? "") \(Format.ms(hop.avgRTT)) ms")
                                        .font(.caption2)
                                        .foregroundStyle(Theme.latency(hop.avgRTT))
                                }
                                .frame(width: 150, alignment: .leading)
                                .padding(12)
                            }
                            .buttonStyle(.plain)
                            .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 18))
                        }
                    }
                    .padding(.horizontal)
                }
            }
            .padding(.bottom, 12)
        }
        .overlay(alignment: .topLeading) {
            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark").font(.headline).frame(width: 28, height: 28)
            }
            .buttonStyle(.glass)
            .buttonBorderShape(.circle)
            .padding()
        }
    }
}
