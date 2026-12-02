import Foundation
import Network
import Observation
import Darwin

nonisolated struct DiscoveredDevice: Identifiable, Equatable, Sendable {
    var id: String { "\(ip):\(port)" }
    let ip: String
    let port: UInt16
    let name: String
    let version: String?
    let modelKind: OseeModelKind?
    let verifiedGSP: Bool
}

/// 透過 iPad 當前 Wi-Fi/乙太網段並行探測 TCP 19010，並發送 GSP get deviceName 驗證真實導播機或虛擬導播機
@MainActor
@Observable
final class GSPDiscoveryScanner {
    var isScanning: Bool = false
    var scannedCount: Int = 0
    var totalCount: Int = 254
    var localIPAddress: String?
    var subnetPrefix: String?
    var discovered: [DiscoveredDevice] = []
    var statusMessage: String = ""

    private var scanTask: Task<Void, Never>?

    init() {
        refreshLocalNetworkInfo()
    }

    func refreshLocalNetworkInfo() {
        let ip = Self.detectLocalIPv4()
        localIPAddress = ip
        if let ip {
            let parts = ip.split(separator: ".")
            if parts.count == 4 {
                subnetPrefix = "\(parts[0]).\(parts[1]).\(parts[2])."
            }
        } else {
            subnetPrefix = nil
        }
    }

    func startScan(port: Int) {
        stopScan()
        refreshLocalNetworkInfo()

        guard port > 0, port <= 65535 else {
            statusMessage = "連接埠無效"
            return
        }
        guard let prefix = subnetPrefix else {
            statusMessage = "無法偵測 iPad 區域網路 IP，請確認已連上 Wi-Fi"
            return
        }

        let targetPort = UInt16(port)
        let myIP = localIPAddress
        let candidates: [String] = (1...254)
            .map { "\(prefix)\($0)" }
            .filter { $0 != myIP }

        isScanning = true
        scannedCount = 0
        totalCount = candidates.count
        discovered = []
        statusMessage = "正在掃描 \(prefix)1–254 (Port \(targetPort))..."

        scanTask = Task { [weak self] in
            let maxConcurrency = 40
            await withTaskGroup(of: DiscoveredDevice?.self) { group in
                var nextIndex = 0

                func enqueueNext() {
                    guard nextIndex < candidates.count else { return }
                    let ip = candidates[nextIndex]
                    nextIndex += 1
                    group.addTask {
                        await Self.probeHost(ip: ip, port: targetPort)
                    }
                }

                for _ in 0..<min(maxConcurrency, candidates.count) {
                    enqueueNext()
                }

                for await result in group {
                    guard let self, !Task.isCancelled else { break }
                    self.scannedCount += 1
                    if let device = result, !self.discovered.contains(where: { $0.ip == device.ip }) {
                        self.discovered.append(device)
                        self.discovered.sort { lhs, rhs in
                            if lhs.verifiedGSP != rhs.verifiedGSP { return lhs.verifiedGSP }
                            return lhs.ip.localizedStandardCompare(rhs.ip) == .orderedAscending
                        }
                    }
                    enqueueNext()
                }
            }

            guard let self else { return }
            self.isScanning = false
            if Task.isCancelled {
                self.statusMessage = "已停止掃描"
            } else if self.discovered.isEmpty {
                self.statusMessage = "在 \(prefix)0/24 未找到開放 Port \(targetPort) 的裝置"
            } else {
                self.statusMessage = "掃描完成，找到 \(self.discovered.count) 台可用裝置"
            }
        }
    }

    func stopScan() {
        scanTask?.cancel()
        scanTask = nil
        isScanning = false
    }

    // MARK: - 取得 iPad 本機 IPv4 位址

    nonisolated private static func detectLocalIPv4() -> String? {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let firstAddr = ifaddr else { return nil }
        defer { freeifaddrs(ifaddr) }

        var fallbackIP: String?
        var ptr: UnsafeMutablePointer<ifaddrs>? = firstAddr

        while let current = ptr {
            let interface = current.pointee
            let addrFamily = interface.ifa_addr.pointee.sa_family
            let flags = Int32(interface.ifa_flags)
            let isUp = (flags & IFF_UP) != 0
            let isLoopback = (flags & IFF_LOOPBACK) != 0

            if addrFamily == UInt8(AF_INET), isUp, !isLoopback {
                let name = String(cString: interface.ifa_name)
                var hostname = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                let res = getnameinfo(
                    interface.ifa_addr,
                    socklen_t(interface.ifa_addr.pointee.sa_len),
                    &hostname,
                    socklen_t(hostname.count),
                    nil,
                    0,
                    NI_NUMERICHOST
                )
                if res == 0 {
                    let address = String(cString: hostname)
                    if name == "en0" {
                        return address // iPad Wi-Fi 首選介面
                    }
                    if name.hasPrefix("en") && fallbackIP == nil {
                        fallbackIP = address // USB-C 有線網卡 (en1/en2...)
                    }
                }
            }
            ptr = interface.ifa_next
        }
        return fallbackIP
    }

    // MARK: - 單一主機 TCP + GSP 協定探測

    nonisolated static func probeHost(ip: String, port: UInt16) async -> DiscoveredDevice? {
        guard let nwPort = NWEndpoint.Port(rawValue: port) else { return nil }

        return await withCheckedContinuation { continuation in
            let queue = DispatchQueue(label: "com.gostream.probe.\(ip)")
            let tcpOptions = NWProtocolTCP.Options()
            tcpOptions.connectionTimeout = 1
            tcpOptions.noDelay = true
            let params = NWParameters(tls: nil, tcp: tcpOptions)
            let conn = NWConnection(host: NWEndpoint.Host(ip), port: nwPort, using: params)

            nonisolated final class ProbeState: @unchecked Sendable {
                var finished = false
                var foundName: String?
                var foundVersion: String?
                var foundModel: OseeModelKind?
                var verified = false
                let buffer = GSPPacketBuffer()

                var resolvedModel: OseeModelKind? {
                    foundModel ?? foundName.flatMap { OseeModelKind.infer(fromDeviceName: $0) }
                }
            }

            let state = ProbeState()

            @Sendable func finish(_ device: DiscoveredDevice?) {
                guard !state.finished else { return }
                state.finished = true
                conn.stateUpdateHandler = nil
                conn.cancel()
                continuation.resume(returning: device)
            }

            // 總探測逾時（TCP 連線 + GSP 驗證）
            queue.asyncAfter(deadline: .now() + 0.65) {
                if state.verified {
                    finish(DiscoveredDevice(
                        ip: ip,
                        port: port,
                        name: state.foundName ?? "OSEE GoStream",
                        version: state.foundVersion,
                        modelKind: state.resolvedModel,
                        verifiedGSP: true
                    ))
                } else {
                    finish(nil)
                }
            }

            @Sendable func readReply() {
                conn.receive(minimumIncompleteLength: 1, maximumLength: 2048) { data, _, isComplete, error in
                    guard !state.finished else { return }
                    if let data, !data.isEmpty {
                        let parsed = state.buffer.feed(data)
                        for cmd in parsed.commands {
                            state.verified = true
                            if cmd.id == "deviceName", let n = cmd.value?.first?.stringValue {
                                state.foundName = n
                            } else if cmd.id == "version", let v = cmd.value?.first?.stringValue {
                                state.foundVersion = v
                            } else if cmd.id == "deviceType", let code = cmd.value?.first?.intValue {
                                state.foundModel = OseeModelKind(deviceTypeCode: code)
                            }
                        }
                        if state.foundName != nil && state.foundVersion != nil && state.foundModel != nil {
                            finish(DiscoveredDevice(
                                ip: ip,
                                port: port,
                                name: state.foundName ?? "OSEE GoStream",
                                version: state.foundVersion,
                                modelKind: state.resolvedModel,
                                verifiedGSP: true
                            ))
                            return
                        }
                    }
                    if isComplete || error != nil {
                        if state.verified {
                            finish(DiscoveredDevice(
                                ip: ip,
                                port: port,
                                name: state.foundName ?? "OSEE GoStream",
                                version: state.foundVersion,
                                modelKind: state.resolvedModel,
                                verifiedGSP: true
                            ))
                        } else {
                            finish(nil)
                        }
                        return
                    }
                    readReply()
                }
            }

            conn.stateUpdateHandler = { connState in
                guard !state.finished else { return }
                switch connState {
                case .ready:
                    // TCP 通了，立刻送出 GSP 查詢驗證是否為 GoStream 裝置與型號
                    let pkt1 = try? GSPCodec.encode(GSPCommand(id: "deviceName", type: "get"))
                    let pkt2 = try? GSPCodec.encode(GSPCommand(id: "version", type: "get"))
                    let pkt3 = try? GSPCodec.encode(GSPCommand(id: "deviceType", type: "get"))
                    var combined = Data()
                    if let pkt1 { combined.append(pkt1) }
                    if let pkt2 { combined.append(pkt2) }
                    if let pkt3 { combined.append(pkt3) }

                    if !combined.isEmpty {
                        conn.send(content: combined, completion: .contentProcessed { _ in })
                    }
                    readReply()

                    // 若對方開放 19010 但未回覆名稱，仍於 0.35s 後回報為可用裝置
                    queue.asyncAfter(deadline: .now() + 0.35) {
                        guard !state.finished else { return }
                        finish(DiscoveredDevice(
                            ip: ip,
                            port: port,
                            name: state.foundName ?? "GoStream 裝置 (Port \(port))",
                            version: state.foundVersion,
                            modelKind: state.resolvedModel,
                            verifiedGSP: state.verified
                        ))
                    }
                case .failed, .cancelled:
                    finish(nil)
                default:
                    break
                }
            }

            conn.start(queue: queue)
        }
    }
}
