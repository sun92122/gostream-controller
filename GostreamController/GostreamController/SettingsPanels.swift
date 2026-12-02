import SwiftUI

/// 上層可切換設定抽屜（完整支援繁中／英文／日文即時切換）
struct SettingsPanelsView: View {
    @Bindable var store: SwitcherStore
    let selectedTab: SettingsTab
    @Environment(\.resolvedLanguage) private var lang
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
                .environment(\.resolvedLanguage, lang)
                .presentationDetents([.medium, .large])
        }
    }

    // MARK: - 1. 音訊混音台

    private var audioMixerPanel: some View {
        let sources = store.capabilities.audioMixSources
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 14) {
                ForEach(sources, id: \.self) { ch in
                    let mode = store.audioEnable[ch] ?? 1
                    let db = store.displayedAudioFader(for: ch)
                    let name = store.label(forAudioSource: ch)
                    let isMic = GSPSourceCatalog.isMicSource(ch, dialect: store.capabilities.dialect)
                    let badge = GSPSourceCatalog.audioShortBadge(for: ch, dialect: store.capabilities.dialect)

                    VStack(spacing: 10) {
                        VStack(spacing: 2) {
                            Text(name)
                                .font(.caption.bold())
                                .lineLimit(1)
                                .foregroundStyle(Color.white)
                            Text(isMic ? "\(badge) · NO AFV" : badge)
                                .font(.system(size: 9, weight: .semibold, design: .monospaced))
                                .foregroundStyle(Color.secondary)
                        }

                        Button {
                            store.cycleAudioEnable(channel: ch)
                        } label: {
                            Text(audioModeLabel(mode))
                                .font(.caption2.monospaced().bold())
                                .frame(width: 68, height: 28)
                                .background(audioModeColor(mode))
                                .foregroundStyle(Color.white)
                                .clipShape(RoundedRectangle(cornerRadius: 6))
                        }
                        .buttonStyle(.plain)

                        Text(String(format: "%+.1f dB", db))
                            .font(.caption2.monospaced())
                            .foregroundStyle(Color.secondary)

                        Slider(
                            value: Binding(
                                get: { store.displayedAudioFader(for: ch) },
                                set: { store.setAudioFader(channel: ch, db: $0) }
                            ),
                            in: -75...10,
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
        let caps = store.capabilities
        return ScrollView {
            HStack(alignment: .top, spacing: 20) {
                VStack(alignment: .leading, spacing: 12) {
                    Text(L10n.t("keyer.uskTitle", lang))
                        .font(.headline)

                    if caps.keyCount == 0 {
                        Text(L10n.t("keyer.noKeyers", lang))
                            .font(.caption)
                            .foregroundStyle(Color.secondary)
                    } else {
                        ForEach(0..<caps.keyCount, id: \.self) { idx in
                            HStack {
                                Text("KEY \(idx + 1)")
                                    .font(.subheadline.monospaced().bold())
                                    .frame(width: 56, alignment: .leading)

                                Picker("Type", selection: Binding(
                                    get: { store.uskType[idx] ?? "Luma" },
                                    set: { store.setUSKType(idx, type: $0) }
                                )) {
                                    Text("Luma").tag("Luma")
                                    Text("Chroma").tag("Chroma")
                                    Text("Pattern").tag("Pattern")
                                    Text("PiP").tag("PIP")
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
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(red: 0.11, green: 0.13, blue: 0.17))
                .clipShape(RoundedRectangle(cornerRadius: 10))

                VStack(alignment: .leading, spacing: 12) {
                    Text(L10n.t("keyer.dskTitle", lang))
                        .font(.headline)

                    if caps.dskCount > 0 {
                        HStack(spacing: 12) {
                            ForEach(0..<caps.dskCount, id: \.self) { idx in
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
                    }

                    HStack {
                        Text(
                            L10n.transitionRateValueLabel(
                                store.transitionStyle,
                                store.transitionRateValue,
                                isSeconds: !store.transitionRateUsesFrames,
                                lang
                            )
                        )
                        .font(.subheadline.monospaced())
                        Spacer()
                        if store.transitionRateUsesFrames {
                            Stepper("", value: Binding(
                                get: { store.transitionRate },
                                set: { store.setTransitionRate($0) }
                            ), in: 5...60, step: 5)
                            .labelsHidden()
                        } else {
                            Stepper("", value: Binding(
                                get: { store.transitionRateValue },
                                set: { store.setTransitionRate($0) }
                            ), in: 0.5...8.0, step: 0.5)
                            .labelsHidden()
                        }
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
        let caps = store.capabilities
        return ScrollView {
            HStack(alignment: .top, spacing: 20) {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text(L10n.t("media.recLiveTitle", lang))
                            .font(.headline)
                        Spacer()
                        if store.isRecording && store.recordDurationSeconds > 0 {
                            Text(formattedDuration(store.recordDurationSeconds))
                                .font(.caption.monospaced().bold())
                                .foregroundStyle(Color.red)
                        }
                    }

                    HStack(spacing: 12) {
                        Button {
                            store.toggleRecording(iso: false)
                        } label: {
                            Label(
                                store.recordStatus == 1 ? L10n.t("media.stopRec", lang) : L10n.t("media.startPgmRec", lang),
                                systemImage: "record.circle"
                            )
                            .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(store.recordStatus == 1 ? .red : .gray)
                        .disabled(store.recordStatus == 2)

                        if caps.supportsISORecord {
                            Button {
                                store.toggleRecording(iso: true)
                            } label: {
                                Label(
                                    store.isISORecording ? L10n.t("media.stopIsoRec", lang) : L10n.t("media.isoRec", lang),
                                    systemImage: "externaldrive.badge.plus"
                                )
                                .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(store.isISORecording ? .red : Color(white: 0.25))
                            .disabled(store.recordStatus == 1)
                        }
                    }

                    if !caps.supportsISORecord {
                        Text(L10n.t("media.isoUnsupported", lang))
                            .font(.caption2)
                            .foregroundStyle(Color.secondary)
                    }

                    Button {
                        store.toggleLive()
                    } label: {
                        Label(
                            liveButtonLabel,
                            systemImage: "dot.radiowaves.left.and.right"
                        )
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(liveButtonTint)
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(red: 0.11, green: 0.13, blue: 0.17))
                .clipShape(RoundedRectangle(cornerRadius: 10))

                VStack(alignment: .leading, spacing: 12) {
                    Text(L10n.t("media.outputTitle", lang))
                        .font(.headline)

                    HStack {
                        Text(L10n.t("media.mvLayout", lang))
                            .font(.subheadline)
                        Spacer()
                        Picker("Multiview", selection: Binding(
                            get: { store.multiViewLayout },
                            set: { store.setMultiViewLayout($0) }
                        )) {
                            Text(L10n.t("media.layoutA", lang)).tag(0)
                            Text(L10n.t("media.layoutB", lang)).tag(1)
                        }
                        .pickerStyle(.segmented)
                        .frame(width: 210)
                    }

                    if caps.videoOutSources.isEmpty {
                        Text(L10n.t("media.noOutputs", lang))
                            .font(.caption)
                            .foregroundStyle(Color.secondary)
                    } else {
                        ForEach(caps.videoOutSources, id: \.self) { outputId in
                            outputPickerRow(title: store.outputTitle(for: outputId), outputId: outputId)
                        }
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

    private var liveButtonLabel: String {
        switch store.liveStatus {
        case 1: return L10n.t("media.stopLive", lang)
        case 2: return L10n.t("media.liveAbnormal", lang)
        default: return L10n.t("media.startLive", lang)
        }
    }

    private var liveButtonTint: Color {
        switch store.liveStatus {
        case 1: return .red
        case 2: return .orange
        default: return .blue
        }
    }

    private func formattedDuration(_ seconds: Int) -> String {
        let hrs = seconds / 3600
        let mins = (seconds % 3600) / 60
        let secs = seconds % 60
        return String(format: "%02d:%02d:%02d", hrs, mins, secs)
    }

    private func outputPickerRow(title: String, outputId: Int) -> some View {
        let options = store.outputSourceOptions(for: outputId)
        let defaultTag = options.first ?? 10010
        return HStack {
            Text(title)
                .font(.subheadline.monospaced())
            Spacer()
            Picker(title, selection: Binding(
                get: { store.outSource[outputId] ?? defaultTag },
                set: { store.setOutSource(outputId: outputId, sourceId: $0) }
            )) {
                ForEach(options, id: \.self) { srcId in
                    Text(store.outputSourceLabel(for: srcId)).tag(srcId)
                }
            }
            .pickerStyle(.menu)
        }
    }

    // MARK: - 4. 連線設定、語言選擇、區網自動探索與即時封包除錯日誌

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
                        Text(L10n.t("sys.connectionTitle", lang))
                            .font(.headline)
                        Spacer()
                        if let myIP = store.scanner.localIPAddress {
                            Text("iPad IP: \(myIP)")
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(Color.secondary)
                        }
                    }

                    HStack(spacing: 8) {
                        TactileValueField(
                            icon: isValidIPv4 ? "network" : "exclamationmark.triangle",
                            iconColor: isValidIPv4 ? .green : .orange,
                            placeholder: L10n.t("sys.ipPlaceholder", lang),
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
                            Label(
                                store.connectionState.isConnected ? L10n.t("sys.reconnect", lang) : L10n.t("sys.connect", lang),
                                systemImage: "bolt.horizontal.fill"
                            )
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.green)
                        .disabled(store.host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                        Button(L10n.t("sys.disconnect", lang)) {
                            store.disconnect()
                        }
                        .buttonStyle(.bordered)

                        Button(L10n.t("sys.sync", lang)) {
                            store.syncAllState()
                        }
                        .buttonStyle(.bordered)
                        .disabled(!store.connectionState.isConnected)
                    }

                    if !store.recentHosts.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(L10n.t("sys.recentHosts", lang))
                                .font(.caption.bold())
                                .foregroundStyle(Color.secondary)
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
                                                    .foregroundStyle(Color.secondary)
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
                                        .foregroundStyle(Color.white)
                                        .clipShape(Capsule())
                                    }
                                }
                            }
                        }
                    }

                    Divider()

                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Label(L10n.t("sys.lanDiscovery", lang), systemImage: "dot.radiowaves.left.and.right")
                                .font(.subheadline.bold())
                            Text(
                                store.scanner.discovered.isEmpty
                                    ? L10n.t("sys.lanDiscoveryHint", lang)
                                    : L10n.lastFoundDevices(store.scanner.discovered.count, lang)
                            )
                            .font(.caption)
                            .foregroundStyle(Color.secondary)
                        }
                        Spacer()
                        Button {
                            store.openDiscoveryAndScan()
                        } label: {
                            Label(L10n.t("sys.openDiscovery", lang), systemImage: "magnifyingglass")
                                .font(.caption.bold())
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.blue)
                    }

                    Divider()

                    // 裝置型號設定（支援自動偵測或手動覆寫機型設定檔）
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Label(L10n.t("sys.deviceProfile", lang), systemImage: "cpu")
                                .font(.subheadline)
                            Spacer()
                            Picker(L10n.t("sys.deviceProfile", lang), selection: $store.selectedModelOverride) {
                                ForEach(OseeModelKind.selectableCases) { model in
                                    Text(model.localizedOptionLabel(in: lang)).tag(model)
                                }
                            }
                            .pickerStyle(.menu)
                        }

                        HStack(spacing: 8) {
                            Text("\(L10n.t("sys.protocol", lang)): \(store.capabilities.dialect.rawValue)")
                                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.white.opacity(0.08))
                                .clipShape(Capsule())
                            Text(store.capabilities.capabilitySummary(in: lang))
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(Color.secondary)
                        }
                    }

                    // 語言切換（預設跟隨系統，支援繁中／英文／日文即時切換）
                    HStack {
                        Label(L10n.t("sys.language", lang), systemImage: "globe")
                            .font(.subheadline)
                        Spacer()
                        Picker(L10n.t("sys.language", lang), selection: $store.appLanguage) {
                            ForEach(AppLanguage.allCases) { option in
                                Text(option.displayName(in: lang)).tag(option)
                            }
                        }
                        .pickerStyle(.menu)
                    }

                    Toggle(L10n.t("sys.pgmLock", lang), isOn: $store.pgmSafetyLock)
                    Toggle(L10n.t("sys.enableFTB", lang), isOn: $store.ftbEnabled)
                    Toggle(L10n.t("sys.keepAwake", lang), isOn: $store.keepScreenAwake)

                    Divider()
                    Text(L10n.t("sys.customSourceNames", lang))
                        .font(.subheadline.bold())
                    let inputSources = store.capabilities.inputSources
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 4), spacing: 8) {
                        ForEach(inputSources, id: \.self) { srcId in
                            let badge = GSPSourceCatalog.shortBadge(for: srcId, dialect: store.capabilities.dialect)
                            let current = store.label(forInputSource: srcId)
                            TactileValueField(
                                placeholder: badge,
                                value: current
                            ) {
                                activeInput = TactileInputRequest(mode: .channelName, initialValue: current) { newName in
                                    store.updateLabel(forSource: srcId, newLabel: newName)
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
                    Text(L10n.t("sys.packetLog", lang))
                        .font(.headline)
                    Spacer()
                    Button(L10n.t("sys.clear", lang)) {
                        store.logs.removeAll()
                    }
                    .font(.caption)
                }

                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 4) {
                        ForEach(store.logs) { entry in
                            HStack(alignment: .top, spacing: 6) {
                                Text(entry.timestamp)
                                    .foregroundStyle(Color.secondary)
                                Text(entry.direction)
                                    .bold()
                                    .foregroundStyle(logColor(entry.direction))
                                    .frame(width: 28, alignment: .leading)
                                Text(entry.message)
                                    .foregroundStyle(Color.white)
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
