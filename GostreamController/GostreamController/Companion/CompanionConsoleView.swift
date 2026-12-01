import SwiftUI
import UIKit

/// 原生 iPadOS 觸控優先 Bitfocus Companion 控制台
/// 支援 Satellite TCP (:16622) 即時表面同步 + HTTP API (:8000) 觸發、樣式回寫、變數監控與全螢幕角落 Safari 捷徑
struct CompanionConsoleView: View {
    @Bindable var companion: CompanionStore
    @Binding var showConnectionBar: Bool
    @Binding var showInspector: Bool

    @Environment(\.resolvedLanguage) private var lang
    @Environment(\.openURL) private var openURL

    @State private var activeInput: TactileInputRequest?
    @State private var editingCoord: CompanionCoord?
    @State private var preferSatelliteBitmaps: Bool = false

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            VStack(spacing: 0) {
                if showConnectionBar {
                    companionToolbar
                }

                HStack(spacing: 0) {
                    tactileDeckArea
                        .frame(maxWidth: .infinity, maxHeight: .infinity)

                    if showInspector {
                        inspectorDrawer
                            .frame(width: 330)
                            .transition(.move(edge: .trailing))
                    }
                }
            }

            // 當上方連線工具列收合進入全螢幕鍵盤時，右下角保留展開與「在 Safari 開啟原版後台／Web Buttons」快捷膠囊
            if !showConnectionBar {
                floatingCornerCapsule
                    .padding(14)
            }
        }
        .background(Color(red: 0.06, green: 0.07, blue: 0.09))
        .sheet(isPresented: $companion.showDiscoverySheet) {
            CompanionDiscoverySheet(companion: companion)
                .environment(\.resolvedLanguage, lang)
                .presentationDetents([.medium, .large])
        }
        .sheet(item: $activeInput) { req in
            TactileInputSheet(request: req)
                .environment(\.resolvedLanguage, lang)
                .presentationDetents([.medium, .large])
        }
        .sheet(item: $editingCoord) { coord in
            let rt = companion.runtimeState(row: coord.row, column: coord.col)
            CompanionButtonEditorSheet(companion: companion, coord: coord, runtime: rt)
                .environment(\.resolvedLanguage, lang)
                .presentationDetents([.large])
        }
    }

    // MARK: - 頂部連線、網格密度與 LIVE / EDIT 模式列

    private var companionToolbar: some View {
        HStack(spacing: 10) {
            TactileValueField(
                icon: "server.rack",
                iconColor: companion.isConnected ? .green : .secondary,
                placeholder: "192.168.1.50",
                value: companion.host
            ) {
                activeInput = TactileInputRequest(mode: .ipAddress, initialValue: companion.host) { newIP in
                    companion.connectTo(host: newIP)
                }
            }
            .frame(width: 162)

            TactileValueField(
                icon: "globe",
                iconColor: companion.isHTTPConnected ? .green : .secondary,
                placeholder: "8000",
                value: "\(companion.port)"
            ) {
                activeInput = TactileInputRequest(mode: .port, initialValue: "\(companion.port)") { newPort in
                    if let p = Int(newPort), p > 0, p <= 65535 {
                        companion.connectTo(host: companion.host, port: p)
                    }
                }
            }
            .frame(width: 88)

            HStack(spacing: 4) {
                Button {
                    companion.satelliteEnabled.toggle()
                } label: {
                    Image(systemName: companion.satelliteEnabled ? "bolt.horizontal.fill" : "bolt.slash")
                        .font(.caption.bold())
                        .frame(width: 30, height: 34)
                        .background(
                            companion.isSatelliteConnected
                                ? Color.cyan.opacity(0.24)
                                : (companion.satelliteEnabled ? Color.blue.opacity(0.18) : Color(white: 0.16))
                        )
                        .foregroundStyle(companion.isSatelliteConnected ? Color.cyan : (companion.satelliteEnabled ? Color.white : Color.secondary))
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                }
                .buttonStyle(.plain)

                if companion.satelliteEnabled {
                    TactileValueField(
                        placeholder: "16622",
                        value: "\(companion.satellitePort)"
                    ) {
                        activeInput = TactileInputRequest(mode: .port, initialValue: "\(companion.satellitePort)") { newPort in
                            if let p = Int(newPort), p > 0, p <= 65535 {
                                companion.connectTo(host: companion.host, satellitePort: p)
                            }
                        }
                    }
                    .frame(width: 76)
                }
            }

            Button {
                companion.openDiscoveryAndScan()
            } label: {
                Label(L10n.t("comp.scan", lang), systemImage: "dot.radiowaves.left.and.right")
                    .font(.caption.bold())
            }
            .buttonStyle(.borderedProminent)
            .tint(.blue)

            Button {
                companion.reconnectAll()
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .buttonStyle(.bordered)
            .accessibilityLabel(L10n.t("comp.reconnect", lang))

            Spacer()

            // 版型網格密度快速切換（含 3x5 STREAM DECK / 4x8 STREAM DECK XL）
            Menu {
                ForEach(CompanionGridPreset.allCases) { preset in
                    Button {
                        companion.gridPreset = preset
                    } label: {
                        HStack {
                            Text(preset.displayName)
                            if companion.gridPreset == preset {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }
                Divider()
                Toggle(L10n.t("comp.bitmapMode", lang), isOn: $preferSatelliteBitmaps)
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "square.grid.3x3")
                    Text(companion.gridPreset.displayName)
                        .font(.caption.monospaced().bold())
                }
                .padding(.horizontal, 10)
                .frame(height: 32)
                .background(Color(red: 0.14, green: 0.17, blue: 0.23))
                .foregroundStyle(Color.white)
                .clipShape(RoundedRectangle(cornerRadius: 8))
            }

            // LIVE 觸發 / EDIT 設定 雙態切換
            Picker("Mode", selection: $companion.isEditMode) {
                Text(L10n.t("comp.liveMode", lang)).tag(false)
                Text(L10n.t("comp.editMode", lang)).tag(true)
            }
            .pickerStyle(.segmented)
            .frame(width: 170)
            .onChange(of: companion.isEditMode) { _, editing in
                if !editing {
                    companion.swapSource = nil
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Color(red: 0.09, green: 0.11, blue: 0.15))
        .overlay(
            Rectangle()
                .frame(height: 1)
                .foregroundColor(Color(white: 0.20)),
            alignment: .bottom
        )
    }

    // MARK: - 主觸控鍵盤區（分頁列 + 按鍵矩陣）

    private var tactileDeckArea: some View {
        VStack(spacing: 12) {
            pageNavigationBar

            if companion.isEditMode {
                editModeBanner
            }

            buttonGridMatrix
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .padding(14)
    }

    private var pageNavigationBar: some View {
        HStack(spacing: 10) {
            Button {
                companion.selectPage(companion.apiPage - 1)
            } label: {
                Image(systemName: "chevron.left")
                    .font(.subheadline.bold())
                    .frame(width: 38, height: 36)
                    .background(Color(red: 0.13, green: 0.16, blue: 0.21))
                    .foregroundStyle(companion.apiPage > 1 ? Color.white : Color.secondary)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
            }
            .buttonStyle(.plain)
            .disabled(companion.apiPage <= 1)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    let maxPill = max(6, companion.apiPage, companion.satelliteSyncedPage)
                    ForEach(1...maxPill, id: \.self) { page in
                        let isSelected = companion.apiPage == page
                        let isSatHere = companion.isSatelliteConnected && companion.satelliteSyncedPage == page

                        Button {
                            companion.selectPage(page)
                            if page == companion.satelliteSyncedPage {
                                companion.useSatelliteSync = true
                            }
                        } label: {
                            HStack(spacing: 5) {
                                Text("\(page)")
                                    .font(.system(size: 12, weight: .bold, design: .monospaced))
                                Text(companion.pageDisplayName(page))
                                    .font(.system(size: 12, weight: .semibold))
                                if isSatHere {
                                    Circle()
                                        .fill(Color.cyan)
                                        .frame(width: 6, height: 6)
                                }
                            }
                            .padding(.horizontal, 12)
                            .frame(height: 36)
                            .background(isSelected ? Color.blue.opacity(0.85) : Color(red: 0.13, green: 0.15, blue: 0.20))
                            .foregroundStyle(isSelected ? Color.white : Color(white: 0.78))
                            .clipShape(RoundedRectangle(cornerRadius: 9))
                            .overlay(
                                RoundedRectangle(cornerRadius: 9)
                                    .stroke(isSelected ? Color.white.opacity(0.45) : Color(white: 0.22), lineWidth: 1)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            Button {
                companion.selectPage(companion.apiPage + 1)
            } label: {
                Image(systemName: "chevron.right")
                    .font(.subheadline.bold())
                    .frame(width: 38, height: 36)
                    .background(Color(red: 0.13, green: 0.16, blue: 0.21))
                    .foregroundStyle(Color.white)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
            }
            .buttonStyle(.plain)

            // 編輯目前分頁名稱
            Button {
                activeInput = TactileInputRequest(
                    mode: .companionPageName,
                    initialValue: companion.pageDisplayName(companion.apiPage)
                ) { newName in
                    companion.setPageName(newName, for: companion.apiPage)
                }
            } label: {
                Image(systemName: "pencil")
                    .font(.caption.bold())
                    .frame(width: 34, height: 36)
                    .background(Color(red: 0.13, green: 0.16, blue: 0.21))
                    .foregroundStyle(Color.secondary)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
            }
            .buttonStyle(.plain)

            Spacer(minLength: 4)

            // Satellite / HTTP 分頁同步狀態指示
            if companion.isViewingSatelliteSyncedPage {
                Label(L10n.t("comp.satSynced", lang), systemImage: "bolt.horizontal.fill")
                    .font(.system(size: 11, weight: .bold))
                    .padding(.horizontal, 10)
                    .frame(height: 32)
                    .background(Color.cyan.opacity(0.18))
                    .foregroundStyle(Color.cyan)
                    .clipShape(Capsule())
            } else if companion.isSatelliteConnected {
                Button {
                    companion.useSatelliteSync = true
                    companion.apiPage = companion.satelliteSyncedPage
                } label: {
                    HStack(spacing: 5) {
                        Text(L10n.t("comp.httpDirect", lang))
                        Text("· \(L10n.t("comp.syncBackToSat", lang)) P\(companion.satelliteSyncedPage)")
                            .underline()
                    }
                    .font(.system(size: 11, weight: .bold))
                    .padding(.horizontal, 10)
                    .frame(height: 32)
                    .background(Color.orange.opacity(0.18))
                    .foregroundStyle(Color.orange)
                    .clipShape(Capsule())
                }
                .buttonStyle(.plain)
            } else {
                Text(L10n.t("comp.httpDirect", lang))
                    .font(.system(size: 11, weight: .bold))
                    .padding(.horizontal, 10)
                    .frame(height: 32)
                    .background(Color(white: 0.14))
                    .foregroundStyle(Color.secondary)
                    .clipShape(Capsule())
            }
        }
    }

    private var editModeBanner: some View {
        HStack(spacing: 10) {
            Image(systemName: companion.swapSource != nil ? "arrow.left.arrow.right.circle.fill" : "slider.horizontal.3")
                .foregroundStyle(companion.swapSource != nil ? Color.orange : Color.blue)
            Text(companion.swapSource != nil ? L10n.t("comp.swapHint", lang) : L10n.t("comp.editModeHint", lang))
                .font(.caption.bold())
                .foregroundStyle(Color.white)
            Spacer()
            if companion.swapSource != nil {
                Button(L10n.t("input.cancel", lang)) {
                    companion.swapSource = nil
                }
                .font(.caption.bold())
                .buttonStyle(.bordered)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background((companion.swapSource != nil ? Color.orange : Color.blue).opacity(0.16))
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke((companion.swapSource != nil ? Color.orange : Color.blue).opacity(0.45), lineWidth: 1)
        )
    }

    private var buttonGridMatrix: some View {
        let rows = companion.gridPreset.rows
        let cols = companion.gridPreset.columns

        return GeometryReader { geo in
            let spacing: CGFloat = 10
            let computedHeight = max(
                companion.gridPreset.keyHeight,
                (geo.size.height - spacing * CGFloat(max(0, rows - 1))) / CGFloat(max(1, rows))
            )
            let cappedHeight = min(160, computedHeight)

            VStack(spacing: spacing) {
                ForEach(0..<rows, id: \.self) { row in
                    HStack(spacing: spacing) {
                        ForEach(0..<cols, id: \.self) { col in
                            let coord = CompanionCoord(page: companion.apiPage, row: row, col: col)
                            let config = companion.buttonConfig(page: companion.apiPage, row: row, column: col)
                            let runtime = companion.runtimeState(row: row, column: col)
                            let bitmap = preferSatelliteBitmaps ? companion.decodedBitmap(row: row, column: col) : nil
                            let optimisticPressed = companion.activePressKeys.contains(coord.key)

                            CompanionTactileKeyView(
                                coord: coord,
                                config: config,
                                runtime: runtime,
                                bitmapImage: bitmap,
                                optimisticPressed: optimisticPressed,
                                isEditMode: companion.isEditMode,
                                isSwapSource: companion.swapSource == coord,
                                titleFontSize: companion.gridPreset.titleFontSize,
                                keyHeight: cappedHeight,
                                onTap: { companion.triggerTap(row: row, column: col) },
                                onDown: { companion.triggerDown(row: row, column: col) },
                                onUp: { companion.triggerUp(row: row, column: col) },
                                onRotate: { dir in companion.triggerRotate(row: row, column: col, direction: dir) },
                                onEditTap: { handleEditTap(coord: coord) },
                                onRequestEdit: { editingCoord = coord },
                                onRequestSwap: {
                                    companion.isEditMode = true
                                    companion.swapSource = coord
                                }
                            )
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
        }
    }

    private func handleEditTap(coord: CompanionCoord) {
        if let source = companion.swapSource {
            if source == coord {
                companion.swapSource = nil
            } else {
                companion.swapButtons(from: source, to: coord)
                companion.swapSource = nil
            }
        } else {
            editingCoord = coord
        }
    }

    // MARK: - 可收合右側變數與通訊日誌抽屜

    private var inspectorDrawer: some View {
        VStack(alignment: .leading, spacing: 12) {
            // 常用變數快捷卡片
            HStack {
                Text(L10n.t("comp.pinnedVars", lang))
                    .font(.subheadline.bold())
                Spacer()
                Button {
                    Task { await companion.refreshPinnedVariables() }
                } label: {
                    Label(L10n.t("comp.refreshVars", lang), systemImage: "arrow.clockwise")
                        .font(.caption)
                }
                .buttonStyle(.bordered)
            }

            ScrollView {
                VStack(spacing: 8) {
                    ForEach(companion.pinnedVariables) { item in
                        let currentVal = companion.variableValues[item.id] ?? "—"
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text(item.displayToken)
                                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                                    .foregroundStyle(Color(red: 0.60, green: 0.80, blue: 1.0))
                                Spacer()
                                Text(currentVal)
                                    .font(.system(size: 12, weight: .bold, design: .monospaced))
                                    .foregroundStyle(Color.white)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 2)
                                    .background(Color.white.opacity(0.10))
                                    .clipShape(Capsule())
                            }

                            if item.isCustom {
                                HStack(spacing: 6) {
                                    ForEach(item.quickPresets, id: \.self) { preset in
                                        Button(preset) {
                                            companion.setCustomVariable(name: item.name, value: preset)
                                        }
                                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 4)
                                        .background(currentVal == preset ? Color.green.opacity(0.75) : Color(white: 0.18))
                                        .foregroundStyle(Color.white)
                                        .clipShape(Capsule())
                                        .buttonStyle(.plain)
                                    }

                                    Spacer()

                                    Button {
                                        activeInput = TactileInputRequest(
                                            mode: .companionVarValue,
                                            initialValue: currentVal == "—" ? "" : currentVal
                                        ) { newVal in
                                            companion.setCustomVariable(name: item.name, value: newVal)
                                        }
                                    } label: {
                                        Image(systemName: "pencil")
                                            .font(.caption2.bold())
                                            .padding(6)
                                            .background(Color.blue.opacity(0.25))
                                            .foregroundStyle(Color.blue)
                                            .clipShape(Circle())
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                        .padding(10)
                        .background(Color(red: 0.12, green: 0.14, blue: 0.19))
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                    }
                }
            }
            .frame(maxHeight: 240)

            Divider()

            // 自訂變數手動讀寫
            VStack(alignment: .leading, spacing: 6) {
                Text(L10n.t("comp.customVarTitle", lang))
                    .font(.caption.bold())
                    .foregroundStyle(Color.secondary)

                HStack(spacing: 6) {
                    TactileValueField(placeholder: "cue", value: companion.customVarName) {
                        activeInput = TactileInputRequest(mode: .companionVarName, initialValue: companion.customVarName) { newName in
                            if !newName.isEmpty { companion.customVarName = newName }
                        }
                    }
                    TactileValueField(placeholder: "value", value: companion.customVarValue) {
                        activeInput = TactileInputRequest(mode: .companionVarValue, initialValue: companion.customVarValue) { newVal in
                            companion.customVarValue = newVal
                        }
                    }
                }

                HStack(spacing: 6) {
                    Button(L10n.t("comp.readVar", lang)) {
                        companion.getCustomVariable()
                    }
                    .buttonStyle(.bordered)
                    .frame(maxWidth: .infinity)

                    Button(L10n.t("comp.writeVar", lang)) {
                        companion.setCustomVariable()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.green)
                    .frame(maxWidth: .infinity)
                }

                HStack(spacing: 6) {
                    Button {
                        companion.rescanSurfaces()
                    } label: {
                        Label(L10n.t("comp.rescanUSB", lang), systemImage: "cable.connector")
                            .font(.caption)
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)

                    Button {
                        Task { await companion.checkConnection() }
                    } label: {
                        Label(L10n.t("comp.pingServer", lang), systemImage: "checkmark.shield")
                            .font(.caption)
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                }
            }

            Divider()

            // 雙協定通訊日誌
            HStack {
                Text(L10n.t("comp.apiLog", lang))
                    .font(.caption.bold())
                    .foregroundStyle(Color.secondary)
                Spacer()
                Button(L10n.t("sys.clear", lang)) {
                    companion.apiLogs.removeAll()
                }
                .font(.caption)
            }

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 5) {
                    ForEach(companion.apiLogs) { log in
                        VStack(alignment: .leading, spacing: 1) {
                            HStack(spacing: 5) {
                                Text(log.timestamp)
                                    .foregroundStyle(Color.secondary)
                                Text(log.channel)
                                    .bold()
                                    .foregroundStyle(logChannelColor(log))
                                Text(log.path)
                                    .foregroundStyle(Color.white)
                                    .lineLimit(1)
                            }
                            Text(log.result)
                                .foregroundStyle(Color.secondary)
                                .lineLimit(2)
                        }
                        .font(.system(size: 10.5, design: .monospaced))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(12)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Color(red: 0.08, green: 0.10, blue: 0.14))
        .overlay(
            Rectangle()
                .frame(width: 1)
                .foregroundColor(Color(white: 0.20)),
            alignment: .leading
        )
    }

    private func logChannelColor(_ log: CompanionAPILog) -> Color {
        if !log.isSuccess { return .orange }
        switch log.channel {
        case "SAT-TX": return .cyan
        case "SAT-RX": return .mint
        default: return .green
        }
    }

    // MARK: - 全螢幕模式右下角懸浮小按鈕（含瀏覽器開啟原版後台／Web Buttons）

    private var floatingCornerCapsule: some View {
        HStack(spacing: 6) {
            if let adminURL = companion.adminURL {
                Button {
                    openURL(adminURL)
                } label: {
                    Label(L10n.t("comp.openAdmin", lang), systemImage: "slider.horizontal.3")
                        .font(.system(size: 11, weight: .semibold))
                        .padding(.horizontal, 8)
                        .frame(height: 28)
                }
                .buttonStyle(.plain)
            }

            if let webButtonsURL = companion.webButtonsURL {
                Button {
                    openURL(webButtonsURL)
                } label: {
                    Label(L10n.t("comp.openWebButtons", lang), systemImage: "square.grid.2x2")
                        .font(.system(size: 11, weight: .semibold))
                        .padding(.horizontal, 8)
                        .frame(height: 28)
                }
                .buttonStyle(.plain)
            }

            Divider().frame(height: 16)

            Button {
                withAnimation(.easeInOut(duration: 0.2)) {
                    showConnectionBar = true
                }
            } label: {
                Image(systemName: "chevron.down.circle.fill")
                    .font(.subheadline)
                    .padding(.horizontal, 4)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(Color.black.opacity(0.76))
        .foregroundStyle(Color.white)
        .clipShape(Capsule())
        .overlay(
            Capsule().stroke(Color(white: 0.28), lineWidth: 1)
        )
    }
}

// MARK: - 實體感平板觸控按鍵

private struct CompanionTactileKeyView: View {
    let coord: CompanionCoord
    let config: CompanionButtonConfig
    let runtime: CompanionKeyRuntimeState?
    let bitmapImage: UIImage?
    let optimisticPressed: Bool
    let isEditMode: Bool
    let isSwapSource: Bool
    let titleFontSize: CGFloat
    let keyHeight: CGFloat

    let onTap: () -> Void
    let onDown: () -> Void
    let onUp: () -> Void
    let onRotate: (Int) -> Void
    let onEditTap: () -> Void
    let onRequestEdit: () -> Void
    let onRequestSwap: () -> Void

    @State private var isMomentaryTouching: Bool = false
    @State private var holdProgress: CGFloat = 0
    @State private var holdTask: Task<Void, Never>?

    private var isVisuallyPressed: Bool {
        optimisticPressed || isMomentaryTouching || (runtime?.pressed == true)
    }

    private var bgColor: Color {
        CompanionVisualCodec.color(
            from: config.bgHex ?? runtime?.colorHex,
            fallback: Color(red: 0.13, green: 0.16, blue: 0.22)
        )
    }

    private var fgColor: Color {
        CompanionVisualCodec.color(
            from: config.textHex ?? runtime?.textColorHex,
            fallback: .white
        )
    }

    private var displayTitle: String {
        if let custom = config.label?.trimmingCharacters(in: .whitespacesAndNewlines), !custom.isEmpty {
            return custom
        }
        if let rt = runtime?.text, !rt.isEmpty {
            return rt
        }
        return coord.key
    }

    private var shouldShowBitmapOnly: Bool {
        bitmapImage != nil && !config.hasCustomAppearance
    }

    var body: some View {
        Group {
            if isEditMode {
                Button {
                    triggerHaptic(.light)
                    onEditTap()
                } label: {
                    keycapVisual
                }
                .buttonStyle(.plain)
            } else {
                liveInteractiveView
            }
        }
    }

    @ViewBuilder
    private var liveInteractiveView: some View {
        switch config.triggerBehavior {
        case .tap:
            Button {
                triggerHaptic(.light)
                onTap()
            } label: {
                keycapVisual
            }
            .buttonStyle(.plain)
            .contextMenu {
                Button {
                    onRequestEdit()
                } label: {
                    Label("Configure Button", systemImage: "pencil")
                }
                Button {
                    onRequestSwap()
                } label: {
                    Label("Swap Position", systemImage: "arrow.left.arrow.right")
                }
            }

        case .momentary:
            keycapVisual
                .contentShape(RoundedRectangle(cornerRadius: 12))
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { _ in
                            guard !isMomentaryTouching else { return }
                            isMomentaryTouching = true
                            triggerHaptic(.medium)
                            onDown()
                        }
                        .onEnded { _ in
                            if isMomentaryTouching {
                                isMomentaryTouching = false
                                onUp()
                            }
                        }
                )

        case .safetyHold:
            keycapVisual
                .contentShape(RoundedRectangle(cornerRadius: 12))
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { _ in
                            guard holdTask == nil else { return }
                            startSafetyHold()
                        }
                        .onEnded { _ in
                            cancelSafetyHold()
                        }
                )

        case .rotary:
            ZStack {
                keycapVisual
                HStack(spacing: 0) {
                    Button {
                        triggerHaptic(.light)
                        onRotate(-1)
                    } label: {
                        HStack {
                            Image(systemName: "minus.circle.fill")
                                .font(.caption.bold())
                            Spacer()
                        }
                        .padding(.leading, 8)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    Button {
                        triggerHaptic(.light)
                        onRotate(1)
                    } label: {
                        HStack {
                            Spacer()
                            Image(systemName: "plus.circle.fill")
                                .font(.caption.bold())
                        }
                        .padding(.trailing, 8)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                .foregroundStyle(fgColor.opacity(0.85))
            }
            .frame(height: keyHeight)
        }
    }

    private var keycapVisual: some View {
        ZStack {
            if shouldShowBitmapOnly, let bitmapImage {
                Image(uiImage: bitmapImage)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fill)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .clipped()
            } else {
                bgColor
                VStack(spacing: 4) {
                    if let icon = config.iconName, !icon.isEmpty {
                        Image(systemName: icon)
                            .font(.system(size: titleFontSize + 2, weight: .semibold))
                    }
                    Text(displayTitle)
                        .font(.system(size: titleFontSize, weight: .bold))
                        .multilineTextAlignment(.center)
                        .lineLimit(3)
                        .minimumScaleFactor(0.7)
                    if let sub = config.subtitle, !sub.isEmpty {
                        Text(sub)
                            .font(.system(size: 10, weight: .medium, design: .monospaced))
                            .opacity(0.78)
                            .lineLimit(1)
                    }
                }
                .padding(.horizontal, 6)
                .foregroundStyle(fgColor)
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: keyHeight)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .overlay(alignment: .topLeading) {
            Text(coord.key)
                .font(.system(size: 9, weight: .semibold, design: .monospaced))
                .foregroundStyle(fgColor.opacity(0.65))
                .padding(6)
        }
        .overlay(alignment: .topTrailing) {
            if isEditMode {
                Image(systemName: isSwapSource ? "arrow.left.arrow.right.circle.fill" : "pencil.circle.fill")
                    .font(.caption)
                    .foregroundStyle(isSwapSource ? Color.orange : Color.white.opacity(0.9))
                    .padding(6)
            } else if !config.triggerBehavior.badgeText.isEmpty {
                Text(config.triggerBehavior.badgeText)
                    .font(.system(size: 8.5, weight: .heavy, design: .monospaced))
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(Color.black.opacity(0.45))
                    .foregroundStyle(Color.white.opacity(0.9))
                    .clipShape(Capsule())
                    .padding(5)
            }
        }
        .overlay(alignment: .bottom) {
            if holdProgress > 0 {
                GeometryReader { geo in
                    Rectangle()
                        .fill(Color.orange)
                        .frame(width: geo.size.width * holdProgress, height: 4)
                }
                .frame(height: 4)
                .clipShape(RoundedRectangle(cornerRadius: 2))
            }
        }
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(
                    borderColor,
                    style: isEditMode
                        ? StrokeStyle(lineWidth: isSwapSource ? 2.5 : 1.3, dash: isSwapSource ? [] : [5, 3])
                        : StrokeStyle(lineWidth: isVisuallyPressed ? 2.5 : 1.1)
                )
        )
        .scaleEffect(isVisuallyPressed ? 0.955 : 1.0)
        .shadow(color: isVisuallyPressed ? bgColor.opacity(0.65) : .clear, radius: 10)
        .animation(.easeOut(duration: 0.1), value: isVisuallyPressed)
    }

    private var borderColor: Color {
        if isSwapSource { return .orange }
        if isEditMode { return Color.blue.opacity(0.75) }
        if isVisuallyPressed { return Color.white.opacity(0.92) }
        return Color.white.opacity(0.18)
    }

    private func startSafetyHold() {
        holdProgress = 0
        withAnimation(.linear(duration: 0.35)) {
            holdProgress = 1.0
        }
        holdTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled else { return }
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            onTap()
            holdProgress = 0
            holdTask = nil
        }
    }

    private func cancelSafetyHold() {
        holdTask?.cancel()
        holdTask = nil
        withAnimation(.easeOut(duration: 0.12)) {
            holdProgress = 0
        }
    }

    private func triggerHaptic(_ style: UIImpactFeedbackGenerator.FeedbackStyle) {
        UIImpactFeedbackGenerator(style: style).impactOccurred()
    }
}

// MARK: - 獨立的 Companion 區域網路探索彈窗

struct CompanionDiscoverySheet: View {
    @Bindable var companion: CompanionStore
    @Environment(\.resolvedLanguage) private var lang
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 16) {
            HStack(spacing: 10) {
                Image(systemName: "dot.radiowaves.left.and.right")
                    .font(.title2)
                    .foregroundStyle(companion.scanner.isScanning ? Color.blue : Color.green)

                VStack(alignment: .leading, spacing: 2) {
                    Text(L10n.t("comp.discoveryTitle", lang))
                        .font(.title3.bold())
                        .foregroundStyle(Color.white)
                    if let myIP = companion.scanner.localIPAddress {
                        Text(L10n.localIPPort(myIP, companion.port, lang))
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundStyle(Color.secondary)
                    }
                }

                Spacer()

                Button(L10n.t("disc.close", lang)) {
                    companion.scanner.stopScan()
                    dismiss()
                }
                .buttonStyle(.bordered)
            }

            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    if companion.scanner.isScanning {
                        ProgressView()
                            .controlSize(.small)
                            .tint(.blue)
                        Text(L10n.t("disc.scanning", lang))
                            .font(.subheadline.bold())
                            .foregroundStyle(Color.white)
                    } else {
                        Image(systemName: companion.scanner.discovered.isEmpty ? "exclamationmark.circle" : "checkmark.circle.fill")
                            .foregroundStyle(companion.scanner.discovered.isEmpty ? Color.orange : Color.green)
                        Text(
                            companion.scanner.subnetPrefix.map {
                                L10n.scanStatusFinished(companion.scanner.discovered.count, $0, UInt16(companion.port), lang)
                            } ?? L10n.t("disc.ready", lang)
                        )
                        .font(.subheadline.bold())
                        .foregroundStyle(Color.white)
                    }

                    Spacer()

                    if companion.scanner.isScanning {
                        Text("\(companion.scanner.scannedCount) / \(companion.scanner.totalCount)")
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundStyle(Color.secondary)
                    }
                }

                if companion.scanner.isScanning {
                    ProgressView(
                        value: Double(companion.scanner.scannedCount),
                        total: Double(max(1, companion.scanner.totalCount))
                    )
                    .tint(.blue)
                }
            }
            .padding(14)
            .background(Color(red: 0.08, green: 0.10, blue: 0.14))
            .clipShape(RoundedRectangle(cornerRadius: 10))

            Group {
                if !companion.scanner.discovered.isEmpty {
                    ScrollView {
                        VStack(spacing: 10) {
                            ForEach(companion.scanner.discovered) { item in
                                Button {
                                    companion.scanner.stopScan()
                                    companion.connectTo(
                                        host: item.ip,
                                        port: Int(item.port),
                                        satellitePort: item.satellitePort.map(Int.init)
                                    )
                                    dismiss()
                                } label: {
                                    HStack(spacing: 12) {
                                        Image(systemName: item.verifiedCompanion ? "checkmark.seal.fill" : "globe")
                                            .font(.title2)
                                            .foregroundStyle(item.verifiedCompanion ? Color.green : Color.orange)

                                        VStack(alignment: .leading, spacing: 3) {
                                            HStack(spacing: 6) {
                                                Text(item.title)
                                                    .font(.headline)
                                                    .foregroundStyle(Color.white)
                                                if let ver = item.companionVersion {
                                                    Text("v\(ver)")
                                                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                                                        .padding(.horizontal, 6)
                                                        .padding(.vertical, 2)
                                                        .background(Color.blue.opacity(0.25))
                                                        .foregroundStyle(Color.blue)
                                                        .clipShape(Capsule())
                                                }
                                            }
                                            HStack(spacing: 8) {
                                                Text("HTTP \(item.ip):\(item.port)")
                                                if let satPort = item.satellitePort, item.satelliteAvailable {
                                                    Text("· SAT :\(satPort)")
                                                        .foregroundStyle(Color.cyan)
                                                }
                                            }
                                            .font(.system(size: 12, design: .monospaced))
                                            .foregroundStyle(Color.secondary)
                                        }

                                        Spacer()

                                        Text(L10n.t("disc.tapToConnect", lang))
                                            .font(.subheadline.bold())
                                            .padding(.horizontal, 12)
                                            .padding(.vertical, 6)
                                            .background(Color.blue.opacity(0.22))
                                            .foregroundStyle(Color.blue)
                                            .clipShape(Capsule())
                                    }
                                    .padding(14)
                                    .background(Color(red: 0.12, green: 0.15, blue: 0.20))
                                    .clipShape(RoundedRectangle(cornerRadius: 10))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 10)
                                            .stroke(item.verifiedCompanion ? Color.green.opacity(0.5) : Color(white: 0.25), lineWidth: 1.2)
                                    )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                } else if companion.scanner.isScanning {
                    VStack(spacing: 10) {
                        Spacer()
                        ProgressView().controlSize(.large).tint(.blue)
                        Text(L10n.t("comp.searchingDetail", lang))
                            .font(.subheadline)
                            .foregroundStyle(Color.secondary)
                            .multilineTextAlignment(.center)
                        Spacer()
                    }
                    .frame(maxWidth: .infinity)
                } else {
                    VStack(spacing: 10) {
                        Spacer()
                        Image(systemName: "wifi.exclamationmark")
                            .font(.system(size: 34))
                            .foregroundStyle(Color.orange)
                        Text(L10n.t("disc.notFound", lang))
                            .font(.headline)
                            .foregroundStyle(Color.white)
                        Text(L10n.t("comp.notFoundHint", lang))
                            .font(.caption)
                            .foregroundStyle(Color.secondary)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: 380)
                        Spacer()
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            .frame(maxHeight: .infinity)

            HStack(spacing: 12) {
                if companion.scanner.isScanning {
                    Button {
                        companion.scanner.stopScan()
                    } label: {
                        Label(L10n.t("disc.stopScan", lang), systemImage: "stop.fill")
                            .frame(maxWidth: .infinity)
                            .frame(height: 44)
                    }
                    .buttonStyle(.bordered)
                    .tint(.orange)
                } else {
                    Button {
                        companion.scanner.startScan(port: companion.port, satellitePort: companion.satellitePort)
                    } label: {
                        Label(L10n.t("disc.rescan", lang), systemImage: "arrow.clockwise")
                            .frame(maxWidth: .infinity)
                            .frame(height: 44)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.blue)
                }

                Button {
                    companion.scanner.stopScan()
                    dismiss()
                } label: {
                    Text(L10n.t("disc.manualIP", lang))
                        .frame(width: 130, height: 44)
                }
                .buttonStyle(.bordered)
            }
        }
        .padding(22)
        .background(Color(red: 0.09, green: 0.11, blue: 0.15))
        .preferredColorScheme(.dark)
    }
}
