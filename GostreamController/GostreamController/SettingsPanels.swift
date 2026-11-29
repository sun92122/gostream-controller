import SwiftUI

/// 上層可切換設定抽屜：影像監看 / 音訊混音台 / Keyer & SuperSource / 媒體與輸出 / 系統與封包監看
struct SettingsPanelsView: View {
    @Bindable var store: SwitcherStore
    let selectedTab: SettingsTab
    @State private var activeInput: TactileInputRequest?

    var body: some View {
        Group {
            switch selectedTab {
            case .monitor:
                StreamMonitorView()
            case .audio:
                audioMixerPanel
            case .keyer:
                keyerPanel
            case .mediaIO:
                mediaAndIOPanel
            case .system:
                systemAndDebugPanel
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(red: 0.06, green: 0.07, blue: 0.09))
        .sheet(item: $activeInput) { req in
            TactileInputSheet(request: req)
                .presentationDetents([.medium, .large])
        }
    }

    // MARK: - 1. 音訊混音台

    private var audioMixerPanel: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 14) {
                ForEach(1...8, id: \.self) { ch in
                    let mode = store.audioEnable[ch] ?? 1
                    let db = store.audioFader[ch] ?? 0.0
                    let name = store.channelNames.indices.contains(ch - 1) ? store.channelNames[ch - 1] : "CH \(ch)"

                    VStack(spacing: 10) {
                        Text(name)
                            .font(.caption.bold())
                            .lineLimit(1)
                            .foregroundStyle(.white)

                        Button {
                            store.cycleAudioEnable(channel: ch)
                        } label: {
                            Text(audioModeLabel(mode))
                                .font(.caption2.monospaced().bold())
                                .frame(width: 68, height: 28)
                                .background(audioModeColor(mode))
                                .foregroundStyle(.white)
                                .clipShape(RoundedRectangle(cornerRadius: 6))
                        }
                        .buttonStyle(.plain)

                        Text(String(format: "%+.1f dB", db))
                            .font(.caption2.monospaced())
                            .foregroundStyle(.secondary)

                        Slider(
                            value: Binding(
                                get: { store.audioFader[ch] ?? 0.0 },
                                set: { store.setAudioFader(channel: ch, db: $0) }
                            ),
                            in: -60...10,
                            step: 0.5
                        )
                        .tint(.green)
                        .frame(width: 110)

                        Button("0 dB") {
                            store.setAudioFader(channel: ch, db: 0.0, force: true)
                        }
                        .font(.caption2.monospaced())
                        .buttonStyle(.bordered)
                    }
                    .padding(12)
                    .background(Color(red: 0.11, green: 0.13, blue: 0.17))
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                }
            }
            .padding(16)
        }
    }

    private func audioModeLabel(_ mode: Int) -> String {
        switch mode {
        case 0: return "OFF"
        case 2: return "AFV"
        default: return "ON"
        }
    }

    private func audioModeColor(_ mode: Int) -> Color {
        switch mode {
        case 0: return Color(white: 0.25)
        case 2: return Color.orange
        default: return Color.green.opacity(0.85)
        }
    }

    // MARK: - 2. Keyer 與轉場速度設定

    private var keyerPanel: some View {
        ScrollView {
            HStack(alignment: .top, spacing: 20) {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Upstream Keyers (USK)")
                        .font(.headline)
                    ForEach(0..<2, id: \.self) { idx in
                        HStack {
                            Text("KEY \(idx + 1)")
                                .font(.subheadline.monospaced().bold())
                                .frame(width: 56, alignment: .leading)

                            Picker("類型", selection: Binding(
                                get: { store.uskType[idx] ?? "Luma" },
                                set: { store.setUSKType(idx, type: $0) }
                            )) {
                                Text("Luma").tag("Luma")
                                Text("Chroma").tag("Chroma")
                                Text("Pattern").tag("Pattern")
                                Text("PiP").tag("Pip")
                            }
                            .pickerStyle(.segmented)

                            Button(store.uskOnAir[idx] == true ? "ON AIR" : "OFF") {
                                store.toggleUSK(idx)
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(store.uskOnAir[idx] == true ? .orange : .gray)
                        }
                    }
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(red: 0.11, green: 0.13, blue: 0.17))
                .clipShape(RoundedRectangle(cornerRadius: 10))

                VStack(alignment: .leading, spacing: 12) {
                    Text("Downstream Keyers & Transition")
                        .font(.headline)

                    HStack(spacing: 12) {
                        ForEach(0..<2, id: \.self) { idx in
                            Button {
                                store.toggleDSK(idx)
                            } label: {
                                Label("DSK \(idx + 1)", systemImage: store.dskOnAir[idx] == true ? "checkmark.circle.fill" : "circle")
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(store.dskOnAir[idx] == true ? .red : .gray)
                        }
                    }

                    Divider()

                    HStack {
                        Text("\(store.transitionStyle) 轉場速度：\(store.transitionRate) 格")
                            .font(.subheadline.monospaced())
                        Spacer()
                        Stepper("", value: Binding(
                            get: { store.transitionRate },
                            set: { store.setTransitionRate($0) }
                        ), in: 5...60, step: 5)
                        .labelsHidden()
                    }
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(red: 0.11, green: 0.13, blue: 0.17))
                .clipShape(RoundedRectangle(cornerRadius: 10))
            }
            .padding(16)
        }
    }

    // MARK: - 3. 錄影、串流與輸出路由

    private var mediaAndIOPanel: some View {
        ScrollView {
            HStack(alignment: .top, spacing: 20) {
                VStack(alignment: .leading, spacing: 12) {
                    Text("錄影與直播串流")
                        .font(.headline)

                    HStack(spacing: 12) {
                        Button {
                            store.toggleRecording(iso: false)
                        } label: {
                            Label(store.isRecording ? "停止錄影" : "開始 PGM 錄影", systemImage: "record.circle")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(store.isRecording ? .red : .gray)

                        Button {
                            store.toggleRecording(iso: true)
                        } label: {
                            Label("ISO 錄影", systemImage: "externaldrive.badge.plus")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                        .disabled(store.isRecording)
                    }

                    Button {
                        store.toggleLive()
                    } label: {
                        Label(store.isLive ? "結束直播 (ON AIR)" : "開始直播串流", systemImage: "dot.radiowaves.left.and.right")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(store.isLive ? .red : .blue)
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(red: 0.11, green: 0.13, blue: 0.17))
                .clipShape(RoundedRectangle(cornerRadius: 10))

                VStack(alignment: .leading, spacing: 12) {
                    Text("輸出路由與 Multiview")
                        .font(.headline)

                    HStack {
                        Text("Multiview 版型")
                            .font(.subheadline)
                        Spacer()
                        Picker("Multiview", selection: Binding(
                            get: { store.multiViewLayout },
                            set: { store.setMultiViewLayout($0) }
                        )) {
                            Text("版型 A").tag(0)
                            Text("版型 B").tag(1)
                        }
                        .pickerStyle(.segmented)
                        .frame(width: 180)
                    }

                    outputPickerRow(title: "HDMI Out 1", outputId: 21001)
                    outputPickerRow(title: "HDMI Out 2", outputId: 21002)
                    outputPickerRow(title: "SDI Out", outputId: 20001)
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(red: 0.11, green: 0.13, blue: 0.17))
                .clipShape(RoundedRectangle(cornerRadius: 10))
            }
            .padding(16)
        }
    }

    private func outputPickerRow(title: String, outputId: Int) -> some View {
        HStack {
            Text(title)
                .font(.subheadline.monospaced())
            Spacer()
            Picker(title, selection: Binding(
                get: { store.outSource[outputId] ?? 10010 },
                set: { store.setOutSource(outputId: outputId, sourceId: $0) }
            )) {
                Text("PGM").tag(10010)
                Text("PVW").tag(10011)
                Text("Multiview").tag(9001)
                Text("MultiSource").tag(5001)
                ForEach(1...4, id: \.self) { ch in
                    Text("IN \(ch)").tag(ch)
                }
            }
            .pickerStyle(.menu)
        }
    }

    // MARK: - 4. 連線設定、區網自動探索、頻道標籤與即時封包除錯日誌

    private var isValidIPv4: Bool {
        let parts = store.host.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ".")
        guard parts.count == 4 else { return false }
        return parts.allSatisfy { part in
            guard let n = Int(part), n >= 0, n <= 255 else { return false }
            return true
        }
    }

    private var systemAndDebugPanel: some View {
        HStack(spacing: 16) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    HStack {
                        Text("導播機連線設定")
                            .font(.headline)
                        Spacer()
                        if let myIP = store.scanner.localIPAddress {
                            Text("iPad IP: \(myIP)")
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(.secondary)
                        }
                    }

                    // 點擊開啟內建觸控鍵盤（完全不受 iPadOS Swift Playgrounds 系統鍵盤 Bug 影響）
                    HStack(spacing: 8) {
                        TactileValueField(
                            icon: isValidIPv4 ? "network" : "exclamationmark.triangle",
                            iconColor: isValidIPv4 ? .green : .orange,
                            placeholder: "例如 192.168.1.50",
                            value: store.host
                        ) {
                            activeInput = TactileInputRequest(mode: .ipAddress, initialValue: store.host) { newValue in
                                store.host = newValue
                            }
                        }

                        TactileValueField(
                            placeholder: "19010",
                            value: "\(store.port)"
                        ) {
                            activeInput = TactileInputRequest(mode: .port, initialValue: "\(store.port)") { newValue in
                                if let p = Int(newValue), p > 0, p <= 65535 {
                                    store.port = p
                                }
                            }
                        }
                        .frame(width: 96)
                    }

                    HStack(spacing: 8) {
                        Button {
                            store.autoReconnect = true
                            store.connect()
                        } label: {
                            Label(store.connectionState.isConnected ? "重新連線" : "連線", systemImage: "bolt.horizontal.fill")
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.green)
                        .disabled(store.host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                        Button("中斷") {
                            store.disconnect()
                        }
                        .buttonStyle(.bordered)

                        Button("同步狀態") {
                            store.syncAllState()
                        }
                        .buttonStyle(.bordered)
                        .disabled(!store.connectionState.isConnected)
                    }

                    if !store.recentHosts.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("最近連線")
                                .font(.caption.bold())
                                .foregroundStyle(.secondary)
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 8) {
                                    ForEach(store.recentHosts, id: \.self) { recentIP in
                                        HStack(spacing: 4) {
                                            Button(recentIP) {
                                                store.connectTo(host: recentIP)
                                            }
                                            .font(.system(size: 12, design: .monospaced))
                                            .buttonStyle(.plain)

                                            Button {
                                                store.removeRecentHost(recentIP)
                                            } label: {
                                                Image(systemName: "xmark")
                                                    .font(.system(size: 9, weight: .bold))
                                                    .foregroundStyle(.secondary)
                                            }
                                            .buttonStyle(.plain)
                                        }
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 5)
                                        .background(
                                            store.host == recentIP
                                                ? Color.green.opacity(0.22)
                                                : Color(red: 0.16, green: 0.18, blue: 0.23)
                                        )
                                        .foregroundStyle(.white)
                                        .clipShape(Capsule())
                                    }
                                }
                            }
                        }
                    }

                    Divider()

                    // 區域網路自動探索觸發列（點擊開啟探索彈窗）
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Label("區域網路裝置探索", systemImage: "dot.radiowaves.left.and.right")
                                .font(.subheadline.bold())
                            Text(
                                store.scanner.discovered.isEmpty
                                    ? "點擊掃描同網段可用導播機"
                                    : "上次探索找到 \(store.scanner.discovered.count) 台可用裝置"
                            )
                            .font(.caption)
                            .foregroundStyle(Color.secondary)
                        }
                        Spacer()
                        Button {
                            store.openDiscoveryAndScan()
                        } label: {
                            Label("開啟探索", systemImage: "magnifyingglass")
                                .font(.caption.bold())
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.blue)
                    }

                    Divider()

                    Toggle("PGM 防誤切保護（需長按切換）", isOn: $store.pgmSafetyLock)
                    Toggle("啟用 FTB 黑畫面按鍵", isOn: $store.ftbEnabled)
                    Toggle("螢幕常亮（直播防休眠）", isOn: $store.keepScreenAwake)

                    Divider()
                    Text("自訂 8 路頻道名稱（點選編輯）")
                        .font(.subheadline.bold())
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 4), spacing: 8) {
                        ForEach(0..<8, id: \.self) { i in
                            TactileValueField(
                                placeholder: "CAM \(i + 1)",
                                value: store.channelNames[i]
                            ) {
                                activeInput = TactileInputRequest(mode: .channelName, initialValue: store.channelNames[i]) { newName in
                                    store.channelNames[i] = newName.isEmpty ? "CAM \(i + 1)" : newName
                                }
                            }
                        }
                    }
                }
                .padding(14)
            }
            .frame(maxWidth: .infinity)
            .background(Color(red: 0.11, green: 0.13, blue: 0.17))
            .clipShape(RoundedRectangle(cornerRadius: 10))

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("即時封包監看（TX / RX）")
                        .font(.headline)
                    Spacer()
                    Button("清除") {
                        store.logs.removeAll()
                    }
                    .font(.caption)
                }

                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 4) {
                        ForEach(store.logs) { entry in
                            HStack(alignment: .top, spacing: 6) {
                                Text(entry.timestamp)
                                    .foregroundStyle(.secondary)
                                Text(entry.direction)
                                    .bold()
                                    .foregroundStyle(logColor(entry.direction))
                                    .frame(width: 28, alignment: .leading)
                                Text(entry.message)
                                    .foregroundStyle(.white)
                            }
                            .font(.system(size: 11, design: .monospaced))
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity)
            .background(Color(red: 0.08, green: 0.09, blue: 0.12))
            .clipShape(RoundedRectangle(cornerRadius: 10))
        }
        .padding(16)
    }

    private func logColor(_ dir: String) -> Color {
        switch dir {
        case "TX": return .cyan
        case "RX": return .green
        default: return .orange
        }
    }
}
