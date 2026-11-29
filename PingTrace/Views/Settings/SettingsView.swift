import SwiftUI
import SwiftData

struct SettingsView: View {
    @Environment(AppSettings.self) private var settings
    @Environment(NetworkMonitor.self) private var network
    @Environment(\.modelContext) private var context

    @State private var myIP: IPInfo?
    @State private var myIPError: String?
    @State private var loadingMyIP = false
    @State private var dnsTestResult: String?
    @State private var testingDNS = false
    @State private var confirmReset = false

    var body: some View {
        @Bindable var s = settings
        NavigationStack {
            Form {
                networkSection

                Section("通用") {
                    Picker("协议偏好", selection: $s.ipPreference) {
                        ForEach(IPPreference.allCases) { Text($0.title).tag($0) }
                    }
                    Picker("外观", selection: $s.appearance) {
                        ForEach(AppearanceMode.allCases) { Text($0.title).tag($0) }
                    }
                    Toggle("触感反馈", isOn: $s.haptics)
                    Toggle("自动保存历史", isOn: $s.saveHistory)
                }

                Section {
                    Picker("方式", selection: $s.pingMode) {
                        ForEach(PingMode.allCases) { Text($0.title).tag($0) }
                    }
                    if s.pingMode == .tcp {
                        LabeledContent("TCP 端口") {
                            TextField("443", value: $s.tcpPort, format: .number.grouping(.never))
                                .keyboardType(.numberPad)
                                .multilineTextAlignment(.trailing)
                                .font(.body.monospaced())
                        }
                    }
                    Picker("次数", selection: $s.pingCount) {
                        Text("持续").tag(0)
                        ForEach([4, 5, 10, 20, 50, 100, 500], id: \.self) { Text("\($0)").tag($0) }
                    }
                    Picker("间隔", selection: $s.pingInterval) {
                        ForEach([0.2, 0.5, 1.0, 2.0, 5.0], id: \.self) { Text("\(trimmed($0)) 秒").tag($0) }
                    }
                    Picker("超时", selection: $s.pingTimeout) {
                        ForEach([1.0, 2.0, 3.0, 5.0], id: \.self) { Text("\(trimmed($0)) 秒").tag($0) }
                    }
                    Picker("负载大小", selection: $s.payloadSize) {
                        ForEach([16, 32, 56, 64, 128, 256, 512, 1024, 1232, 1452], id: \.self) { Text("\($0) 字节").tag($0) }
                    }
                    Stepper(value: $s.pingTTL, in: 1...255) {
                        LabeledContent("TTL / Hop Limit", value: "\(s.pingTTL)")
                    }
                } header: {
                    Text("Ping")
                } footer: {
                    Text("TCP Ping 测量三次握手耗时：端口开放显示延迟，收到 RST 显示“端口关闭”，无响应为超时。负载与 TTL 仅对 ICMP 生效；1232 字节为 IPv6 最小 MTU 下不分片的上限。")
                }

                Section {
                    Picker("探测协议", selection: $s.traceMethod) {
                        ForEach(TraceMethod.allCases) { Text($0.title).tag($0) }
                    }
                    if s.traceMethod == .udp {
                        Stepper(value: $s.udpBasePort, in: 1024...64000, step: 1) {
                            LabeledContent("UDP 起始端口", value: "\(s.udpBasePort)")
                        }
                    }
                    Stepper(value: $s.traceMaxHops, in: 1...64) {
                        LabeledContent("最大跳数", value: "\(s.traceMaxHops)")
                    }
                    Stepper(value: $s.traceProbes, in: 1...5) {
                        LabeledContent("每跳探测数", value: "\(s.traceProbes)")
                    }
                    Picker("每轮超时", selection: $s.traceTimeout) {
                        ForEach([0.8, 1.0, 1.5, 2.0, 3.0], id: \.self) { Text("\(trimmed($0)) 秒").tag($0) }
                    }
                    Stepper(value: $s.traceParallel, in: 1...16) {
                        LabeledContent("并行跳数", value: s.traceParallel == 1 ? "经典逐跳" : "\(s.traceParallel)")
                    }
                    Toggle("反向解析主机名（PTR）", isOn: $s.resolvePTR)
                } header: {
                    Text("路由追踪")
                } footer: {
                    Text("UDP 模式与系统 traceroute 默认方式相同，适合 ICMP 被过滤的网络；目标需回应“端口不可达”才会显示到达。并行跳数越大越快，出现较多 * 时可调小。")
                }

                dnsSection

                ipinfoSection

                Section("地图") {
                    Picker("地图样式", selection: $s.mapStyle) {
                        ForEach(MapStyleOption.allCases) { Label($0.title, systemImage: $0.systemImage).tag($0) }
                    }
                }

                Section("数据") {
                    Button("清除归属地缓存") {
                        Task { await IPInfoService.shared.clearCache() }
                    }
                    Button("恢复默认设置") { confirmReset = true }
                    Button("清空历史记录", role: .destructive) {
                        try? context.delete(model: SessionRecord.self)
                        try? context.save()
                    }
                }

                Section("关于") {
                    LabeledContent("版本", value: "\(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0") (Build \(Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"))")
                    LabeledContent("探测方式", value: "ICMP · UDP · TCP（无需越狱）")
                    LabeledContent("归属地数据", value: "ipinfo.io")
                    LabeledContent("地图", value: "Apple MapKit")
                }
            }
            .scrollContentBackground(.hidden)
            .background { TechBackground() }
            .navigationTitle("设置")
            .confirmationDialog("恢复所有设置为默认值？", isPresented: $confirmReset, titleVisibility: .visible) {
                Button("恢复默认", role: .destructive) { settings.resetToDefaults() }
            }
            .task { await loadMyIP() }
        }
    }

    // MARK: - 网络

    private var networkSection: some View {
        Section("当前网络") {
            LabeledContent {
                Text(network.isConnected ? network.interfaceName : "未连接")
            } label: {
                Label("连接", systemImage: network.symbol)
            }
            LabeledContent("协议栈") {
                HStack(spacing: 6) {
                    Pill(text: "IPv4", color: network.hasIPv4 ? .green : .gray)
                    Pill(text: "IPv6", color: network.hasIPv6 ? .green : .gray)
                }
            }
            if network.isExpensive || network.isConstrained {
                Label(network.isConstrained ? "低数据模式" : "按流量计费网络", systemImage: "gauge.with.dots.needle.33percent")
                    .foregroundStyle(.orange)
            }
            if let myIP {
                LabeledContent("公网出口", value: myIP.ip)
                LabeledContent("位置", value: "\(myIP.flag) \(myIP.placeText)")
                if let org = myIP.org { LabeledContent("运营商", value: org) }
            } else if let myIPError {
                Text(myIPError).font(.caption).foregroundStyle(.orange)
            }
            Button {
                Task { await loadMyIP() }
            } label: {
                HStack {
                    Text("刷新公网信息")
                    if loadingMyIP { Spacer(); ProgressView() }
                }
            }
            .disabled(loadingMyIP)
        }
    }

    // MARK: - DNS

    @ViewBuilder
    private var dnsSection: some View {
        @Bindable var s = settings
        Section {
            Picker("解析方式", selection: $s.dnsMode) {
                ForEach(DNSMode.allCases) { Text($0.title).tag($0) }
            }
            switch s.dnsMode {
            case .system:
                EmptyView()
            case .udp:
                HStack {
                    TextField("DNS 服务器，如 223.5.5.5", text: $s.dnsServer)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.numbersAndPunctuation)
                        .font(.body.monospaced())
                    Menu {
                        ForEach(DNSResolver.udpPresets, id: \.address) { preset in
                            Button("\(preset.name)  \(preset.address)") { s.dnsServer = preset.address }
                        }
                    } label: {
                        Image(systemName: "list.bullet.circle")
                    }
                }
                if (try? DNSResolver.parseServer(s.dnsServer)) == nil {
                    Text("地址格式无效，支持 1.1.1.1、1.1.1.1:5353、[2606:4700::1111]:53")
                        .font(.caption).foregroundStyle(.red)
                }
            case .doh:
                HStack {
                    TextField("https://…/dns-query", text: $s.dohURL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                        .font(.footnote.monospaced())
                    Menu {
                        ForEach(DNSResolver.dohPresets, id: \.url) { preset in
                            Button(preset.name) { s.dohURL = preset.url }
                        }
                    } label: {
                        Image(systemName: "list.bullet.circle")
                    }
                }
            }
            Picker("查询超时", selection: $s.dnsTimeout) {
                ForEach([1.0, 2.0, 3.0, 5.0], id: \.self) { Text("\(trimmed($0)) 秒").tag($0) }
            }
            Button {
                Task { await testDNS() }
            } label: {
                HStack {
                    Text("测试解析 www.apple.com")
                    if testingDNS { Spacer(); ProgressView() }
                }
            }
            .disabled(testingDNS)
            if let dnsTestResult {
                Text(dnsTestResult).font(.caption.monospaced()).foregroundStyle(.secondary)
            }
        } header: {
            Text("DNS")
        } footer: {
            Text("自定义 DNS 同时用于目标解析与逐跳 PTR 反向解析；DoH 使用 RFC 8484 二进制格式。")
        }
    }

    // MARK: - ipinfo

    @ViewBuilder
    private var ipinfoSection: some View {
        @Bindable var s = settings
        Section {
            Toggle("查询 IP 归属地", isOn: $s.geoEnabled)
            SecureField("ipinfo Access Token（可选）", text: $s.ipinfoToken)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .font(.body.monospaced())
            Link(destination: URL(string: "https://ipinfo.io/signup")!) {
                Label("注册获取免费 Token", systemImage: "arrow.up.right.square")
            }
        } header: {
            Text("IP 归属地（ipinfo.io）")
        } footer: {
            Text("Token 保存在系统钥匙串中。未填写时使用匿名额度，频繁使用可能触发限速。")
        }
    }

    // MARK: - 操作

    private func loadMyIP() async {
        guard settings.geoEnabled else { return }
        loadingMyIP = true
        defer { loadingMyIP = false }
        do {
            myIP = try await IPInfoService.shared.myInfo(token: settings.ipinfoToken)
            myIPError = nil
        } catch {
            myIPError = error.localizedDescription
        }
    }

    private func testDNS() async {
        testingDNS = true
        defer { testingDNS = false }
        do {
            let result = try await settings.resolver.resolve("www.apple.com", preference: settings.ipPreference)
            dnsTestResult = "✓ \(Format.ms(result.durationMs)) ms · \(result.server)\n"
                + result.addresses.map(\.string).joined(separator: "\n")
        } catch {
            dnsTestResult = "✗ \(error.localizedDescription)"
        }
    }

    private func trimmed(_ value: Double) -> String {
        value == value.rounded() ? String(Int(value)) : String(value)
    }
}
