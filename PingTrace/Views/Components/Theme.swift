import SwiftUI

enum Theme {
    static let accent = Color.cyan
    static let accentGradient = LinearGradient(colors: [.cyan, .blue, .purple], startPoint: .leading, endPoint: .trailing)

    /// 按延迟着色
    static func latency(_ ms: Double?) -> Color {
        guard let ms else { return .red }
        if ms < 30 { return .green }
        if ms < 80 { return .mint }
        if ms < 150 { return .yellow }
        if ms < 300 { return .orange }
        return .red
    }
}

enum Format {
    static func ms(_ value: Double?) -> String {
        guard let value else { return "—" }
        if value < 10 { return String(format: "%.2f", value) }
        if value < 100 { return String(format: "%.1f", value) }
        return String(format: "%.0f", value)
    }

    static func percent(_ value: Double) -> String {
        value == 0 || value == 100 ? String(format: "%.0f%%", value) : String(format: "%.1f%%", value)
    }

    static func duration(_ seconds: TimeInterval?) -> String {
        guard let seconds else { return "—" }
        if seconds < 60 { return String(format: "%.1f 秒", seconds) }
        return String(format: "%d 分 %02d 秒", Int(seconds) / 60, Int(seconds) % 60)
    }
}

// MARK: - 背景

/// 科技感动态背景：缓慢流动的 Mesh 渐变 + 网格
struct TechBackground: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 20, paused: reduceMotion)) { context in
            let t = Float(context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 3600))
            let cx: Float = 0.5 + 0.12 * sin(t * 0.21)
            let cy: Float = 0.5 + 0.10 * cos(t * 0.17)
            let ry: Float = 0.5 + 0.06 * sin(t * 0.13)
            let bx: Float = 0.5 + 0.08 * cos(t * 0.11)
            let points: [SIMD2<Float>] = [
                SIMD2(0, 0), SIMD2(0.5, 0), SIMD2(1, 0),
                SIMD2(0, 0.5), SIMD2(cx, cy), SIMD2(1, ry),
                SIMD2(0, 1), SIMD2(bx, 1), SIMD2(1, 1)
            ]
            ZStack {
                MeshGradient(width: 3, height: 3, points: points, colors: colors)
                GridOverlay()
                    .opacity(scheme == .dark ? 0.10 : 0.05)
            }
        }
        .ignoresSafeArea()
    }

    private var colors: [Color] {
        if scheme == .dark {
            return [
                Color(red: 0.02, green: 0.04, blue: 0.10), Color(red: 0.03, green: 0.08, blue: 0.20), Color(red: 0.06, green: 0.03, blue: 0.16),
                Color(red: 0.02, green: 0.12, blue: 0.20), Color(red: 0.00, green: 0.22, blue: 0.32), Color(red: 0.10, green: 0.05, blue: 0.26),
                Color(red: 0.01, green: 0.03, blue: 0.08), Color(red: 0.03, green: 0.10, blue: 0.18), Color(red: 0.02, green: 0.02, blue: 0.08)
            ]
        }
        return [
            Color(red: 0.92, green: 0.96, blue: 1.00), Color(red: 0.85, green: 0.93, blue: 1.00), Color(red: 0.93, green: 0.90, blue: 1.00),
            Color(red: 0.86, green: 0.97, blue: 0.99), Color(red: 0.75, green: 0.93, blue: 0.98), Color(red: 0.90, green: 0.88, blue: 1.00),
            Color(red: 0.95, green: 0.97, blue: 1.00), Color(red: 0.88, green: 0.95, blue: 1.00), Color(red: 0.96, green: 0.95, blue: 1.00)
        ]
    }
}

private struct GridOverlay: View {
    var body: some View {
        Canvas { context, size in
            let spacing: CGFloat = 28
            var path = Path()
            var x: CGFloat = 0
            while x <= size.width {
                path.move(to: CGPoint(x: x, y: 0)); path.addLine(to: CGPoint(x: x, y: size.height))
                x += spacing
            }
            var y: CGFloat = 0
            while y <= size.height {
                path.move(to: CGPoint(x: 0, y: y)); path.addLine(to: CGPoint(x: size.width, y: y))
                y += spacing
            }
            context.stroke(path, with: .color(.cyan), lineWidth: 0.5)
        }
        .allowsHitTesting(false)
    }
}

// MARK: - 卡片

extension View {
    /// Liquid Glass 卡片
    func glassCard(cornerRadius: CGFloat = 26, padding: CGFloat = 16, tint: Color? = nil) -> some View {
        self
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .glassEffect(tint.map { Glass.regular.tint($0.opacity(0.18)) } ?? Glass.regular,
                         in: .rect(cornerRadius: cornerRadius))
    }
}

struct CardHeader<Trailing: View>: View {
    let title: String
    let systemImage: String
    @ViewBuilder var trailing: Trailing

    init(_ title: String, systemImage: String, @ViewBuilder trailing: () -> Trailing) {
        self.title = title
        self.systemImage = systemImage
        self.trailing = trailing()
    }

    var body: some View {
        HStack {
            Label(title, systemImage: systemImage)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
            Spacer()
            trailing
        }
    }
}

extension CardHeader where Trailing == EmptyView {
    init(_ title: String, systemImage: String) {
        self.init(title, systemImage: systemImage) { EmptyView() }
    }
}

struct StatTile: View {
    let title: String
    let value: String
    var unit: String? = nil
    var color: Color = .primary

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption2.weight(.medium))
                .foregroundStyle(.secondary)
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(value)
                    .font(.system(.title3, design: .rounded).weight(.bold))
                    .monospacedDigit()
                    .foregroundStyle(color)
                    .contentTransition(.numericText())
                if let unit {
                    Text(unit).font(.caption2).foregroundStyle(.secondary)
                }
            }
            .lineLimit(1)
            .minimumScaleFactor(0.6)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassEffect(.regular, in: .rect(cornerRadius: 18))
    }
}

struct Pill: View {
    let text: String
    var color: Color = .cyan
    var systemImage: String? = nil

    var body: some View {
        HStack(spacing: 4) {
            if let systemImage { Image(systemName: systemImage) }
            Text(text)
        }
        .font(.caption2.weight(.semibold))
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .foregroundStyle(color)
        .background(color.opacity(0.15), in: .capsule)
    }
}

struct ErrorBanner: View {
    let message: String

    var body: some View {
        Label(message, systemImage: "exclamationmark.triangle.fill")
            .font(.subheadline)
            .foregroundStyle(.orange)
            .glassCard(cornerRadius: 20, padding: 14, tint: .orange)
    }
}

struct EmptyStateView: View {
    let systemImage: String
    let title: String
    let message: String

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: systemImage)
                .font(.system(size: 44, weight: .light))
                .foregroundStyle(Theme.accentGradient)
                .symbolEffect(.pulse, options: .repeating)
            Text(title).font(.headline)
            Text(message)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding(.vertical, 32)
        .frame(maxWidth: .infinity)
        .glassCard()
    }
}

/// 一个地址行：IP + 协议族标签 + 归属地
struct AddressSummary: View {
    let address: IPAddress
    let geo: IPInfo?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(address.string)
                    .font(.system(.body, design: .monospaced).weight(.semibold))
                    .textSelection(.enabled)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                Pill(text: address.family.displayName, color: address.family == .v4 ? .cyan : .purple)
            }
            if let geo {
                HStack(spacing: 6) {
                    Text(geo.flag)
                    Text(geo.placeText)
                    if let asn = geo.asn { Text(asn).foregroundStyle(.cyan) }
                    if let org = geo.orgName { Text(org).lineLimit(1) }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
    }
}
