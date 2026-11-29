import SwiftUI

/// Ping 方式切换：ICMP / TCP，TCP 可指定端口
struct PingModeBar: View {
    let disabled: Bool
    @Environment(AppSettings.self) private var settings
    @FocusState private var portFocused: Bool

    private static let commonPorts: [(Int, String)] = [
        (80, "HTTP"), (443, "HTTPS"), (22, "SSH"), (53, "DNS"), (25, "SMTP"),
        (3306, "MySQL"), (3389, "RDP"), (5432, "PostgreSQL"), (6379, "Redis"), (8080, "HTTP-Alt")
    ]

    var body: some View {
        @Bindable var s = settings
        HStack(spacing: 10) {
            Picker("方式", selection: $s.pingMode.animation(.snappy)) {
                ForEach(PingMode.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .frame(width: 130)

            if s.pingMode == .tcp {
                HStack(spacing: 6) {
                    Text("端口").font(.caption).foregroundStyle(.secondary)
                    TextField("443", value: $s.tcpPort, format: .number.grouping(.never))
                        .keyboardType(.numberPad)
                        .focused($portFocused)
                        .font(.system(.subheadline, design: .monospaced).weight(.semibold))
                        .frame(width: 64)
                        .onChange(of: s.tcpPort) { _, value in
                            let clamped = max(1, min(65_535, value))
                            if clamped != value { s.tcpPort = clamped }
                        }
                    Menu {
                        ForEach(Self.commonPorts, id: \.0) { port, name in
                            Button("\(name)  \(port)") { s.tcpPort = port }
                        }
                    } label: {
                        Image(systemName: "chevron.down.circle")
                    }
                }
                .padding(.horizontal, 12)
                .frame(height: 34)
                .glassEffect(.regular.interactive(), in: .capsule)
                .transition(.move(edge: .trailing).combined(with: .opacity))
            }

            Spacer(minLength: 0)

            Text(s.pingMode == .tcp ? "握手计时" : "Echo")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .disabled(disabled)
        .toolbar {
            if portFocused {
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("完成") { portFocused = false }
                }
            }
        }
    }
}

/// Traceroute 协议切换：ICMP / UDP
struct TraceMethodBar: View {
    let disabled: Bool
    @Environment(AppSettings.self) private var settings

    var body: some View {
        @Bindable var s = settings
        HStack(spacing: 10) {
            Picker("协议", selection: $s.traceMethod) {
                ForEach(TraceMethod.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .frame(width: 130)

            Text(s.traceMethod == .udp
                 ? "UDP 高位端口 \(s.udpBasePort)+，以端口不可达判定到达"
                 : "ICMP Echo，以回显应答判定到达")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(2)
            Spacer(minLength: 0)
        }
        .disabled(disabled)
    }
}
