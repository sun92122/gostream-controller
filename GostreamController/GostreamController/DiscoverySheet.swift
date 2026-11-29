import SwiftUI

/// 區域網路裝置探索彈窗：清楚呈現掃描進度，結束後列出所有可用導播機供一鍵連線
struct DiscoverySheetView: View {
    @Bindable var store: SwitcherStore
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 16) {
            // 標題列
            HStack(spacing: 10) {
                Image(systemName: "dot.radiowaves.left.and.right")
                    .font(.title2)
                    .foregroundStyle(store.scanner.isScanning ? Color.blue : Color.green)

                VStack(alignment: .leading, spacing: 2) {
                    Text("區域網路裝置探索")
                        .font(.title3.bold())
                        .foregroundStyle(Color.white)
                    if let myIP = store.scanner.localIPAddress {
                        Text("本機 IP：\(myIP) · 探索埠號：\(store.port)")
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundStyle(Color.secondary)
                    }
                }

                Spacer()

                Button("關閉") {
                    store.scanner.stopScan()
                    dismiss()
                }
                .buttonStyle(.bordered)
            }

            // 掃描進度區（進行中明顯呈現狀態與進度條）
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    if store.scanner.isScanning {
                        ProgressView()
                            .controlSize(.small)
                            .tint(.blue)
                        Text("正在掃描區域網路...")
                            .font(.subheadline.bold())
                            .foregroundStyle(Color.white)
                    } else {
                        Image(systemName: store.scanner.discovered.isEmpty ? "exclamationmark.circle" : "checkmark.circle.fill")
                            .foregroundStyle(store.scanner.discovered.isEmpty ? Color.orange : Color.green)
                        Text(store.scanner.statusMessage.isEmpty ? "探索已就緒" : store.scanner.statusMessage)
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

            // 探索結果裝置清單
            Group {
                if !store.scanner.discovered.isEmpty {
                    ScrollView {
                        VStack(spacing: 10) {
                            ForEach(store.scanner.discovered) { device in
                                let isCurrentConnected = (store.host == device.ip && store.connectionState.isConnected)
                                Button {
                                    store.scanner.stopScan()
                                    store.connectTo(host: device.ip, port: Int(device.port))
                                    dismiss()
                                } label: {
                                    HStack(spacing: 12) {
                                        Image(systemName: device.verifiedGSP ? "checkmark.seal.fill" : "server.rack")
                                            .font(.title2)
                                            .foregroundStyle(device.verifiedGSP ? Color.green : Color.orange)

                                        VStack(alignment: .leading, spacing: 3) {
                                            Text(device.name)
                                                .font(.headline)
                                                .foregroundStyle(Color.white)
                                            Text("\(device.ip):\(device.port)" + (device.version.map { " · v\($0)" } ?? ""))
                                                .font(.system(size: 12, design: .monospaced))
                                                .foregroundStyle(Color.secondary)
                                        }

                                        Spacer()

                                        Text(isCurrentConnected ? "已連線" : "點選連線")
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
                        Text("正在尋找區域網路上的 GoStream 導播機與虛擬導播機...")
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
                        Text("未發現可用裝置")
                            .font(.headline)
                            .foregroundStyle(Color.white)
                        Text("請確認導播機或 Mac 虛擬導播機與 iPad 位於同一區網，且連接埠 \(store.port) 未被防火牆阻擋。")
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

            // 底部操作列
            HStack(spacing: 12) {
                if store.scanner.isScanning {
                    Button {
                        store.scanner.stopScan()
                    } label: {
                        Label("停止掃描", systemImage: "stop.fill")
                            .frame(maxWidth: .infinity)
                            .frame(height: 44)
                    }
                    .buttonStyle(.bordered)
                    .tint(.orange)
                } else {
                    Button {
                        store.scanner.startScan(port: store.port)
                    } label: {
                        Label("重新掃描", systemImage: "arrow.clockwise")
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
                    Text("手動輸入 IP")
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
