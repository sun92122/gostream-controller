import Foundation
import Observation
import UIKit

struct CompanionAPILog: Identifiable {
    let id = UUID()
    let timestamp: String
    let channel: String // "HTTP" | "SAT-TX" | "SAT-RX" | "SYS"
    let path: String
    let result: String
    let isSuccess: Bool
}

/// 獨立於導播台 (SwitcherStore) 運作的 Bitfocus Companion 雙協定狀態中心
/// 支援 Satellite TCP (:16622) 即時表面同步 + HTTP Remote Control API (:8000) 觸發、樣式回寫與變數讀寫
@MainActor
@Observable
final class CompanionStore {
    // MARK: - 連線設定

    var host: String {
        didSet { UserDefaults.standard.set(host, forKey: "companion_host") }
    }
    var port: Int {
        didSet { UserDefaults.standard.set(port, forKey: "companion_port") }
    }
    var satellitePort: Int {
        didSet { UserDefaults.standard.set(satellitePort, forKey: "companion_sat_port") }
    }
    var satelliteEnabled: Bool {
        didSet {
            UserDefaults.standard.set(satelliteEnabled, forKey: "companion_sat_enabled")
            if satelliteEnabled {
                connectSatellite()
            } else {
                disconnectSatellite()
            }
        }
    }
    var useSatelliteSync: Bool {
        didSet { UserDefaults.standard.set(useSatelliteSync, forKey: "companion_sat_sync") }
    }
    var recentHosts: [String] {
        didSet { UserDefaults.standard.set(recentHosts, forKey: "companion_recent_hosts") }
    }

    // MARK: - 連線與協定狀態

    var isHTTPConnected: Bool = false
    var satelliteState: CompanionSatelliteState = .disconnected
    var companionVersion: String?
    var statusText: String = ""

    var isSatelliteConnected: Bool { satelliteState.isConnected }
    var isConnected: Bool { isHTTPConnected || isSatelliteConnected }

    // MARK: - 平板鍵盤網格、分頁與編輯狀態

    var gridPreset: CompanionGridPreset {
        didSet {
            UserDefaults.standard.set(gridPreset.rawValue, forKey: "companion_grid_preset")
            if isSatelliteConnected {
                runtimeKeys.removeAll()
                decodedBitmaps.removeAll()
                satelliteClient.updateSurfaceLayout(keysTotal: gridPreset.totalKeys, keysPerRow: gridPreset.columns)
            }
        }
    }

    var apiPage: Int = 1
    var satelliteSyncedPage: Int = 1
    var isEditMode: Bool = false
    var swapSource: CompanionCoord?
    var activePressKeys: Set<String> = []

    /// 本機客製化按鍵設定（Key 為 "page/row/col"）
    var buttonConfigs: [String: CompanionButtonConfig] = [:] {
        didSet { persistButtonConfigs() }
    }

    /// 自訂分頁名稱（Key 為頁碼）
    var pageNames: [Int: String] = [:] {
        didSet { persistPageNames() }
    }

    /// Satellite KEY-STATE 即時推播狀態（Key 為 keyIndex 0..N-1）
    var runtimeKeys: [Int: CompanionKeyRuntimeState] = [:]
    var decodedBitmaps: [Int: UIImage] = [:]

    /// 目前頁面是否處於 Satellite 即時同步模式
    var isViewingSatelliteSyncedPage: Bool {
        satelliteEnabled && isSatelliteConnected && useSatelliteSync && (apiPage == satelliteSyncedPage)
    }

    // MARK: - 變數與日誌

    var pinnedVariables: [PinnedCompanionVariable] = [] {
        didSet { persistPinnedVariables() }
    }
    var variableValues: [String: String] = [:]
    var customVarName: String = "cue"
    var customVarValue: String = ""
    var moduleConnLabel: String = "gostream"
    var moduleVarName: String = "pgm"
    var moduleVarValue: String = ""
    var apiLogs: [CompanionAPILog] = []

    // MARK: - 探索與裝置識別

    let scanner = CompanionDiscoveryScanner()
    var showDiscoverySheet: Bool = false
    let deviceId: String

    private let satelliteClient = CompanionSatelliteClient()
    private var reconnectTask: Task<Void, Never>?
    private let timeFormatter: DateFormatter = {
        let df = DateFormatter()
        df.dateFormat = "HH:mm:ss"
        return df
    }()

    var baseURLString: String {
        let trimmed = host.trimmingCharacters(in: .whitespacesAndNewlines)
        return "http://\(trimmed):\(port)"
    }

    var adminURL: URL? {
        let trimmed = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, port > 0, port <= 65535 else { return nil }
        return URL(string: "\(baseURLString)/")
    }

    var webButtonsURL: URL? {
        let trimmed = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, port > 0, port <= 65535 else { return nil }
        return URL(string: "\(baseURLString)/tablet")
    }

    init() {
        self.host = UserDefaults.standard.string(forKey: "companion_host") ?? "127.0.0.1"
        let savedPort = UserDefaults.standard.integer(forKey: "companion_port")
        self.port = savedPort > 0 ? savedPort : 8000
        let savedSatPort = UserDefaults.standard.integer(forKey: "companion_sat_port")
        self.satellitePort = savedSatPort > 0 ? savedSatPort : 16622

        if UserDefaults.standard.object(forKey: "companion_sat_enabled") != nil {
            self.satelliteEnabled = UserDefaults.standard.bool(forKey: "companion_sat_enabled")
        } else {
            self.satelliteEnabled = true
        }
        if UserDefaults.standard.object(forKey: "companion_sat_sync") != nil {
            self.useSatelliteSync = UserDefaults.standard.bool(forKey: "companion_sat_sync")
        } else {
            self.useSatelliteSync = true
        }

        if let rawGrid = UserDefaults.standard.string(forKey: "companion_grid_preset"),
           let preset = CompanionGridPreset(rawValue: rawGrid) {
            self.gridPreset = preset
        } else {
            self.gridPreset = .deck32
        }

        self.recentHosts = UserDefaults.standard.stringArray(forKey: "companion_recent_hosts") ?? []

        if let existingId = UserDefaults.standard.string(forKey: "companion_device_id"), !existingId.isEmpty {
            self.deviceId = existingId
        } else {
            let newId = "duetpad-\(UUID().uuidString.prefix(8).lowercased())"
            UserDefaults.standard.set(newId, forKey: "companion_device_id")
            self.deviceId = newId
        }

        self.buttonConfigs = Self.loadButtonConfigs()
        self.pageNames = Self.loadPageNames()
        self.pinnedVariables = Self.loadPinnedVariables()
        setupSatelliteCallbacks()
    }

    // MARK: - Satellite Callbacks

    private func setupSatelliteCallbacks() {
        satelliteClient.onStateChange = { [weak self] newState in
            Task { @MainActor [weak self] in
                self?.handleSatelliteStateChange(newState)
            }
        }
        satelliteClient.onKeyState = { [weak self] update in
            Task { @MainActor [weak self] in
                self?.applySatelliteKeyUpdate(update)
            }
        }
        satelliteClient.onLog = { [weak self] channel, msg, ok in
            Task { @MainActor [weak self] in
                self?.appendLog(channel, "TCP", msg, success: ok)
            }
        }
    }

    private func handleSatelliteStateChange(_ newState: CompanionSatelliteState) {
        satelliteState = newState
        switch newState {
        case .connected(let version):
            companionVersion = version
            recordRecentHost(host)
            reconnectTask?.cancel()
            reconnectTask = nil
        case .failed:
            scheduleSatelliteReconnectIfNeeded()
        case .disconnected:
            runtimeKeys.removeAll()
            decodedBitmaps.removeAll()
        case .connecting:
            break
        }
    }

    private func applySatelliteKeyUpdate(_ update: CompanionSatelliteKeyUpdate) {
        var state = runtimeKeys[update.keyIndex] ?? CompanionKeyRuntimeState(keyIndex: update.keyIndex)
        if let text = update.text { state.text = text }
        if let color = update.colorHex { state.colorHex = color }
        if let fg = update.textColorHex { state.textColorHex = fg }
        if let size = update.fontSize { state.fontSize = size }
        if let pressed = update.pressed { state.pressed = pressed }
        if let keyType = update.keyType { state.keyType = keyType }
        if let loc = update.location {
            state.location = loc
            if update.keyIndex == 0,
               let pageStr = loc.split(separator: "/").first,
               let remotePage = Int(pageStr),
               remotePage > 0 {
                let prevRemote = satelliteSyncedPage
                satelliteSyncedPage = remotePage
                if useSatelliteSync && apiPage == prevRemote {
                    apiPage = remotePage
                }
            }
        }
        if let bmpData = update.bitmapData {
            state.bitmapData = bmpData
            if let image = CompanionVisualCodec.decodeUIImage(from: bmpData) {
                decodedBitmaps[update.keyIndex] = image
            }
        }
        runtimeKeys[update.keyIndex] = state
    }

    // MARK: - 連線控制

    func openDiscoveryAndScan() {
        showDiscoverySheet = true
        scanner.startScan(port: port, satellitePort: satellitePort)
    }

    func connectTo(host newHost: String, port newPort: Int? = nil, satellitePort newSatPort: Int? = nil) {
        let trimmed = newHost.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        self.host = trimmed
        if let newPort, newPort > 0, newPort <= 65535 { self.port = newPort }
        if let newSatPort, newSatPort > 0, newSatPort <= 65535 { self.satellitePort = newSatPort }

        runtimeKeys.removeAll()
        decodedBitmaps.removeAll()

        Task {
            await checkConnection()
            await refreshPinnedVariables()
        }
        if satelliteEnabled {
            connectSatellite()
        }
    }

    func reconnectAll() {
        connectTo(host: host, port: port, satellitePort: satellitePort)
    }

    func connectSatellite() {
        reconnectTask?.cancel()
        reconnectTask = nil
        let trimmed = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard satelliteEnabled, !trimmed.isEmpty, satellitePort > 0, satellitePort <= 65535 else { return }
        satelliteClient.connect(
            host: trimmed,
            port: UInt16(satellitePort),
            deviceId: deviceId,
            productName: "DuetPad iPad",
            keysTotal: gridPreset.totalKeys,
            keysPerRow: gridPreset.columns
        )
    }

    func disconnectSatellite() {
        reconnectTask?.cancel()
        reconnectTask = nil
        satelliteClient.disconnect()
    }

    private func scheduleSatelliteReconnectIfNeeded() {
        guard satelliteEnabled else { return }
        reconnectTask?.cancel()
        reconnectTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled, let self, self.satelliteEnabled, !self.isSatelliteConnected else { return }
            self.connectSatellite()
        }
    }

    func checkConnection() async {
        let trimmed = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, port > 0, port <= 65535 else {
            isHTTPConnected = false
            return
        }
        host = trimmed

        guard let url = adminURL else {
            isHTTPConnected = false
            return
        }

        var req = URLRequest(url: url)
        req.timeoutInterval = 3.0
        do {
            let (_, response) = try await URLSession.shared.data(for: req)
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            if code >= 200 && code < 500 {
                isHTTPConnected = true
                statusText = "HTTP \(code)"
                recordRecentHost(trimmed)
                appendLog("HTTP", "GET /", "OK (HTTP \(code))", success: true)
            } else {
                isHTTPConnected = false
                statusText = "HTTP \(code)"
                appendLog("HTTP", "GET /", "HTTP \(code)", success: false)
            }
        } catch {
            isHTTPConnected = false
            statusText = error.localizedDescription
            appendLog("HTTP", "GET /", error.localizedDescription, success: false)
        }
    }

    // MARK: - 按鍵互動與雙協定派發

    func keyIndex(row: Int, column: Int) -> Int {
        row * gridPreset.columns + column
    }

    func coordKey(page: Int, row: Int, column: Int) -> String {
        "\(page)/\(row)/\(column)"
    }

    func buttonConfig(page: Int, row: Int, column: Int) -> CompanionButtonConfig {
        buttonConfigs[coordKey(page: page, row: row, column: column)] ?? CompanionButtonConfig()
    }

    func runtimeState(row: Int, column: Int) -> CompanionKeyRuntimeState? {
        guard isViewingSatelliteSyncedPage else { return nil }
        return runtimeKeys[keyIndex(row: row, column: column)]
    }

    func decodedBitmap(row: Int, column: Int) -> UIImage? {
        guard isViewingSatelliteSyncedPage else { return nil }
        return decodedBitmaps[keyIndex(row: row, column: column)]
    }

    func triggerTap(row: Int, column: Int) {
        let keyIdx = keyIndex(row: row, column: column)
        let coord = coordKey(page: apiPage, row: row, column: column)
        flashOptimisticPress(coord)

        if isViewingSatelliteSyncedPage {
            satelliteClient.sendKeyPress(keyIndex: keyIdx, pressed: true)
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(90))
                self?.satelliteClient.sendKeyPress(keyIndex: keyIdx, pressed: false)
            }
        } else {
            pressButton(page: apiPage, row: row, column: column)
        }
    }

    func triggerDown(row: Int, column: Int) {
        let keyIdx = keyIndex(row: row, column: column)
        let coord = coordKey(page: apiPage, row: row, column: column)
        activePressKeys.insert(coord)

        if isViewingSatelliteSyncedPage {
            satelliteClient.sendKeyPress(keyIndex: keyIdx, pressed: true)
        } else {
            sendHTTPRequest(method: "POST", path: "/api/location/\(apiPage)/\(row)/\(column)/down")
        }
    }

    func triggerUp(row: Int, column: Int) {
        let keyIdx = keyIndex(row: row, column: column)
        let coord = coordKey(page: apiPage, row: row, column: column)
        activePressKeys.remove(coord)

        if isViewingSatelliteSyncedPage {
            satelliteClient.sendKeyPress(keyIndex: keyIdx, pressed: false)
        } else {
            sendHTTPRequest(method: "POST", path: "/api/location/\(apiPage)/\(row)/\(column)/up")
        }
    }

    func triggerRotate(row: Int, column: Int, direction: Int) {
        let keyIdx = keyIndex(row: row, column: column)
        let coord = coordKey(page: apiPage, row: row, column: column)
        flashOptimisticPress(coord)

        if isViewingSatelliteSyncedPage {
            satelliteClient.sendKeyRotate(keyIndex: keyIdx, direction: direction)
        } else {
            let suffix = direction >= 0 ? "rotate-right" : "rotate-left"
            sendHTTPRequest(method: "POST", path: "/api/location/\(apiPage)/\(row)/\(column)/\(suffix)")
        }
    }

    private func flashOptimisticPress(_ coord: String) {
        activePressKeys.insert(coord)
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(160))
            self?.activePressKeys.remove(coord)
        }
    }

    // MARK: - 按鍵設定、交換與樣式同步 (POST /api/location/<p>/<r>/<c>/style)

    func updateButtonConfig(page: Int, row: Int, column: Int, config: CompanionButtonConfig) {
        let key = coordKey(page: page, row: row, column: column)
        buttonConfigs[key] = config

        if config.syncStyleToServer {
            pushButtonStyleToServer(page: page, row: row, column: column, config: config)
        }
    }

    func clearButtonConfig(page: Int, row: Int, column: Int) {
        buttonConfigs.removeValue(forKey: coordKey(page: page, row: row, column: column))
    }

    func swapButtons(from a: CompanionCoord, to b: CompanionCoord) {
        guard a != b else { return }
        let cfgA = buttonConfigs[a.key]
        let cfgB = buttonConfigs[b.key]

        if let cfgB {
            buttonConfigs[a.key] = cfgB
            if cfgB.syncStyleToServer {
                pushButtonStyleToServer(page: a.page, row: a.row, column: a.col, config: cfgB)
            }
        } else {
            buttonConfigs.removeValue(forKey: a.key)
        }

        if let cfgA {
            buttonConfigs[b.key] = cfgA
            if cfgA.syncStyleToServer {
                pushButtonStyleToServer(page: b.page, row: b.row, column: b.col, config: cfgA)
            }
        } else {
            buttonConfigs.removeValue(forKey: b.key)
        }
    }

    func pushButtonStyleToServer(page: Int, row: Int, column: Int, config: CompanionButtonConfig) {
        var payload: [String: String] = [:]
        if let label = config.label?.trimmingCharacters(in: .whitespacesAndNewlines), !label.isEmpty {
            payload["text"] = label
        }
        if let bgHex = config.bgHex {
            payload["bgcolor"] = bgHex
        }
        if let textHex = config.textHex {
            payload["color"] = textHex
        }
        guard !payload.isEmpty,
              let jsonData = try? JSONSerialization.data(withJSONObject: payload) else { return }

        let path = "/api/location/\(page)/\(row)/\(column)/style"
        sendHTTPRequest(method: "POST", path: path, jsonBody: jsonData)
    }

    func selectPage(_ newPage: Int) {
        let clamped = max(1, min(99, newPage))
        apiPage = clamped
    }

    func pageDisplayName(_ page: Int) -> String {
        if let custom = pageNames[page], !custom.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return custom
        }
        return "P\(page)"
    }

    func setPageName(_ name: String, for page: Int) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            pageNames.removeValue(forKey: page)
        } else {
            pageNames[page] = trimmed
        }
    }

    // MARK: - Companion HTTP Remote Control API (v3/v4/v5)

    /// POST /api/location/<page>/<row>/<column>/press
    func pressButton(page: Int, row: Int, column: Int) {
        let path = "/api/location/\(page)/\(row)/\(column)/press"
        sendHTTPRequest(method: "POST", path: path)
    }

    /// POST /api/surfaces/rescan
    func rescanSurfaces() {
        sendHTTPRequest(method: "POST", path: "/api/surfaces/rescan")
    }

    /// GET /api/custom-variable/<name>/value
    func getCustomVariable(name overrideName: String? = nil) {
        let name = (overrideName ?? customVarName).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty,
              let encodedName = name.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) else { return }
        let path = "/api/custom-variable/\(encodedName)/value"
        sendHTTPRequest(method: "GET", path: path) { [weak self] body in
            guard let self, let body else { return }
            self.variableValues["custom:\(name)"] = body
            if name == self.customVarName {
                self.customVarValue = body
            }
        }
    }

    /// POST /api/custom-variable/<name>/value?value=<value>
    func setCustomVariable(name overrideName: String? = nil, value overrideValue: String? = nil) {
        let name = (overrideName ?? customVarName).trimmingCharacters(in: .whitespacesAndNewlines)
        let val = overrideValue ?? customVarValue
        guard !name.isEmpty,
              let encodedName = name.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
              let encodedVal = val.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) else { return }
        let path = "/api/custom-variable/\(encodedName)/value?value=\(encodedVal)"
        variableValues["custom:\(name)"] = val
        sendHTTPRequest(method: "POST", path: path)
    }

    /// GET /api/variable/<connection_label>/<name>/value
    func getModuleVariable(connection overrideConn: String? = nil, name overrideName: String? = nil) {
        let conn = (overrideConn ?? moduleConnLabel).trimmingCharacters(in: .whitespacesAndNewlines)
        let name = (overrideName ?? moduleVarName).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !conn.isEmpty, !name.isEmpty,
              let encConn = conn.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
              let encName = name.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) else { return }
        let path = "/api/variable/\(encConn)/\(encName)/value"
        sendHTTPRequest(method: "GET", path: path) { [weak self] body in
            guard let self, let body else { return }
            self.variableValues["\(conn):\(name)"] = body
            if conn == self.moduleConnLabel && name == self.moduleVarName {
                self.moduleVarValue = body
            }
        }
    }

    func refreshPinnedVariables() async {
        for item in pinnedVariables {
            if item.isCustom {
                getCustomVariable(name: item.name)
            } else {
                getModuleVariable(connection: item.connectionLabel, name: item.name)
            }
        }
    }

    func addPinnedVariable(isCustom: Bool, connectionLabel: String, name: String) {
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanConn = isCustom ? "custom" : connectionLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanName.isEmpty, !cleanConn.isEmpty else { return }
        let id = "\(cleanConn):\(cleanName)"
        guard !pinnedVariables.contains(where: { $0.id == id }) else { return }
        pinnedVariables.append(
            PinnedCompanionVariable(
                id: id,
                isCustom: isCustom,
                connectionLabel: cleanConn,
                name: cleanName,
                quickPresets: []
            )
        )
    }

    func removePinnedVariable(_ id: String) {
        pinnedVariables.removeAll { $0.id == id }
    }

    private func sendHTTPRequest(
        method: String,
        path: String,
        jsonBody: Data? = nil,
        onBody: (@MainActor (String?) -> Void)? = nil
    ) {
        guard let url = URL(string: "\(baseURLString)\(path)") else {
            appendLog("HTTP", "\(method) \(path)", "Invalid URL", success: false)
            return
        }

        Task {
            var req = URLRequest(url: url)
            req.httpMethod = method
            req.timeoutInterval = 3.0
            if let jsonBody {
                req.httpBody = jsonBody
                req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            }

            do {
                let (data, response) = try await URLSession.shared.data(for: req)
                let code = (response as? HTTPURLResponse)?.statusCode ?? 0
                let bodyText = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let ok = (200..<300).contains(code)
                self.isHTTPConnected = ok || self.isHTTPConnected
                self.appendLog("HTTP", "\(method) \(path)", bodyText.isEmpty ? "HTTP \(code)" : "HTTP \(code): \(bodyText)", success: ok)
                if ok {
                    onBody?(bodyText)
                }
            } catch {
                self.appendLog("HTTP", "\(method) \(path)", error.localizedDescription, success: false)
            }
        }
    }

    // MARK: - 歷史與持久化輔助

    func recordRecentHost(_ address: String) {
        let trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        recentHosts.removeAll { $0 == trimmed }
        recentHosts.insert(trimmed, at: 0)
        if recentHosts.count > 6 {
            recentHosts.removeLast(recentHosts.count - 6)
        }
    }

    func removeRecentHost(_ address: String) {
        recentHosts.removeAll { $0 == address }
    }

    private func appendLog(_ channel: String, _ path: String, _ result: String, success: Bool) {
        let entry = CompanionAPILog(
            timestamp: timeFormatter.string(from: Date()),
            channel: channel,
            path: path,
            result: result,
            isSuccess: success
        )
        apiLogs.insert(entry, at: 0)
        if apiLogs.count > 60 {
            apiLogs.removeLast(apiLogs.count - 60)
        }
    }

    private func persistButtonConfigs() {
        if let data = try? JSONEncoder().encode(buttonConfigs) {
            UserDefaults.standard.set(data, forKey: "companion_button_configs_v1")
        }
    }

    private static func loadButtonConfigs() -> [String: CompanionButtonConfig] {
        guard let data = UserDefaults.standard.data(forKey: "companion_button_configs_v1"),
              let decoded = try? JSONDecoder().decode([String: CompanionButtonConfig].self, from: data) else {
            return [:]
        }
        return decoded
    }

    private func persistPageNames() {
        let stringKeyed = Dictionary(uniqueKeysWithValues: pageNames.map { (String($0.key), $0.value) })
        if let data = try? JSONEncoder().encode(stringKeyed) {
            UserDefaults.standard.set(data, forKey: "companion_page_names_v1")
        }
    }

    private static func loadPageNames() -> [Int: String] {
        guard let data = UserDefaults.standard.data(forKey: "companion_page_names_v1"),
              let decoded = try? JSONDecoder().decode([String: String].self, from: data) else {
            return [1: "Main", 2: "Audio", 3: "Cues"]
        }
        var mapped: [Int: String] = [:]
        for (k, v) in decoded {
            if let num = Int(k) { mapped[num] = v }
        }
        return mapped
    }

    private func persistPinnedVariables() {
        if let data = try? JSONEncoder().encode(pinnedVariables) {
            UserDefaults.standard.set(data, forKey: "companion_pinned_vars_v1")
        }
    }

    private static func loadPinnedVariables() -> [PinnedCompanionVariable] {
        if let data = UserDefaults.standard.data(forKey: "companion_pinned_vars_v1"),
           let decoded = try? JSONDecoder().decode([PinnedCompanionVariable].self, from: data),
           !decoded.isEmpty {
            return decoded
        }
        return [
            PinnedCompanionVariable(id: "custom:cue", isCustom: true, connectionLabel: "custom", name: "cue", quickPresets: ["intro", "main", "qa", "end"]),
            PinnedCompanionVariable(id: "custom:status", isCustom: true, connectionLabel: "custom", name: "status", quickPresets: ["READY", "LIVE", "BREAK"]),
            PinnedCompanionVariable(id: "gostream:pgm", isCustom: false, connectionLabel: "gostream", name: "pgm", quickPresets: []),
            PinnedCompanionVariable(id: "gostream:pvw", isCustom: false, connectionLabel: "gostream", name: "pvw", quickPresets: []),
        ]
    }
}
