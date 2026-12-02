import SwiftUI

/// 區域網路裝置探索彈窗（支援繁中／英文／日文即時切換）
struct DiscoverySheetView: View {
    @Bindable var store: SwitcherStore
    @Environment(\.resolvedLanguage) private var lang
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 16) {
            HStack(spacing: 10) {
                Image(systemName: "dot.radiowaves.left.and.right")
                    .font(.title2)
                    .foregroundStyle(store.scanner.isScanning ? Color.blue : Color.green)

                VStack(alignment: .leading, spacing: 2) {
                    Text(L10n.t("disc.title", lang))
                        .font(.title3.bold())
                        .foregroundStyle(Color.white)
                    if let myIP = store.scanner.localIPAddress {
                        Text(L10n.localIPPort(myIP, store.port, lang))
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundStyle(Color.secondary)
                    }
                }

                Spacer()

                Button(L10n.t("disc.close", lang)) {
                    store.scanner.stopScan()
                    dismiss()
                }
                .buttonStyle(.bordered)
            }

            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    if store.scanner.isScanning {
                        ProgressView()
                            .controlSize(.small)
                            .tint(.blue)
                        Text(L10n.t("disc.scanning", lang))
                            .font(.subheadline.bold())
                            .foregroundStyle(Color.white)
                    } else {
                        Image(systemName: store.scanner.discovered.isEmpty ? "exclamationmark.circle" : "checkmark.circle.fill")
                            .foregroundStyle(store.scanner.discovered.isEmpty ? Color.orange : Color.green)
                        Text(finishedStatusText)
                            .font(.subheadline.bold())
                            .foregroundStyle(Color.white)
                    }

                    Spacer()

                    if store.scanner.isScanning {
                        Text("\(store.scanner.scannedCount) / \(store.scanner.totalCount)")
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundStyle(Color.secondary)
                    }
                }

                if store.scanner.isScanning {
                    ProgressView(
                        value: Double(store.scanner.scannedCount),
                        total: Double(max(1, store.scanner.totalCount))
                    )
                    .tint(.blue)
                }
            }
            .padding(14)
            .background(Color(red: 0.08, green: 0.10, blue: 0.14))
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .stroke(store.scanner.isScanning ? Color.blue.opacity(0.55) : Color(white: 0.22), lineWidth: 1)
            )

            Group {
                if !store.scanner.discovered.isEmpty {
                    ScrollView {
                        VStack(spacing: 10) {
                            ForEach(store.scanner.discovered) { device in
                                let isCurrentConnected = (store.host == device.ip && store.connectionState.isConnected)
                                Button {
                                    store.scanner.stopScan()
                                    store.connectTo(host: device.ip, port: Int(device.port), hintModel: device.modelKind)
                                    dismiss()
                                } label: {
                                    HStack(spacing: 12) {
                                        Image(systemName: device.verifiedGSP ? "checkmark.seal.fill" : "server.rack")
                                            .font(.title2)
                                            .foregroundStyle(device.verifiedGSP ? Color.green : Color.orange)

                                        VStack(alignment: .leading, spacing: 3) {
                                            HStack(spacing: 6) {
                                                Text(device.name)
                                                    .font(.headline)
                                                    .foregroundStyle(Color.white)
                                                if let model = device.modelKind, model != .auto {
                                                    Text(model.shortBadge)
                                                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                                                        .padding(.horizontal, 6)
                                                        .padding(.vertical, 2)
                                                        .background(Color.cyan.opacity(0.20))
                                                        .foregroundStyle(Color.cyan)
                                                        .clipShape(Capsule())
                                                }
                                            }
                                            Text("\(device.ip):\(device.port)" + (device.version.map { " · v\($0)" } ?? ""))
                                                .font(.system(size: 12, design: .monospaced))
                                                .foregroundStyle(Color.secondary)
                                        }

                                        Spacer()

                                        Text(isCurrentConnected ? L10n.t("conn.connected", lang) : L10n.t("disc.tapToConnect", lang))
                                            .font(.subheadline.bold())
                                            .padding(.horizontal, 12)
                                            .padding(.vertical, 6)
                                            .background(isCurrentConnected ? Color.green.opacity(0.22) : Color.blue.opacity(0.22))
                                            .foregroundStyle(isCurrentConnected ? Color.green : Color.blue)
                                            .clipShape(Capsule())
                                    }
                                    .padding(14)
                                    .background(Color(red: 0.12, green: 0.15, blue: 0.20))
                                    .clipShape(RoundedRectangle(cornerRadius: 10))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 10)
                                            .stroke(device.verifiedGSP ? Color.green.opacity(0.5) : Color(white: 0.25), lineWidth: 1.2)
                                    )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                } else if store.scanner.isScanning {
                    VStack(spacing: 10) {
                        Spacer()
                        ProgressView()
                            .controlSize(.large)
                            .tint(.blue)
                        Text(L10n.t("disc.searchingDetail", lang))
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
                        Text(L10n.noDeviceHint(store.port, lang))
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
                if store.scanner.isScanning {
                    Button {
                        store.scanner.stopScan()
                    } label: {
                        Label(L10n.t("disc.stopScan", lang), systemImage: "stop.fill")
                            .frame(maxWidth: .infinity)
                            .frame(height: 44)
                    }
                    .buttonStyle(.bordered)
                    .tint(.orange)
                } else {
                    Button {
                        store.scanner.startScan(port: store.port)
                    } label: {
                        Label(L10n.t("disc.rescan", lang), systemImage: "arrow.clockwise")
                            .frame(maxWidth: .infinity)
                            .frame(height: 44)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.blue)
                }

                Button {
                    store.scanner.stopScan()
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

    private var finishedStatusText: String {
        if let prefix = store.scanner.subnetPrefix {
            return L10n.scanStatusFinished(store.scanner.discovered.count, prefix, UInt16(store.port), lang)
        }
        return L10n.t("disc.ready", lang)
    }
}
