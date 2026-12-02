import SwiftUI

enum AppWorkspace: String, CaseIterable, Identifiable {
    case switcher = "Switcher"
    case companion = "Companion"

    var id: String { rawValue }
}

struct ContentView: View {
    @Bindable var store: SwitcherStore
    @State private var companionStore = CompanionStore()
    @State private var activeWorkspace: AppWorkspace = .switcher
    @Environment(\.resolvedLanguage) private var lang
    @Environment(\.openURL) private var openURL
    @State private var selectedTab: SettingsTab = .system
    @State private var showTopPanel: Bool = true
    @State private var showCompanionToolbar: Bool = true
    @State private var showCompanionInspector: Bool = false
    @State private var didAutoProbeCompanion: Bool = false

    var body: some View {
        VStack(spacing: 0) {
            topStatusBar

            // 使用 ZStack 同時常駐兩個工作區，切換時互不中斷連線、不干擾運作
            ZStack {
                switcherWorkspace
                    .opacity(activeWorkspace == .switcher ? 1 : 0)
                    .allowsHitTesting(activeWorkspace == .switcher)

                CompanionConsoleView(
                    companion: companionStore,
                    showConnectionBar: $showCompanionToolbar,
                    showInspector: $showCompanionInspector
                )
                .opacity(activeWorkspace == .companion ? 1 : 0)
                .allowsHitTesting(activeWorkspace == .companion)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Color(red: 0.06, green: 0.07, blue: 0.09))
        .sheet(isPresented: $store.showDiscoverySheet) {
            DiscoverySheetView(store: store)
                .environment(\.resolvedLanguage, store.resolvedLanguage)
                .presentationDetents([.medium, .large])
        }
        .onAppear {
            // 啟動時不自動連線，改為彈出視窗進行區域網路探索
            if !store.scanner.isScanning && store.scanner.discovered.isEmpty {
                store.openDiscoveryAndScan()
            }
        }
        .onChange(of: activeWorkspace) { _, newWorkspace in
            if newWorkspace == .companion && !didAutoProbeCompanion {
                didAutoProbeCompanion = true
                if !companionStore.isConnected {
                    companionStore.reconnectAll()
                }
            }
        }
    }

    private var switcherWorkspace: some View {
        ZStack(alignment: .top) {
            VStack(spacing: 0) {
                if showTopPanel {
                    SettingsPanelsView(store: store, selectedTab: selectedTab)
                        .frame(maxHeight: .infinity)
                }

                ConsoleView(store: store)
            }

            if let notice = store.activeNotice {
                noticeBanner(notice)
                    .padding(.top, 10)
                    .padding(.horizontal, 16)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.easeInOut(duration: 0.2), value: store.activeNotice?.id)
    }

    private func noticeBanner(_ notice: SwitcherNotice) -> some View {
        let accent: Color = {
            switch notice.severity {
            case .error: return .red
            case .warning: return .orange
            case .info: return .blue
            }
        }()
        let icon: String = {
            switch notice.severity {
            case .error: return "xmark.octagon.fill"
            case .warning: return "exclamationmark.triangle.fill"
            case .info: return "info.circle.fill"
            }
        }()

        return HStack(spacing: 8) {
            Image(systemName: icon)
                .foregroundStyle(accent)
            Text(notice.message)
                .font(.caption.weight(.semibold))
                .foregroundStyle(Color.white)
                .lineLimit(2)
            Button {
                store.dismissNotice()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(Color.secondary)
                    .padding(4)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color(red: 0.12, green: 0.14, blue: 0.18).opacity(0.96))
        .clipShape(Capsule())
        .overlay(
            Capsule()
                .stroke(accent.opacity(0.7), lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.35), radius: 8, y: 3)
    }

    private var topStatusBar: some View {
        HStack(spacing: 12) {
            // 獨立工作區切換（OSEE GoStream 導播台 / Bitfocus Companion 後台）
            Picker("Workspace", selection: $activeWorkspace) {
                ForEach(AppWorkspace.allCases) { ws in
                    Text(ws == .switcher ? store.workspaceTitle : ws.rawValue).tag(ws)
                }
            }
            .pickerStyle(.segmented)
            .frame(width: 230)

            // 狀態指示（依當前工作區顯示對應連線狀態與角落快捷鈕）
            if activeWorkspace == .switcher {
                HStack(spacing: 8) {
                    Circle()
                        .fill(statusColor)
                        .frame(width: 10, height: 10)
                    VStack(alignment: .leading, spacing: 1) {
                        HStack(spacing: 5) {
                            Text(store.deviceName)
                                .font(.caption.bold())
                                .foregroundStyle(Color.white)
                            Text(store.effectiveModelKind.shortBadge)
                                .font(.system(size: 9, weight: .bold, design: .monospaced))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(
                                    (store.connectionState.isConnected ? Color.indigo : Color.white.opacity(0.14))
                                        .opacity(0.65)
                                )
                                .foregroundStyle(Color.white)
                                .clipShape(Capsule())
                        }
                        Text("\(store.host):\(store.port) · \(store.connectionState.localizedLabel(lang))")
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(Color.secondary)
                    }
                }

                if store.isRecording {
                    statusBadge(store.isISORecording ? "ISO" : "REC", color: .red)
                }
                if store.liveStatus == 1 {
                    statusBadge("LIVE", color: .red)
                } else if store.liveStatus == 2 {
                    statusBadge("LIVE!", color: .orange)
                }
                if store.pgmSafetyLock {
                    statusBadge("LOCK", color: .orange)
                }

                Spacer()

                HStack(spacing: 6) {
                    ForEach(SettingsTab.allCases) { tab in
                        Button {
                            selectedTab = tab
                            showTopPanel = true
                        } label: {
                            Text(tab.rawValue)
                                .font(.caption.monospaced().bold())
                                .padding(.horizontal, 12)
                                .frame(height: 30)
                                .background(
                                    (showTopPanel && selectedTab == tab)
                                        ? Color.white.opacity(0.16)
                                        : Color.clear
                                )
                                .foregroundStyle(
                                    (showTopPanel && selectedTab == tab) ? Color.white : Color.secondary
                                )
                                .clipShape(RoundedRectangle(cornerRadius: 6))
                        }
                        .buttonStyle(.plain)
                    }
                }

                Button {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        showTopPanel.toggle()
                    }
                } label: {
                    Image(systemName: showTopPanel ? "chevron.up.circle" : "chevron.down.circle")
                        .font(.title3)
                        .foregroundStyle(Color.secondary)
                }
                .buttonStyle(.plain)
            } else {
                companionTopBarContent
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(Color(red: 0.08, green: 0.10, blue: 0.13))
        .overlay(
            Rectangle()
                .frame(height: 1)
                .foregroundColor(Color(white: 0.20)),
            alignment: .bottom
        )
    }

    // MARK: - Companion 頂部狀態與角落瀏覽器快捷鈕

    @ViewBuilder
    private var companionTopBarContent: some View {
        Button {
            companionStore.openDiscoveryAndScan()
        } label: {
            HStack(spacing: 8) {
                Circle()
                    .fill(companionOverallColor)
                    .frame(width: 10, height: 10)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 5) {
                        Text("Bitfocus Companion")
                            .font(.caption.bold())
                            .foregroundStyle(Color.white)
                        if let ver = companionStore.companionVersion, !ver.isEmpty {
                            Text("v\(ver)")
                                .font(.system(size: 9, weight: .bold, design: .monospaced))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(Color.blue.opacity(0.28))
                                .foregroundStyle(Color(red: 0.60, green: 0.80, blue: 1.0))
                                .clipShape(Capsule())
                        }
                    }
                    Text("\(companionStore.host):\(companionStore.port)")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(Color.secondary)
                }
            }
        }
        .buttonStyle(.plain)

        HStack(spacing: 6) {
            protocolPill(
                label: "HTTP",
                active: companionStore.isHTTPConnected,
                activeColor: .green
            )
            if companionStore.satelliteEnabled {
                protocolPill(
                    label: "SAT",
                    active: companionStore.isSatelliteConnected,
                    activeColor: .cyan
                )
            }
        }

        Spacer()

        // 角落小按鈕：於系統瀏覽器 (Safari) 開啟 Companion 原先後台 / 原先 Web Buttons
        HStack(spacing: 6) {
            if let adminURL = companionStore.adminURL {
                cornerBrowserButton(
                    title: L10n.t("comp.openAdmin", lang),
                    systemImage: "slider.horizontal.3",
                    url: adminURL
                )
            }

            if let webButtonsURL = companionStore.webButtonsURL {
                cornerBrowserButton(
                    title: L10n.t("comp.openWebButtons", lang),
                    systemImage: "square.grid.2x2",
                    url: webButtonsURL
                )
            }

            Button {
                withAnimation(.easeInOut(duration: 0.2)) {
                    showCompanionInspector.toggle()
                }
            } label: {
                Image(systemName: showCompanionInspector ? "sidebar.right" : "sidebar.trailing")
                    .font(.system(size: 14, weight: .semibold))
                    .frame(width: 30, height: 30)
                    .background(showCompanionInspector ? Color.blue.opacity(0.25) : Color.white.opacity(0.08))
                    .foregroundStyle(showCompanionInspector ? Color(red: 0.55, green: 0.78, blue: 1.0) : Color.secondary)
                    .clipShape(RoundedRectangle(cornerRadius: 7))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L10n.t("comp.toggleInspector", lang))

            Button {
                withAnimation(.easeInOut(duration: 0.2)) {
                    showCompanionToolbar.toggle()
                }
            } label: {
                Image(systemName: showCompanionToolbar ? "chevron.up.circle" : "chevron.down.circle")
                    .font(.title3)
                    .foregroundStyle(Color.secondary)
            }
            .buttonStyle(.plain)
        }
    }

    private var companionOverallColor: Color {
        if companionStore.isSatelliteConnected { return .green }
        if companionStore.isHTTPConnected { return .mint }
        if case .connecting = companionStore.satelliteState { return .orange }
        return .gray
    }

    private func protocolPill(label: String, active: Bool, activeColor: Color) -> some View {
        HStack(spacing: 4) {
            Circle()
                .fill(active ? activeColor : Color.gray.opacity(0.55))
                .frame(width: 6, height: 6)
            Text(label)
                .font(.system(size: 10, weight: .bold, design: .monospaced))
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background(active ? activeColor.opacity(0.16) : Color.white.opacity(0.06))
        .foregroundStyle(active ? Color.white : Color.secondary)
        .clipShape(Capsule())
    }

    private func cornerBrowserButton(title: String, systemImage: String, url: URL) -> some View {
        Button {
            openURL(url)
        } label: {
            HStack(spacing: 5) {
                Image(systemName: systemImage)
                    .font(.system(size: 11, weight: .semibold))
                Text(title)
                    .font(.system(size: 11, weight: .semibold))
                Image(systemName: "arrow.up.forward")
                    .font(.system(size: 9, weight: .bold))
                    .opacity(0.75)
            }
            .padding(.horizontal, 9)
            .frame(height: 28)
            .background(Color(red: 0.14, green: 0.17, blue: 0.23))
            .foregroundStyle(Color(white: 0.90))
            .clipShape(RoundedRectangle(cornerRadius: 7))
            .overlay(
                RoundedRectangle(cornerRadius: 7)
                    .stroke(Color(white: 0.28), lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
    }

    private var statusColor: Color {
        switch store.connectionState {
        case .connected: return .green
        case .connecting: return .orange
        case .failed: return .red
        case .disconnected: return .gray
        }
    }

    private func statusBadge(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.system(size: 10, weight: .bold, design: .monospaced))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(color.opacity(0.85))
            .foregroundStyle(Color.white)
            .clipShape(Capsule())
    }
}
