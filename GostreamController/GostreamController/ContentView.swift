import SwiftUI

struct ContentView: View {
    @Bindable var store: SwitcherStore
    @Environment(\.resolvedLanguage) private var lang
    @State private var selectedTab: SettingsTab = .system
    @State private var showTopPanel: Bool = true

    var body: some View {
        VStack(spacing: 0) {
            topStatusBar

            if showTopPanel {
                SettingsPanelsView(store: store, selectedTab: selectedTab)
                    .frame(maxHeight: .infinity)
            }

            ConsoleView(store: store)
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
    }

    private var topStatusBar: some View {
        HStack(spacing: 12) {
            HStack(spacing: 8) {
                Circle()
                    .fill(statusColor)
                    .frame(width: 10, height: 10)
                VStack(alignment: .leading, spacing: 1) {
                    Text(store.deviceName)
                        .font(.caption.bold())
                        .foregroundStyle(Color.white)
                    Text("\(store.host):\(store.port) · \(store.connectionState.localizedLabel(lang))")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(Color.secondary)
                }
            }

            if store.isRecording {
                statusBadge("REC", color: .red)
            }
            if store.isLive {
                statusBadge("LIVE", color: .red)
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
