import Darwin
import Foundation
import Network
import Observation

nonisolated struct DiscoveredCompanion: Identifiable, Equatable, Sendable {
    var id: String { "\(ip):\(port)" }
    let ip: String
    let port: UInt16
    let satellitePort: UInt16?
    let title: String
    let companionVersion: String?
    let verifiedCompanion: Bool
    let satelliteAvailable: Bool
}

/// 獨立的 Bitfocus Companion 區域網路探索器
/// 結合 Bonjour mDNS (_comp-sat-tcp._tcp) 與 /24 網段 HTTP + Satellite TCP 雙埠探測
@MainActor
@Observable
final class CompanionDiscoveryScanner {
    var isScanning: Bool = false
    var scannedCount: Int = 0
    var totalCount: Int = 254
    var localIPAddress: String?
    var subnetPrefix: String?
    var discovered: [DiscoveredCompanion] = []

    private var scanTask: Task<Void, Never>?
    private var bonjourBrowser: NWBrowser?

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

    func startScan(port: Int, satellitePort: Int = 16622) {
        stopScan()
        refreshLocalNetworkInfo()

        guard port > 0, port <= 65535 else { return }
        let targetHTTPPort = UInt16(port)
        let targetSatPort: UInt16? = (satellitePort > 0 && satellitePort <= 65535) ? UInt16(satellitePort) : nil

        discovered = []
        startBonjourBrowse(httpPort: targetHTTPPort, defaultSatPort: targetSatPort)

        guard let prefix = subnetPrefix else { return }

        let myIP = localIPAddress
        let candidates: [String] = (1...254)
            .map { "\(prefix)\($0)" }
            .filter { $0 != myIP }

        isScanning = true
        scannedCount = 0
        totalCount = candidates.count

        scanTask = Task { [weak self] in
            let maxConcurrency = 36
            await withTaskGroup(of: DiscoveredCompanion?.self) { group in
                var nextIndex = 0

                func enqueueNext() {
                    guard nextIndex < candidates.count else { return }
                    let ip = candidates[nextIndex]
                    nextIndex += 1
                    group.addTask {
                        await Self.probeCompanionHost(ip: ip, httpPort: targetHTTPPort, satellitePort: targetSatPort)
                    }
                }

                for _ in 0..<min(maxConcurrency, candidates.count) {
                    enqueueNext()
                }

                for await result in group {
                    guard let self, !Task.isCancelled else { break }
                    self.scannedCount += 1
                    if let host = result {
                        self.mergeDiscovered(host)
                    }
                    enqueueNext()
                }
            }

            guard let self else { return }
            self.isScanning = false
        }
    }

    func stopScan() {
        scanTask?.cancel()
        scanTask = nil
        bonjourBrowser?.cancel()
        bonjourBrowser = nil
        isScanning = false
    }

    private func mergeDiscovered(_ host: DiscoveredCompanion) {
        if let idx = discovered.firstIndex(where: { $0.ip == host.ip }) {
            let existing = discovered[idx]
            discovered[idx] = DiscoveredCompanion(
                ip: host.ip,
                port: host.port,
                satellitePort: host.satellitePort ?? existing.satellitePort,
                title: host.verifiedCompanion ? host.title : existing.title,
                companionVersion: host.companionVersion ?? existing.companionVersion,
                verifiedCompanion: host.verifiedCompanion || existing.verifiedCompanion,
                satelliteAvailable: host.satelliteAvailable || existing.satelliteAvailable
            )
        } else {
            discovered.append(host)
        }
        discovered.sort { lhs, rhs in
            if lhs.verifiedCompanion != rhs.verifiedCompanion {
                return lhs.verifiedCompanion
            }
            if lhs.satelliteAvailable != rhs.satelliteAvailable {
                return lhs.satelliteAvailable
            }
            return lhs.ip.localizedStandardCompare(rhs.ip) == .orderedAscending
        }
    }

    // MARK: - Bonjour (_comp-sat-tcp._tcp) 廣播探索

    private func startBonjourBrowse(httpPort: UInt16, defaultSatPort: UInt16?) {
        let params = NWParameters()
        params.includePeerToPeer = true
        let browser = NWBrowser(for: .bonjour(type: "_comp-sat-tcp._tcp", domain: nil), using: params)
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            for result in results {
                Self.resolveBonjourEndpoint(result.endpoint) { [weak self] ip, port in
                    guard let ip else { return }
                    Task { @MainActor [weak self] in
                        let satPort = port > 0 ? port : (defaultSatPort ?? 16622)
                        let probed = await Self.probeCompanionHost(ip: ip, httpPort: httpPort, satellitePort: satPort)
                        guard let self else { return }
                        if let probed {
                            self.mergeDiscovered(probed)
                        } else {
                            self.mergeDiscovered(
                                DiscoveredCompanion(
                                    ip: ip,
                                    port: httpPort,
                                    satellitePort: satPort,
                                    title: "Bitfocus Companion (Bonjour)",
                                    companionVersion: nil,
                                    verifiedCompanion: true,
                                    satelliteAvailable: true
                                )
                            )
                        }
                    }
                }
            }
        }
        browser.start(queue: .main)
        bonjourBrowser = browser
    }

    nonisolated private static func resolveBonjourEndpoint(
        _ endpoint: NWEndpoint,
        completion: @escaping @Sendable (String?, UInt16) -> Void
    ) {
        let queue = DispatchQueue(label: "com.duetpad.companion.bonjour.resolve")
        let conn = NWConnection(to: endpoint, using: .tcp)
        nonisolated final class Flag: @unchecked Sendable {
            var done = false
        }
        let flag = Flag()

        @Sendable func finish(_ ip: String?, _ port: UInt16) {
            guard !flag.done else { return }
            flag.done = true
            conn.stateUpdateHandler = nil
            conn.cancel()
            completion(ip, port)
        }

        queue.asyncAfter(deadline: .now() + 1.2) {
            finish(nil, 0)
        }

        conn.stateUpdateHandler = { state in
            if case .ready = state,
               let remote = conn.currentPath?.remoteEndpoint,
               case let .hostPort(host, port) = remote {
                let rawHost = "\(host)".split(separator: "%").first.map(String.init) ?? "\(host)"
                finish(rawHost, port.rawValue)
            } else if case .failed = state {
                finish(nil, 0)
            }
        }
        conn.start(queue: queue)
    }

    // MARK: - 取得 iPad 本機 IPv4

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
                    if name == "en0" { return address }
                    if name.hasPrefix("en") && fallbackIP == nil {
                        fallbackIP = address
                    }
                }
            }
            ptr = interface.ifa_next
        }
        return fallbackIP
    }

    // MARK: - TCP 雙埠探測 + HTTP & Satellite BEGIN 驗證

    nonisolated private static func probeCompanionHost(
        ip: String,
        httpPort: UInt16,
        satellitePort: UInt16?
    ) async -> DiscoveredCompanion? {
        async let httpOpenCheck = checkTCPOpen(ip: ip, port: httpPort)
        async let satBannerCheck: String? = {
            guard let satPort = satellitePort else { return nil }
            return await probeSatelliteBegin(ip: ip, port: satPort)
        }()

        let httpOpen = await httpOpenCheck
        let satVersion = await satBannerCheck
        let satAvailable = satVersion != nil

        guard httpOpen || satAvailable else { return nil }

        var verifiedCompanion = satAvailable
        var title = satAvailable ? "Bitfocus Companion" : "HTTP Host (:\(httpPort))"

        if httpOpen, let url = URL(string: "http://\(ip):\(httpPort)/") {
            var req = URLRequest(url: url)
            req.timeoutInterval = 1.1
            if let (data, response) = try? await URLSession.shared.data(for: req) {
                let body = String(data: data.prefix(4096), encoding: .utf8) ?? ""
                let lower = body.lowercased()
                let statusOK = (response as? HTTPURLResponse)?.statusCode ?? 0
                if lower.contains("companion") || lower.contains("bitfocus") {
                    verifiedCompanion = true
                    title = "Bitfocus Companion"
                } else if !satAvailable && statusOK >= 200 && statusOK < 500 {
                    title = "HTTP Service (:\(httpPort))"
                }
            }
        }

        let cleanVersion = (satVersion?.isEmpty == false) ? satVersion : nil
        return DiscoveredCompanion(
            ip: ip,
            port: httpPort,
            satellitePort: satAvailable ? satellitePort : nil,
            title: title,
            companionVersion: cleanVersion,
            verifiedCompanion: verifiedCompanion,
            satelliteAvailable: satAvailable
        )
    }

    nonisolated private static func checkTCPOpen(ip: String, port: UInt16) async -> Bool {
        guard let nwPort = NWEndpoint.Port(rawValue: port) else { return false }
        return await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            let queue = DispatchQueue(label: "com.duetpad.companion.probe.\(ip).\(port)")
            let tcpOptions = NWProtocolTCP.Options()
            tcpOptions.connectionTimeout = 1
            let conn = NWConnection(host: NWEndpoint.Host(ip), port: nwPort, using: NWParameters(tls: nil, tcp: tcpOptions))

            nonisolated final class Flag: @unchecked Sendable {
                var done = false
            }
            let flag = Flag()

            @Sendable func finish(_ ok: Bool) {
                guard !flag.done else { return }
                flag.done = true
                conn.stateUpdateHandler = nil
                conn.cancel()
                continuation.resume(returning: ok)
            }

            queue.asyncAfter(deadline: .now() + 0.45) {
                finish(false)
            }

            conn.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    finish(true)
                case .failed, .cancelled:
                    finish(false)
                default:
                    break
                }
            }
            conn.start(queue: queue)
        }
    }

    nonisolated private static func probeSatelliteBegin(ip: String, port: UInt16) async -> String? {
        guard let nwPort = NWEndpoint.Port(rawValue: port) else { return nil }
        return await withCheckedContinuation { (continuation: CheckedContinuation<String?, Never>) in
            let queue = DispatchQueue(label: "com.duetpad.companion.satprobe.\(ip).\(port)")
            let tcpOptions = NWProtocolTCP.Options()
            tcpOptions.connectionTimeout = 1
            let conn = NWConnection(host: NWEndpoint.Host(ip), port: nwPort, using: NWParameters(tls: nil, tcp: tcpOptions))

            nonisolated final class Flag: @unchecked Sendable {
                var done = false
            }
            let flag = Flag()

            @Sendable func finish(_ version: String?) {
                guard !flag.done else { return }
                flag.done = true
                conn.stateUpdateHandler = nil
                conn.cancel()
                continuation.resume(returning: version)
            }

            queue.asyncAfter(deadline: .now() + 0.55) {
                finish(nil)
            }

            conn.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    conn.receive(minimumIncompleteLength: 1, maximumLength: 512) { data, _, _, _ in
                        guard let data, let text = String(data: data, encoding: .utf8) else {
                            finish("")
                            return
                        }
                        if text.uppercased().contains("BEGIN") {
                            var ver = ""
                            for part in text.split(whereSeparator: \.isWhitespace) {
                                let s = String(part)
                                if s.uppercased().hasPrefix("COMPANIONVERSION=") {
                                    ver = String(s.dropFirst("COMPANIONVERSION=".count))
                                }
                            }
                            finish(ver)
                        } else {
                            finish(nil)
                        }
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
