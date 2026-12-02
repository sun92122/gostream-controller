import Foundation
import Observation
#if canImport(UIKit)
import UIKit
#endif

enum SettingsTab: String, CaseIterable, Identifiable {
    case monitor = "MONITOR"
    case audio = "AUDIO"
    case keyer = "KEY / SSRC"
    case mediaIO = "MEDIA / IO"
    case system = "SYSTEM"

    var id: String { rawValue }
}

struct LogEntry: Identifiable {
    let id = UUID()
    let timestamp: String
    let direction: String // "TX" | "RX" | "SYS"
    let message: String
}

enum NoticeSeverity: Equatable, Sendable {
    case info
    case warning
    case error
}

struct SwitcherNotice: Identifiable, Equatable, Sendable {
    let id = UUID()
    let severity: NoticeSeverity
    let message: String
}

private struct PendingExpectation {
    let id: UUID
    let expectedIds: Set<String>
    let actionLabel: String
    let task: Task<Void, Never>
}

/// 單一狀態真相來源：自動適配 OSEE GoStream 全系列機型並維持裝置狀態一致性
@MainActor
@Observable
final class SwitcherStore {
    // 連線設定
    var host: String {
        didSet { UserDefaults.standard.set(host, forKey: "gsp_host") }
    }
    var port: Int {
        didSet { UserDefaults.standard.set(port, forKey: "gsp_port") }
    }
    var autoReconnect: Bool = true
    var connectionState: GSPConnectionState = .disconnected
    var deviceName: String = "OSEE GoStream"
    var firmwareVersion: String = "-"
    var deviceBuildInfo: String = ""
    var deviceHardwareId: String = ""

    // 裝置型號與協定探索
    var selectedModelOverride: OseeModelKind {
        didSet { UserDefaults.standard.set(selectedModelOverride.rawValue, forKey: "gsp_model_override") }
    }
    var detectedModelKind: OseeModelKind?
    var detectedDialect: GSPProtocolDialect = .v2

    // 動態從裝置查詢的能力欄位（未查詢或空值時依機型預設回退）
    var reportedInputSources: [Int] = []
    var reportedAudioMixSources: [Int] = []
    var reportedVideoOutSources: [Int] = []
    var reportedOutSourceRanges: [Int: [Int]] = [:]
    var reportedKeyCount: Int?
    var reportedDskCount: Int?
    var reportedPlayCount: Int?
    var reportedMultiSourceWindowCount: Int?
    var reportedRecordISOChannels: [Int] = []
    var didReceiveFTBStatus: Bool = false
    var didReceiveDeviceType: Bool = false
    var didReceiveV2CoreReply: Bool = false
    private var didSyncV1Legacy: Bool = false

    // 主導播切換狀態（僅由主機推播或查詢回應更新，避免無效按鍵污染狀態）
    var pgmIndex: Int = 1
    var pvwIndex: Int = 2
    var tBar: Int = 0 // 0...100
    var tBarDraft: Int?
    var transitionStyle: String = "MIX" // MIX | DIP | WIPE
    var transitionRates: [String: Double] = ["MIX": 1.0, "DIP": 1.0, "WIPE": 1.0]
    var transitionRateUsesFrames: Bool = false
    var inTransition: Bool = false
    var ftbStatus: Int = 0 // 0=Off, 1=In Transition, 2=On (Black / Flashing)

    // Keyer (USK / DSK)
    var uskOnAir: [Int: Bool] = [0: false, 1: false]
    var uskEnable: [Int: Bool] = [0: false, 1: false]
    var uskType: [Int: String] = [0: "Luma", 1: "Chroma"]
    var dskOnAir: [Int: Bool] = [0: false, 1: false]
    var dskEnable: [Int: Bool] = [0: false, 1: false]

    // 音訊混音
    // enable: 0=Off, 1=On, 2=AFV
    var audioEnable: [Int: Int] = Dictionary(uniqueKeysWithValues: (1...8).map { ($0, 1) })
    var audioFader: [Int: Double] = Dictionary(uniqueKeysWithValues: (1...8).map { ($0, 0.0) })
    var audioFaderDraft: [Int: Double] = [:]

    // 錄影、串流、Macro 與輸出
    // recordStatus: 0=Stopped, 1=PGM Recording, 2=ISO Recording
    var recordStatus: Int = 0
    var recordDurationSeconds: Int = 0
    // liveStatus: 0=Off, 1=On, 2=Abnormal
    var liveStatus: Int = 0
    var multiViewLayout: Int = 0
    // Output IDs: 20001=SDI Out, 21001=HDMI Out 1, 21002=HDMI Out 2, 22001=USB/UVC
    var outSource: [Int: Int] = [20001: 10010, 21001: 10010, 21002: 9001]
    var macroNames: [Int: String] = [:]
    var macroRunning: [Int: Bool] = [:]

    var isRecording: Bool { recordStatus != 0 }
    var isISORecording: Bool { recordStatus == 2 }
    var isLive: Bool { liveStatus == 1 }

    var transitionRateValue: Double {
        transitionRates[transitionStyle] ?? (transitionRateUsesFrames ? 10.0 : 2.0)
    }

    var transitionRate: Int {
        Int(transitionRateValue.rounded())
    }

    var displayedTBar: Int {
        tBarDraft ?? tBar
    }

    func displayedAudioFader(for channel: Int) -> Double {
        audioFaderDraft[channel] ?? audioFader[channel] ?? 0.0
    }

    // 解析後有效機型與設備能力
    var effectiveModelKind: OseeModelKind {
        if selectedModelOverride != .auto {
            return selectedModelOverride
        }
        return detectedModelKind ?? .duet8ISO
    }

    var workspaceTitle: String {
        if !connectionState.isConnected && selectedModelOverride == .auto && detectedModelKind == nil {
            return "GoStream"
        }
        return effectiveModelKind.shortBadge
    }

    var capabilities: OseeDeviceCapabilities {
        let model = effectiveModelKind
        let dialect = detectedDialect

        let inputs: [Int]
        if !reportedInputSources.isEmpty {
            inputs = reportedInputSources
        } else if dialect == .v1Legacy {
            inputs = Array(0...7)
        } else {
            inputs = model.defaultInputSources
        }

        let audio: [Int]
        if !reportedAudioMixSources.isEmpty {
            audio = reportedAudioMixSources
        } else if dialect == .v1Legacy {
            audio = Array(0...6)
        } else {
            audio = model.defaultAudioSources
        }

        let outputs: [Int]
        if !reportedVideoOutSources.isEmpty {
            outputs = reportedVideoOutSources
        } else if dialect == .v1Legacy {
            outputs = [0, 1, 2]
        } else {
            outputs = model.defaultVideoOutSources
        }

        let keyCount = max(0, reportedKeyCount ?? model.defaultKeyCount)
        let dskCount = max(0, reportedDskCount ?? model.defaultDskCount)
        let playCount = max(0, reportedPlayCount ?? model.defaultPlayCount)
        let msCount = max(0, reportedMultiSourceWindowCount ?? (model == .duet8ISO ? 4 : 2))

        let supportsISO: Bool
        if selectedModelOverride != .auto && selectedModelOverride != .duet8ISO {
            supportsISO = false
        } else if !reportedRecordISOChannels.isEmpty {
            supportsISO = true
        } else {
            supportsISO = model.defaultSupportsISORecord && dialect != .v1Legacy
        }

        let supportsSDI: Bool
        if !reportedVideoOutSources.isEmpty {
            supportsSDI = reportedVideoOutSources.contains(GSPSourceCatalog.sdiOut)
        } else {
            supportsSDI = model.defaultSupportsSDIOut
        }

        let supportsFTB: Bool
        if model == .duet8ISO {
            supportsFTB = didReceiveFTBStatus || !connectionState.isConnected
        } else {
            supportsFTB = true
        }

        return OseeDeviceCapabilities(
            modelKind: model,
            dialect: dialect,
            inputSources: inputs,
            audioMixSources: audio,
            videoOutSources: outputs,
            outSourceRanges: reportedOutSourceRanges,
            keyCount: keyCount,
            dskCount: dskCount,
            playCount: playCount,
            multiSourceWindowCount: msCount,
            supportsISORecord: supportsISO,
            supportsFTB: supportsFTB,
            supportsSDIOut: supportsSDI
        )
    }

    // 介面與安全偏好
    var recentHosts: [String] {
        didSet { UserDefaults.standard.set(recentHosts, forKey: "gsp_recent_hosts") }
    }
    var channelNames: [String] {
        didSet { UserDefaults.standard.set(channelNames, forKey: "gsp_channel_names") }
    }
    var customSourceLabels: [Int: String] {
        didSet { Self.saveCustomSourceLabels(customSourceLabels) }
    }
    var pgmSafetyLock: Bool {
        didSet { UserDefaults.standard.set(pgmSafetyLock, forKey: "gsp_pgm_safety_lock") }
    }
    var ftbEnabled: Bool {
        didSet { UserDefaults.standard.set(ftbEnabled, forKey: "gsp_ftb_enabled") }
    }
    var appLanguage: AppLanguage {
        didSet { UserDefaults.standard.set(appLanguage.rawValue, forKey: "duetpad_language") }
    }
    var resolvedLanguage: ResolvedLanguage {
        appLanguage.resolved
    }
    var keepScreenAwake: Bool = true {
        didSet {
            #if canImport(UIKit)
            UIApplication.shared.isIdleTimerDisabled = keepScreenAwake
            #endif
        }
    }

    // 非阻塞提醒橫幅（未支援 / 無回應 / 硬體異常）
    var activeNotice: SwitcherNotice?

    // 區域網路裝置探索器與彈窗控制（啟動時自動彈出掃描）
    let scanner = GSPDiscoveryScanner()
    var showDiscoverySheet: Bool = false

    func openDiscoveryAndScan() {
        showDiscoverySheet = true
        scanner.startScan(port: port)
    }

    // 封包即時日誌
    var logs: [LogEntry] = []

    private let client: GSPTransport
    private var reconnectTask: Task<Void, Never>?
    private var syncPhase2Task: Task<Void, Never>?
    private var legacyProbeTask: Task<Void, Never>?
    private var noticeDismissTask: Task<Void, Never>?
    private var tBarDraftClearTask: Task<Void, Never>?
    private var audioDraftClearTasks: [Int: Task<Void, Never>] = [:]
    private var pendingExpectations: [PendingExpectation] = []
    private var lastThrottleSent: [String: Date] = [:]
    private let timeFormatter: DateFormatter = {
        let df = DateFormatter()
        df.dateFormat = "HH:mm:ss.S"
        return df
    }()

    convenience init() {
        self.init(client: GSPClient())
    }

    init(client: GSPTransport) {
        self.client = client
        self.host = UserDefaults.standard.string(forKey: "gsp_host") ?? "127.0.0.1"
        let savedPort = UserDefaults.standard.integer(forKey: "gsp_port")
        self.port = savedPort > 0 ? savedPort : 19010
        self.recentHosts = UserDefaults.standard.stringArray(forKey: "gsp_recent_hosts") ?? []
        if let rawOverride = UserDefaults.standard.string(forKey: "gsp_model_override"),
           let parsedOverride = OseeModelKind(rawValue: rawOverride) {
            self.selectedModelOverride = parsedOverride
        } else {
            self.selectedModelOverride = .auto
        }
        if UserDefaults.standard.object(forKey: "gsp_pgm_safety_lock") != nil {
            self.pgmSafetyLock = UserDefaults.standard.bool(forKey: "gsp_pgm_safety_lock")
        } else {
            self.pgmSafetyLock = true
        }
        self.ftbEnabled = UserDefaults.standard.bool(forKey: "gsp_ftb_enabled")
        if let rawLang = UserDefaults.standard.string(forKey: "duetpad_language"),
           let savedLang = AppLanguage(rawValue: rawLang) {
            self.appLanguage = savedLang
        } else {
            self.appLanguage = .system
        }
        if let savedNames = UserDefaults.standard.stringArray(forKey: "gsp_channel_names"), savedNames.count == 8 {
            self.channelNames = savedNames
        } else {
            self.channelNames = (1...8).map { "CAM \($0)" }
        }
        self.customSourceLabels = Self.loadCustomSourceLabels()

        #if canImport(UIKit)
        UIApplication.shared.isIdleTimerDisabled = true
        #endif
        wireClientCallbacks()
    }

    private static func loadCustomSourceLabels() -> [Int: String] {
        guard let data = UserDefaults.standard.data(forKey: "gsp_custom_source_labels"),
              let raw = try? JSONDecoder().decode([String: String].self, from: data) else {
            return [:]
        }
        var result: [Int: String] = [:]
        for (k, v) in raw {
            if let id = Int(k) {
                result[id] = v
            }
        }
        return result
    }

    private static func saveCustomSourceLabels(_ labels: [Int: String]) {
        let stringKeyed = Dictionary(uniqueKeysWithValues: labels.map { (String($0.key), $0.value) })
        if let data = try? JSONEncoder().encode(stringKeyed) {
            UserDefaults.standard.set(data, forKey: "gsp_custom_source_labels")
        }
    }

    private func wireClientCallbacks() {
        client.onStateChange = { [weak self] newState in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.connectionState = newState
                self.appendLog("SYS", "連線狀態：\(newState.label)")
                switch newState {
                case .connected:
                    self.reconnectTask?.cancel()
                    self.reconnectTask = nil
                    self.recordRecentHost(self.host)
                    self.resetConnectionCapabilities()
                    self.syncAllState()
                case .failed:
                    self.cancelPendingTasks()
                    self.scheduleAutoReconnectIfNeeded()
                case .disconnected:
                    self.cancelPendingTasks()
                case .connecting:
                    break
                }
            }
        }

        client.onCommandsReceived = { [weak self] commands in
            Task { @MainActor [weak self] in
                guard let self else { return }
                for cmd in commands {
                    self.applyIncoming(cmd)
                }
            }
        }

        client.onError = { [weak self] message in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.appendLog("SYS", "⚠️ \(message)")
                self.showNotice(.error, message)
            }
        }
    }

    private func resetConnectionCapabilities() {
        cancelPendingTasks()
        detectedModelKind = nil
        detectedDialect = .v2
        deviceBuildInfo = ""
        deviceHardwareId = ""
        reportedInputSources = []
        reportedAudioMixSources = []
        reportedVideoOutSources = []
        reportedOutSourceRanges = [:]
        reportedKeyCount = nil
        reportedDskCount = nil
        reportedPlayCount = nil
        reportedMultiSourceWindowCount = nil
        reportedRecordISOChannels = []
        didReceiveFTBStatus = false
        didReceiveDeviceType = false
        didReceiveV2CoreReply = false
        didSyncV1Legacy = false
        transitionRateUsesFrames = false
        transitionRates = ["MIX": 1.0, "DIP": 1.0, "WIPE": 1.0]
        tBarDraft = nil
        audioFaderDraft.removeAll()
        macroNames.removeAll()
        macroRunning.removeAll()
    }

    private func cancelPendingTasks() {
        syncPhase2Task?.cancel()
        syncPhase2Task = nil
        legacyProbeTask?.cancel()
        legacyProbeTask = nil
        tBarDraftClearTask?.cancel()
        tBarDraftClearTask = nil
        for task in audioDraftClearTasks.values {
            task.cancel()
        }
        audioDraftClearTasks.removeAll()
        for exp in pendingExpectations {
            exp.task.cancel()
        }
        pendingExpectations.removeAll()
    }

    // MARK: - 標籤與輸出輔助手冊

    func label(forInputSource sourceId: Int) -> String {
        GSPSourceCatalog.inputLabel(
            for: sourceId,
            channelNames: channelNames,
            customSourceLabels: customSourceLabels,
            dialect: capabilities.dialect
        )
    }

    func label(forAudioSource sourceId: Int) -> String {
        GSPSourceCatalog.audioLabel(
            for: sourceId,
            channelNames: channelNames,
            customSourceLabels: customSourceLabels,
            dialect: capabilities.dialect
        )
    }

    func updateLabel(forSource sourceId: Int, newLabel: String) {
        let trimmed = newLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        if capabilities.dialect == .v2, (1...8).contains(sourceId), channelNames.indices.contains(sourceId - 1) {
            channelNames[sourceId - 1] = trimmed.isEmpty ? "CAM \(sourceId)" : trimmed
        } else if capabilities.dialect == .v1Legacy, (0...3).contains(sourceId), channelNames.indices.contains(sourceId) {
            channelNames[sourceId] = trimmed.isEmpty ? "CAM \(sourceId + 1)" : trimmed
        } else if trimmed.isEmpty {
            customSourceLabels.removeValue(forKey: sourceId)
        } else {
            customSourceLabels[sourceId] = trimmed
        }
    }

    func outputTitle(for outputId: Int) -> String {
        GSPSourceCatalog.outputTitle(for: outputId, dialect: capabilities.dialect)
    }

    func outputSourceOptions(for outputId: Int) -> [Int] {
        let base: [Int]
        if let reported = capabilities.outSourceRanges[outputId], !reported.isEmpty {
            base = reported
        } else {
            base = GSPSourceCatalog.defaultOutSourceOptions(
                for: capabilities.dialect,
                inputSources: capabilities.inputSources
            )
        }
        if let current = outSource[outputId], !base.contains(current) {
            return [current] + base
        }
        return base
    }

    func outputSourceLabel(for sourceId: Int) -> String {
        GSPSourceCatalog.outputSourceLabel(
            for: sourceId,
            channelNames: channelNames,
            dialect: capabilities.dialect
        )
    }

    // MARK: - 連線控制

    func connect() {
        reconnectTask?.cancel()
        let trimmed = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, port > 0, port <= 65535 else {
            appendLog("SYS", "請輸入有效的 IP 與連接埠")
            return
        }
        host = trimmed
        appendLog("SYS", "嘗試連線 \(trimmed):\(port)")
        client.connect(host: trimmed, port: UInt16(port))
    }

    func connectTo(host newHost: String, port newPort: Int? = nil, hintModel: OseeModelKind? = nil) {
        self.host = newHost.trimmingCharacters(in: .whitespacesAndNewlines)
        if let newPort { self.port = newPort }
        if let hintModel, hintModel != .auto {
            self.detectedModelKind = hintModel
        }
        self.autoReconnect = true
        self.connect()
    }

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

    func disconnect() {
        reconnectTask?.cancel()
        reconnectTask = nil
        cancelPendingTasks()
        autoReconnect = false
        client.disconnect()
    }

    private func scheduleAutoReconnectIfNeeded() {
        guard autoReconnect else { return }
        reconnectTask?.cancel()
        reconnectTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard let self, !Task.isCancelled, self.autoReconnect, !self.connectionState.isConnected else { return }
            self.connect()
        }
    }

    // MARK: - 指令傳送與狀態確認（無效操作不污染狀態）

    func send(id: String, type: String = "set", value: [GSPValue]? = nil) {
        let cmd = GSPCommand(id: id, type: type, value: value)
        let valStr = value.map { $0.map(\.description).joined(separator: ", ") } ?? ""
        appendLog("TX", "\(type) \(id) [\(valStr)]")
        client.send(cmd)
    }

    func sendThrottled(id: String, key: String, value: [GSPValue], interval: TimeInterval = 0.05) {
        let now = Date()
        if let last = lastThrottleSent[key], now.timeIntervalSince(last) < interval {
            return
        }
        lastThrottleSent[key] = now
        send(id: id, type: "set", value: value)
    }

    /// 依原模組建議：連續相依指令之間插入 200ms 延遲避免套用到舊狀態
    func sendDependentSequence(_ commands: [(id: String, value: [GSPValue]?)]) {
        Task { @MainActor in
            for (index, item) in commands.enumerated() {
                send(id: item.id, type: "set", value: item.value)
                if index < commands.count - 1 {
                    try? await Task.sleep(for: .milliseconds(200))
                }
            }
        }
    }

    func showNotice(_ severity: NoticeSeverity, _ message: String) {
        noticeDismissTask?.cancel()
        activeNotice = SwitcherNotice(severity: severity, message: message)
        noticeDismissTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(3.5))
            guard let self, !Task.isCancelled else { return }
            self.activeNotice = nil
        }
    }

    func dismissNotice() {
        noticeDismissTask?.cancel()
        noticeDismissTask = nil
        activeNotice = nil
    }

    private func ensureConnectedForAction() -> Bool {
        guard connectionState.isConnected else {
            let msg = L10n.t("notice.notConnected", resolvedLanguage)
            appendLog("SYS", "⚠️ \(msg)")
            showNotice(.warning, msg)
            return false
        }
        return true
    }

    private func reportUnsupported(_ actionLabel: String) {
        let modelLabel = effectiveModelKind.shortBadge
        let msg = L10n.actionNotSupported(actionLabel, modelLabel, resolvedLanguage)
        appendLog("SYS", "⚠️ \(msg)")
        showNotice(.warning, msg)
    }

    private func registerExpectation(for expectedIds: Set<String>, label: String, timeoutMs: Int = 1250) {
        // 移除同一批指令舊的逾時追蹤，避免快速連按誤報
        pendingExpectations.removeAll { !$0.expectedIds.isDisjoint(with: expectedIds) && $0.actionLabel == label }

        let expId = UUID()
        let task = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(timeoutMs))
            guard let self, !Task.isCancelled else { return }
            guard let idx = self.pendingExpectations.firstIndex(where: { $0.id == expId }) else { return }
            self.pendingExpectations.remove(at: idx)
            guard self.connectionState.isConnected else { return }
            let msg = L10n.actionNoResponse(label, self.resolvedLanguage)
            self.appendLog("SYS", "⚠️ \(msg)")
            self.showNotice(.warning, msg)
        }
        pendingExpectations.append(PendingExpectation(id: expId, expectedIds: expectedIds, actionLabel: label, task: task))
    }

    private func resolveExpectations(for commandId: String) {
        var remaining: [PendingExpectation] = []
        for exp in pendingExpectations {
            if exp.expectedIds.contains(commandId) {
                exp.task.cancel()
            } else {
                remaining.append(exp)
            }
        }
        pendingExpectations = remaining
    }

    // MARK: - 兩階段狀態同步（先查設備型號與清單，再查各通道細節）

    func syncAllState() {
        syncPhase2Task?.cancel()
        legacyProbeTask?.cancel()

        // Phase 1：GSP v2 裝置識別與動態能力清單（參考 device_cmd.ts）
        let phase1Ids = [
            "deviceName", "version", "buildInfo", "deviceId", "deviceType",
            "inputList", "audioMixerInputSourceList", "multiSourceWindowCount",
            "keyCount", "dskCount", "playCount", "recordISOChannelList",
            "outSourceList", "audioMixerOutSourceList"
        ]
        for id in phase1Ids {
            send(id: id, type: "get")
        }

        // Phase 2：依已取得的機型能力同步所有狀態（約 220ms 後執行，與 companion 模組 300ms 策略一致）
        syncPhase2Task = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(220))
            guard let self, !Task.isCancelled, self.connectionState.isConnected else { return }
            self.syncPhase2State()
        }

        // 若超過 650ms 仍未收到任何 GSP v2 核心回覆，探測是否為舊版韌體 (GSP v1)
        legacyProbeTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(650))
            guard let self, !Task.isCancelled, self.connectionState.isConnected else { return }
            guard self.detectedDialect == .v2 && !self.didReceiveDeviceType && !self.didReceiveV2CoreReply else { return }
            self.probeLegacyV1()
        }
    }

    private func syncPhase2State() {
        if detectedDialect == .v1Legacy {
            syncV1LegacyState()
            return
        }

        let caps = capabilities
        let getIds = [
            "pgmIndex", "pvwIndex", "tBar", "transitionStatus",
            "transitionStyle", "transitionMixRate", "transitionDipRate", "transitionWipeRate",
            "ftbStatus", "recordStatus", "recordDuration", "live", "multiViewLayout", "macroInfos"
        ]
        for id in getIds {
            send(id: id, type: "get")
        }

        for idx in 0..<max(1, caps.keyCount) {
            send(id: "keyOnAir", type: "get", value: [.int(idx)])
            send(id: "keyEnable", type: "get", value: [.int(idx)])
            send(id: "keyType", type: "get", value: [.int(idx)])
        }

        for idx in 0..<max(1, caps.dskCount) {
            send(id: "dskOnAir", type: "get", value: [.int(idx)])
            send(id: "dskEnable", type: "get", value: [.int(idx)])
        }

        for ch in caps.audioMixSources {
            send(id: "audioMixerEnable", type: "get", value: [.int(ch)])
            send(id: "audioMixerFader", type: "get", value: [.int(ch)])
        }

        for outId in caps.videoOutSources {
            send(id: "outSourceRange", type: "get", value: [.int(outId)])
            send(id: "outSource", type: "get", value: [.int(outId)])
        }
    }

    private func enterV1LegacyDialectIfNeeded() {
        guard !didReceiveDeviceType && !didReceiveV2CoreReply else { return }
        detectedDialect = .v1Legacy
        guard !didSyncV1Legacy else { return }
        didSyncV1Legacy = true
        syncPhase2Task?.cancel()
        legacyProbeTask?.cancel()
        syncV1LegacyState()
    }

    private func probeLegacyV1() {
        appendLog("SYS", "未偵測到 GSP v2 型號回報，嘗試相容舊版 GSP v1 探測")
        for id in ["transitionIndex", "mvLayout", "record", "ftb"] {
            send(id: id, type: "get")
        }
        send(id: "audioEnable", type: "get", value: [.int(0)])
    }

    private func syncV1LegacyState() {
        for id in ["pgmIndex", "pvwIndex", "transitionIndex", "ftb", "record", "live", "mvLayout", "keyOnAir", "dskOnAir", "upStreamKeyType"] {
            send(id: id, type: "get")
        }
        for styleIdx in 0..<3 {
            send(id: "transitionRate", type: "get", value: [.int(styleIdx)])
        }
        for ch in 0...6 {
            send(id: "audioEnable", type: "get", value: [.int(ch)])
        }
        for ch in 0...7 {
            send(id: "audioFader", type: "get", value: [.int(ch)])
        }
        for outIdx in 0...2 {
            send(id: "outSource", type: "get", value: [.int(outIdx)])
        }
    }

    // MARK: - 導播機操作動作（嚴格保持狀態正確，不提前污染狀態）

    func selectPGM(_ channel: Int) {
        guard ensureConnectedForAction() else { return }
        if !capabilities.inputSources.contains(channel) {
            reportUnsupported("PGM \(label(forInputSource: channel))")
            return
        }
        let changed = (pgmIndex != channel)
        send(id: "pgmIndex", value: [.int(channel)])
        if changed {
            registerExpectation(for: ["pgmIndex"], label: "PGM \(label(forInputSource: channel))")
        }
    }

    func selectPVW(_ channel: Int) {
        guard ensureConnectedForAction() else { return }
        if !capabilities.inputSources.contains(channel) {
            reportUnsupported("PVW \(label(forInputSource: channel))")
            return
        }
        let changed = (pvwIndex != channel)
        send(id: "pvwIndex", value: [.int(channel)])
        if changed {
            registerExpectation(for: ["pvwIndex"], label: "PVW \(label(forInputSource: channel))")
        }
    }

    func cut() {
        guard ensureConnectedForAction() else { return }
        send(id: "cutTransition")
        if pgmIndex != pvwIndex {
            registerExpectation(for: ["pgmIndex", "pvwIndex"], label: "CUT")
        }
    }

    func autoTransition() {
        guard ensureConnectedForAction() else { return }
        send(id: "autoTransition")
        if pgmIndex != pvwIndex {
            registerExpectation(for: ["pgmIndex", "pvwIndex", "tBar", "transitionStatus"], label: "AUTO", timeoutMs: 2500)
        }
    }

    func toggleFTB() {
        guard ensureConnectedForAction() else { return }
        // Issue #190：FTB 指令為 Toggle，狀態由主機推播 0/1/2 驅動
        send(id: "ftb")
        let expected: Set<String> = capabilities.dialect == .v1Legacy ? ["ftb", "ftbStatus"] : ["ftbStatus", "ftb"]
        registerExpectation(for: expected, label: "FTB")
    }

    func setTBar(_ position: Int, force: Bool = false) {
        guard ensureConnectedForAction() else {
            tBarDraft = nil
            return
        }
        let clamped = max(0, min(100, position))
        tBarDraft = clamped
        if force {
            send(id: "tBar", value: [.int(clamped)])
            tBarDraftClearTask?.cancel()
            tBarDraftClearTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(700))
                guard let self, !Task.isCancelled else { return }
                self.tBarDraft = nil
            }
        } else {
            sendThrottled(id: "tBar", key: "tBar", value: [.int(clamped)], interval: 0.04)
        }
    }

    func setTransitionStyle(_ style: String) {
        guard ensureConnectedForAction() else { return }
        let normalized = style.uppercased()
        let changed = (transitionStyle != normalized)

        if capabilities.dialect == .v1Legacy {
            let code: Int
            switch normalized {
            case "DIP": code = 1
            case "WIPE": code = 2
            default: code = 0
            }
            send(id: "transitionIndex", value: [.int(code)])
            if changed {
                registerExpectation(for: ["transitionIndex"], label: normalized)
            }
            return
        }

        // OSEE GSP v2 使用 TitleCase ("Mix" / "Dip" / "Wipe")
        let protocolStyle: String
        switch normalized {
        case "DIP": protocolStyle = "Dip"
        case "WIPE": protocolStyle = "Wipe"
        default: protocolStyle = "Mix"
        }
        send(id: "transitionStyle", value: [.string(protocolStyle)])
        if changed {
            registerExpectation(for: ["transitionStyle"], label: normalized)
        }
    }

    func setTransitionRate(_ rate: Double) {
        guard ensureConnectedForAction() else { return }

        if capabilities.dialect == .v1Legacy {
            let clamped = max(0.5, min(8.0, (rate * 2).rounded() / 2))
            let styleIdx: Int
            switch transitionStyle {
            case "DIP": styleIdx = 1
            case "WIPE": styleIdx = 2
            default: styleIdx = 0
            }
            send(id: "transitionRate", value: [.int(styleIdx), .double(clamped)])
            if abs(transitionRateValue - clamped) > 0.01 {
                registerExpectation(for: ["transitionRate"], label: "Transition Rate")
            }
            return
        }

        let actionId: String
        switch transitionStyle {
        case "DIP": actionId = "transitionDipRate"
        case "WIPE": actionId = "transitionWipeRate"
        default: actionId = "transitionMixRate"
        }

        if transitionRateUsesFrames {
            let frames = max(5, min(60, Int(rate.rounded())))
            send(id: actionId, value: [.int(frames)])
            if Int(transitionRateValue.rounded()) != frames {
                registerExpectation(for: [actionId], label: "Transition Rate")
            }
        } else {
            let secs = max(0.5, min(8.0, (rate * 2).rounded() / 2))
            send(id: actionId, value: [.double(secs)])
            if abs(transitionRateValue - secs) > 0.01 {
                registerExpectation(for: [actionId], label: "Transition Rate")
            }
        }
    }

    func setTransitionRate(_ rate: Int) {
        setTransitionRate(Double(rate))
    }

    func toggleUSK(_ index: Int) {
        guard ensureConnectedForAction() else { return }
        guard index >= 0 && index < capabilities.keyCount else {
            reportUnsupported("KEY \(index + 1)")
            return
        }
        let next = !(uskOnAir[index] ?? false)
        if capabilities.dialect == .v1Legacy {
            send(id: "keyOnAir", value: [.int(next ? 1 : 0)])
        } else {
            send(id: "keyOnAir", value: [.int(index), .int(next ? 1 : 0)])
        }
        registerExpectation(for: ["keyOnAir"], label: "KEY \(index + 1)")
    }

    func setUSKType(_ index: Int, type: String) {
        guard ensureConnectedForAction() else { return }
        guard index >= 0 && index < capabilities.keyCount else {
            reportUnsupported("KEY \(index + 1)")
            return
        }
        let normalized = Self.normalizeKeyType(type)
        let changed = (uskType[index] != normalized)

        if capabilities.dialect == .v1Legacy {
            let code: Int
            switch normalized {
            case "Chroma": code = 1
            case "Pattern": code = 2
            case "PIP": code = 3
            default: code = 0
            }
            send(id: "upStreamKeyType", value: [.int(code)])
            if changed {
                registerExpectation(for: ["upStreamKeyType"], label: "KEY \(index + 1) Type")
            }
        } else {
            send(id: "keyType", value: [.int(index), .string(normalized)])
            if changed {
                registerExpectation(for: ["keyType"], label: "KEY \(index + 1) Type")
            }
        }
    }

    func toggleDSK(_ index: Int) {
        guard ensureConnectedForAction() else { return }
        guard index >= 0 && index < capabilities.dskCount else {
            reportUnsupported("DSK \(index + 1)")
            return
        }
        let next = !(dskOnAir[index] ?? false)
        if capabilities.dialect == .v1Legacy {
            send(id: "dskOnAir", value: [.int(next ? 1 : 0)])
        } else {
            send(id: "dskOnAir", value: [.int(index), .int(next ? 1 : 0)])
        }
        registerExpectation(for: ["dskOnAir"], label: "DSK \(index + 1)")
    }

    func cycleAudioEnable(channel: Int) {
        guard ensureConnectedForAction() else { return }
        guard capabilities.audioMixSources.contains(channel) else {
            reportUnsupported("Audio \(label(forAudioSource: channel))")
            return
        }
        let current = audioEnable[channel] ?? 1
        let isMic = GSPSourceCatalog.isMicSource(channel, dialect: capabilities.dialect)
        let next: Int
        if isMic {
            // 類比 Mic 通道通常不支援 AFV，於 OFF <-> ON 間切換
            next = (current == 0) ? 1 : 0
        } else {
            next = (current + 1) % 3 // 0=OFF -> 1=ON -> 2=AFV
        }

        let cmdId = capabilities.dialect == .v1Legacy ? "audioEnable" : "audioMixerEnable"
        send(id: cmdId, value: [.int(channel), .int(next)])
        registerExpectation(for: [cmdId], label: label(forAudioSource: channel))
    }

    func setAudioFader(channel: Int, db: Double, force: Bool = false) {
        guard ensureConnectedForAction() else {
            audioFaderDraft.removeValue(forKey: channel)
            return
        }
        guard capabilities.audioMixSources.contains(channel) else {
            audioFaderDraft.removeValue(forKey: channel)
            reportUnsupported("Audio \(label(forAudioSource: channel))")
            return
        }

        let clamped = max(-75.0, min(10.0, db))
        let rounded = (clamped * 10).rounded() / 10
        audioFaderDraft[channel] = rounded

        let cmdId = capabilities.dialect == .v1Legacy ? "audioFader" : "audioMixerFader"
        if force {
            send(id: cmdId, value: [.int(channel), .double(rounded)])
            audioDraftClearTasks[channel]?.cancel()
            audioDraftClearTasks[channel] = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(650))
                guard let self, !Task.isCancelled else { return }
                self.audioFaderDraft.removeValue(forKey: channel)
            }
        } else {
            sendThrottled(id: cmdId, key: "audio_\(channel)", value: [.int(channel), .double(rounded)], interval: 0.05)
        }
    }

    func toggleRecording(iso: Bool = false) {
        guard ensureConnectedForAction() else { return }
        if iso && !capabilities.supportsISORecord {
            reportUnsupported(L10n.t("media.isoRec", resolvedLanguage))
            return
        }

        if capabilities.dialect == .v1Legacy {
            let next = isRecording ? 0 : 1
            send(id: "record", value: [.int(next)])
            registerExpectation(for: ["record"], label: "Record")
            return
        }

        if isRecording {
            send(id: "recordStop")
            registerExpectation(for: ["recordStatus"], label: L10n.t("media.stopRec", resolvedLanguage))
        } else {
            send(id: "recordStart", value: [.int(iso ? 1 : 0)])
            registerExpectation(
                for: ["recordStatus", "ISORecordStartError"],
                label: iso ? L10n.t("media.isoRec", resolvedLanguage) : L10n.t("media.startPgmRec", resolvedLanguage)
            )
        }
    }

    func toggleLive() {
        guard ensureConnectedForAction() else { return }
        let next = (liveStatus == 0) ? 1 : 0
        send(id: "live", value: [.int(next)])
        registerExpectation(for: ["live", "liveStreamOutputStatus"], label: "LIVE", timeoutMs: 2500)
    }

    func setMultiViewLayout(_ layout: Int) {
        guard ensureConnectedForAction() else { return }
        let changed = (multiViewLayout != layout)
        let cmdId = capabilities.dialect == .v1Legacy ? "mvLayout" : "multiViewLayout"
        send(id: cmdId, value: [.int(layout)])
        if changed {
            registerExpectation(for: [cmdId], label: "Multiview Layout")
        }
    }

    func setOutSource(outputId: Int, sourceId: Int) {
        guard ensureConnectedForAction() else { return }
        guard capabilities.videoOutSources.contains(outputId) else {
            reportUnsupported(outputTitle(for: outputId))
            return
        }
        let changed = (outSource[outputId] != sourceId)
        send(id: "outSource", value: [.int(outputId), .int(sourceId)])
        if changed {
            registerExpectation(for: ["outSource"], label: outputTitle(for: outputId))
        }
    }

    /// Quick trigger M1..M4 (1-based UI slot -> 0-based OSEE protocol index)
    func runMacro(slot: Int) {
        guard ensureConnectedForAction() else { return }
        let idx = max(0, slot - 1)
        if capabilities.dialect == .v1Legacy {
            send(id: "macroRun", value: [.int(1), .int(idx)])
        } else {
            send(id: "macroRunStart", value: [.int(idx)])
        }
    }

    /// 保留舊介面相容性（預設對映至 protocol index）
    func runMacro(_ index: Int) {
        runMacro(slot: index)
    }

    // MARK: - 接收主機推播更新狀態

    func applyIncoming(_ cmd: GSPCommand) {
        let values = cmd.value ?? []
        let valStr = values.map(\.description).joined(separator: ", ")
        appendLog("RX", "\(cmd.type) \(cmd.id) [\(valStr)]")
        resolveExpectations(for: cmd.id)

        switch cmd.id {
        case "deviceName":
            if let name = values.first?.stringValue, !name.isEmpty {
                deviceName = name
                if !didReceiveDeviceType, detectedModelKind == nil, let inferred = OseeModelKind.infer(fromDeviceName: name) {
                    detectedModelKind = inferred
                }
            }
        case "version":
            if let ver = values.first?.stringValue, !ver.isEmpty {
                firmwareVersion = ver
            }
        case "buildInfo":
            if let info = values.first?.stringValue {
                deviceBuildInfo = info
            }
        case "deviceId":
            if let devId = values.first?.stringValue {
                deviceHardwareId = devId
            }
        case "deviceType":
            if let code = values.first?.intValue {
                didReceiveDeviceType = true
                detectedDialect = .v2
                detectedModelKind = OseeModelKind(deviceTypeCode: code)
            }
        case "inputList":
            let list = Self.parseIntList(values)
            if !list.isEmpty {
                didReceiveV2CoreReply = true
                reportedInputSources = list
            }
        case "audioMixerInputSourceList":
            let list = Self.parseIntList(values)
            if !list.isEmpty {
                didReceiveV2CoreReply = true
                reportedAudioMixSources = list
            }
        case "outSourceList":
            let list = Self.parseIntList(values)
            if !list.isEmpty {
                didReceiveV2CoreReply = true
                reportedVideoOutSources = list
            }
        case "outSourceRange":
            let list = Self.parseIntList(values)
            if list.count >= 2 {
                let outId = list[0]
                let sources = Array(list.dropFirst())
                reportedOutSourceRanges[outId] = sources
            }
        case "keyCount":
            if let c = values.first?.intValue, c >= 0 {
                didReceiveV2CoreReply = true
                reportedKeyCount = c
                if !didReceiveDeviceType && c >= 2 && detectedModelKind == nil {
                    detectedModelKind = .duet8ISO
                }
            }
        case "dskCount":
            if let c = values.first?.intValue, c >= 0 {
                didReceiveV2CoreReply = true
                reportedDskCount = c
            }
        case "playCount":
            if let c = values.first?.intValue, c >= 0 {
                didReceiveV2CoreReply = true
                reportedPlayCount = c
            }
        case "multiSourceWindowCount":
            if let c = values.first?.intValue, c >= 0 {
                didReceiveV2CoreReply = true
                reportedMultiSourceWindowCount = c
            }
        case "recordISOChannelList":
            let list = Self.parseIntList(values)
            reportedRecordISOChannels = list
            if !list.isEmpty && !didReceiveDeviceType && detectedModelKind == nil {
                detectedModelKind = .duet8ISO
            }
        case "pgmIndex":
            if let v = values.first?.intValue { pgmIndex = v }
        case "pvwIndex":
            if let v = values.first?.intValue { pvwIndex = v }
        case "tBar":
            if let v = values.first?.intValue {
                tBar = max(0, min(100, v))
            }
        case "transitionStatus":
            if let v = values.first?.intValue { inTransition = (v == 1) }
        case "transitionStyle":
            if let s = values.first?.stringValue, !s.isEmpty {
                didReceiveV2CoreReply = true
                transitionStyle = s.uppercased()
            }
        case "transitionIndex":
            if let idx = values.first?.intValue {
                enterV1LegacyDialectIfNeeded()
                switch idx {
                case 1: transitionStyle = "DIP"
                case 2: transitionStyle = "WIPE"
                default: transitionStyle = "MIX"
                }
            }
        case "transitionMixRate":
            if let v = values.first?.doubleValue, v > 0 {
                didReceiveV2CoreReply = true
                if v > 8.0 { transitionRateUsesFrames = true }
                transitionRates["MIX"] = v
            }
        case "transitionDipRate":
            if let v = values.first?.doubleValue, v > 0 {
                didReceiveV2CoreReply = true
                if v > 8.0 { transitionRateUsesFrames = true }
                transitionRates["DIP"] = v
            }
        case "transitionWipeRate":
            if let v = values.first?.doubleValue, v > 0 {
                didReceiveV2CoreReply = true
                if v > 8.0 { transitionRateUsesFrames = true }
                transitionRates["WIPE"] = v
            }
        case "transitionRate":
            if values.count >= 2, let styleIdx = values[0].intValue, let rateVal = values[1].doubleValue, rateVal > 0 {
                enterV1LegacyDialectIfNeeded()
                let key = styleIdx == 1 ? "DIP" : (styleIdx == 2 ? "WIPE" : "MIX")
                transitionRates[key] = rateVal
            }
        case "ftbStatus":
            if let v = values.first?.intValue {
                didReceiveFTBStatus = true
                ftbStatus = v
            }
        case "ftb":
            if let v = values.first?.intValue {
                enterV1LegacyDialectIfNeeded()
                didReceiveFTBStatus = true
                ftbStatus = v
            }
        case "recordStatus":
            if let v = values.first?.intValue {
                didReceiveV2CoreReply = true
                recordStatus = v
            }
        case "record":
            if let v = values.first?.intValue {
                enterV1LegacyDialectIfNeeded()
                recordStatus = (v != 0) ? 1 : 0
            }
        case "recordDuration":
            if let sec = values.first?.intValue {
                recordDurationSeconds = max(0, sec)
            }
        case "ISORecordStartError":
            if let errCode = values.first?.intValue, errCode == 0 {
                let msg = L10n.t("notice.storageMissing", resolvedLanguage)
                appendLog("SYS", "⚠️ \(msg)")
                showNotice(.error, msg)
            }
        case "live":
            if let v = values.first?.intValue {
                liveStatus = v
                if v == 2 {
                    showNotice(.warning, L10n.t("notice.liveAbnormal", resolvedLanguage))
                }
            }
        case "multiViewLayout":
            if let v = values.first?.intValue {
                didReceiveV2CoreReply = true
                multiViewLayout = v
            }
        case "mvLayout":
            if let v = values.first?.intValue {
                enterV1LegacyDialectIfNeeded()
                multiViewLayout = v
            }
        case "keyOnAir":
            if values.count >= 2, let idx = values[0].intValue, let en = values[1].intValue {
                uskOnAir[idx] = (en != 0)
            } else if values.count == 1, let en = values[0].intValue {
                enterV1LegacyDialectIfNeeded()
                uskOnAir[0] = (en != 0)
            }
        case "keyEnable":
            if values.count >= 2, let idx = values[0].intValue, let en = values[1].intValue {
                uskEnable[idx] = (en != 0)
            }
        case "keyType":
            if values.count >= 2, let idx = values[0].intValue, let t = values[1].stringValue {
                uskType[idx] = Self.normalizeKeyType(t)
            }
        case "upStreamKeyType":
            if let code = values.first?.intValue {
                enterV1LegacyDialectIfNeeded()
                let mapped: String
                switch code {
                case 1: mapped = "Chroma"
                case 2: mapped = "Pattern"
                case 3: mapped = "PIP"
                default: mapped = "Luma"
                }
                uskType[0] = mapped
            }
        case "dskOnAir":
            if values.count >= 2, let idx = values[0].intValue, let en = values[1].intValue {
                dskOnAir[idx] = (en != 0)
            } else if values.count == 1, let en = values[0].intValue {
                enterV1LegacyDialectIfNeeded()
                dskOnAir[0] = (en != 0)
            }
        case "dskEnable":
            if values.count >= 2, let idx = values[0].intValue, let en = values[1].intValue {
                dskEnable[idx] = (en != 0)
            }
        case "audioMixerEnable":
            if values.count >= 2, let ch = values[0].intValue, let en = values[1].intValue {
                didReceiveV2CoreReply = true
                audioEnable[ch] = en
            }
        case "audioEnable":
            if values.count >= 2, let ch = values[0].intValue, let en = values[1].intValue {
                enterV1LegacyDialectIfNeeded()
                audioEnable[ch] = en
            }
        case "audioMixerFader":
            if values.count >= 2, let ch = values[0].intValue, let db = values[1].doubleValue {
                audioFader[ch] = db
            }
        case "audioFader":
            if values.count >= 2, let ch = values[0].intValue, let db = values[1].doubleValue {
                enterV1LegacyDialectIfNeeded()
                audioFader[ch] = db
            }
        case "outSource":
            if values.count >= 2, let outId = values[0].intValue, let src = values[1].intValue {
                outSource[outId] = src
            }
        case "macroInfos":
            if values.count >= 2, let idx = values[0].intValue, let name = values[1].stringValue {
                macroNames[idx] = name
            }
        case "macroRunIndex":
            if values.count >= 2, let idx = values[0].intValue, let st = values[1].intValue {
                macroRunning[idx] = (st == 1)
            }
        case "macroRun":
            if values.count >= 2, let st = values[0].intValue, let idx = values[1].intValue {
                enterV1LegacyDialectIfNeeded()
                macroRunning[idx] = (st == 1)
            }
        default:
            break
        }
    }

    private static func parseIntList(_ values: [GSPValue]) -> [Int] {
        var result: [Int] = []
        for item in values {
            switch item {
            case .int(let i):
                result.append(i)
            case .double(let d):
                result.append(Int(d))
            case .string(let s):
                for part in s.split(separator: ",") {
                    if let parsed = Int(part.trimmingCharacters(in: .whitespaces)) {
                        result.append(parsed)
                    }
                }
            case .bool:
                break
            }
        }
        return result
    }

    private static func normalizeKeyType(_ raw: String) -> String {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "chroma": return "Chroma"
        case "pattern": return "Pattern"
        case "pip": return "PIP"
        default: return "Luma"
        }
    }

    private func appendLog(_ dir: String, _ msg: String) {
        let entry = LogEntry(
            timestamp: timeFormatter.string(from: Date()),
            direction: dir,
            message: msg
        )
        logs.insert(entry, at: 0)
        if logs.count > 60 {
            logs.removeLast(logs.count - 60)
        }
    }
}
