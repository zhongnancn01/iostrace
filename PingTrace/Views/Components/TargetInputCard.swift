import SwiftUI

/// 目标输入区：Liquid Glass 输入框 + 开始/停止按钮 + 协议选择 + 快捷目标
struct TargetInputCard: View {
    @Binding var host: String
    let isRunning: Bool
    let placeholder: String
    let onStart: () -> Void
    let onStop: () -> Void

    @Environment(AppSettings.self) private var settings
    @Environment(NetworkMonitor.self) private var network
    @FocusState private var focused: Bool

    private static let quickTargets = ["1.1.1.1", "8.8.8.8", "223.5.5.5", "apple.com", "baidu.com",
                                       "google.com", "2606:4700:4700::1111", "2400:3200::1"]

    private var chips: [String] {
        var list = settings.recentTargets
        for t in Self.quickTargets where !list.contains(t) { list.append(t) }
        return Array(list.prefix(14))
    }

    var body: some View {
        @Bindable var settings = settings
        VStack(alignment: .leading, spacing: 12) {
            GlassEffectContainer(spacing: 10) {
                HStack(spacing: 10) {
                    HStack(spacing: 8) {
                        Image(systemName: "scope")
                            .foregroundStyle(.secondary)
                        TextField(placeholder, text: $host)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .keyboardType(.URL)
                            .submitLabel(.go)
                            .focused($focused)
                            .onSubmit(start)
                            .font(.system(.body, design: .monospaced))
                        if !host.isEmpty && !isRunning {
                            Button {
                                host = ""
                            } label: {
                                Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 16)
                    .frame(height: 52)
                    .glassEffect(.regular.interactive(), in: .capsule)

                    Button(action: isRunning ? onStop : start) {
                        Image(systemName: isRunning ? "stop.fill" : "play.fill")
                            .font(.title3.weight(.bold))
                            .frame(width: 36, height: 36)
                            .contentTransition(.symbolEffect(.replace))
                    }
                    .buttonStyle(.glassProminent)
                    .buttonBorderShape(.circle)
                    .tint(isRunning ? .red : .cyan)
                    .disabled(!isRunning && host.trimmingCharacters(in: .whitespaces).isEmpty)
                    .accessibilityLabel(isRunning ? "停止" : "开始")
                }
            }

            HStack(spacing: 10) {
                Picker("协议", selection: $settings.ipPreference) {
                    ForEach(IPPreference.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 220)

                Spacer(minLength: 0)

                Label(network.stackDescription, systemImage: network.symbol)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(network.isConnected ? Color.secondary : Color.red)
                    .labelStyle(.titleAndIcon)
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(chips, id: \.self) { chip in
                        Button {
                            host = chip
                            start()
                        } label: {
                            Text(chip)
                                .font(.caption.monospaced())
                                .lineLimit(1)
                        }
                        .buttonStyle(.glass)
                        .controlSize(.small)
                        .disabled(isRunning)
                    }
                }
                .padding(.vertical, 2)
            }
            .scrollClipDisabled()
        }
    }

    private func start() {
        focused = false
        guard !host.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        onStart()
    }
}
