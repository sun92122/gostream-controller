import Foundation
import Observation
import UIKit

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

/// 單一狀態真相來源：負責與 Duet 8 ISO 同步所有切換、音訊、Keyer 與輸出設定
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
    var deviceName: String = "GoStream Duet 8 ISO"
    var firmwareVersion: String = "-"

    // 主導播切換狀態
    var pgmIndex: Int = 1
    var pvwIndex: Int = 2
    var tBar: Int = 0 // 0...100
    var transitionStyle: String = "MIX" // MIX | DIP | WIPE
    var transitionRate: Int = 10
    var ftbStatus: Int = 0 // 0=Off, 1=In Transition, 2=On (Black / Flashing)

    // Keyer (USK 1..2, DSK 1..2)
    var uskOnAir: [Int: Bool] = [0: false, 1: false]
    var uskType: [Int: String] = [0: "Luma", 1: "Chroma"]
    var dskOnAir: [Int: Bool] = [0: false, 1: false]
    var dskEnable: [Int: Bool] = [0: false, 1: false]

    // 音訊混音 (Ch 1..8)
    // enable: 0=Off, 1=On, 2=AFV
    var audioEnable: [Int: Int] = Dictionary(uniqueKeysWithValues: (1...8).map { ($0, 1) })
    var audioFader: [Int: Double] = Dictionary(uniqueKeysWithValues: (1...8).map { ($0, 0.0) })

    // 錄影、串流與輸出
    var isRecording: Bool = false
    var isLive: Bool = false
    var multiViewLayout: Int = 0
    // Output IDs: 20001=SDI Out, 21001=HDMI Out 1, 21002=HDMI Out 2
    var outSource: [Int: Int] = [20001: 10010, 21001: 10010, 21002: 9001]

    // 介面與安全偏好
    var recentHosts: [String] {
        didSet { UserDefaults.standard.set(recentHosts, forKey: "gsp_recent_hosts") }
    }
    var channelNames: [String] {
        didSet { UserDefaults.standard.set(channelNames, forKey: "gsp_channel_names") }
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
            UIApplication.shared.isIdleTimerDisabled = keepScreenAwake
        }
    }

    // 區域網路裝置探索器與彈窗控制（啟動時自動彈出掃描）
    let scanner = GSPDiscoveryScanner()
    var showDiscoverySheet: Bool = false

    func openDiscoveryAndScan() {
        showDiscoverySheet = true
        scanner.startScan(port: port)
    }

    // 封包即時日誌
    var logs: [LogEntry] = []

    private let client = GSPClient()
    private var reconnectTask: Task<Void, Never>?
    private var lastThrottleSent: [String: Date] = [:]
    private let timeFormatter: DateFormatter = {
        let df = DateFormatter()
        df.dateFormat = "HH:mm:ss.S"
        return df
    }()

    init() {
        self.host = UserDefaults.standard.string(forKey: "gsp_host") ?? "127.0.0.1"
        let savedPort = UserDefaults.standard.integer(forKey: "gsp_port")
        self.port = savedPort > 0 ? savedPort : 19010
        self.recentHosts = UserDefaults.standard.stringArray(forKey: "gsp_recent_hosts") ?? []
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

        UIApplication.shared.isIdleTimerDisabled = true
        wireClientCallbacks()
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
                    self.syncAllState()
                case .failed:
                    self.scheduleAutoReconnectIfNeeded()
                case .disconnected:
                    break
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
                self?.appendLog("SYS", "⚠️ \(message)")
            }
        }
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

    func connectTo(host newHost: String, port newPort: Int? = nil) {
        self.host = newHost.trimmingCharacters(in: .whitespacesAndNewlines)
        if let newPort { self.port = newPort }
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

    // MARK: - 指令傳送（含 200ms 相依延遲佇列與滑桿節流）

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

    func syncAllState() {
        let getIds = [
            "deviceName", "version", "pgmIndex", "pvwIndex", "tBar",
            "transitionStyle", "transitionMixRate", "ftbStatus",
            "recordStatus", "live", "multiViewLayout"
        ]
        for id in getIds {
            send(id: id, type: "get")
        }
        for idx in 0..<2 {
            send(id: "keyOnAir", type: "get", value: [.int(idx)])
            send(id: "dskOnAir", type: "get", value: [.int(idx)])
        }
        for ch in 1...8 {
            send(id: "audioMixerEnable", type: "get", value: [.int(ch)])
            send(id: "audioMixerFader", type: "get", value: [.int(ch)])
        }
    }

    // MARK: - 導播機操作動作

    func selectPGM(_ channel: Int) {
        send(id: "pgmIndex", value: [.int(channel)])
    }

    func selectPVW(_ channel: Int) {
        send(id: "pvwIndex", value: [.int(channel)])
    }

    func cut() {
        send(id: "cutTransition")
    }

    func autoTransition() {
        send(id: "autoTransition")
    }

    func toggleFTB() {
        // Issue #190：FTB 指令為 Toggle，狀態由主機推播 0/1/2 驅動
        send(id: "ftb")
    }

    func setTBar(_ position: Int, force: Bool = false) {
        let clamped = max(0, min(100, position))
        tBar = clamped
        if force {
            send(id: "tBar", value: [.int(clamped)])
        } else {
            sendThrottled(id: "tBar", key: "tBar", value: [.int(clamped)], interval: 0.04)
        }
    }

    func setTransitionStyle(_ style: String) {
        send(id: "transitionStyle", value: [.string(style)])
    }

    func setTransitionRate(_ rate: Int) {
        transitionRate = rate
        let actionId: String
        switch transitionStyle {
        case "DIP": actionId = "transitionDipRate"
        case "WIPE": actionId = "transitionWipeRate"
        default: actionId = "transitionMixRate"
        }
        send(id: actionId, value: [.int(rate)])
    }

    func toggleUSK(_ index: Int) {
        let next = !(uskOnAir[index] ?? false)
        send(id: "keyOnAir", value: [.int(index), .int(next ? 1 : 0)])
    }

    func setUSKType(_ index: Int, type: String) {
        uskType[index] = type
        send(id: "keyType", value: [.int(index), .string(type)])
    }

    func toggleDSK(_ index: Int) {
        let next = !(dskOnAir[index] ?? false)
        send(id: "dskOnAir", value: [.int(index), .int(next ? 1 : 0)])
    }

    func cycleAudioEnable(channel: Int) {
        let current = audioEnable[channel] ?? 1
        let next = (current + 1) % 3 // 0=OFF -> 1=ON -> 2=AFV
        audioEnable[channel] = next
        send(id: "audioMixerEnable", value: [.int(channel), .int(next)])
    }

    func setAudioFader(channel: Int, db: Double, force: Bool = false) {
        audioFader[channel] = db
        let rounded = (db * 10).rounded() / 10
        if force {
            send(id: "audioMixerFader", value: [.int(channel), .double(rounded)])
        } else {
            sendThrottled(id: "audioMixerFader", key: "audio_\(channel)", value: [.int(channel), .double(rounded)], interval: 0.05)
        }
    }

    func toggleRecording(iso: Bool = false) {
        if isRecording {
            send(id: "recordStop")
        } else {
            send(id: "recordStart", value: [.int(iso ? 1 : 0)])
        }
    }

    func toggleLive() {
        send(id: "live", value: [.int(isLive ? 0 : 1)])
    }

    func setMultiViewLayout(_ layout: Int) {
        send(id: "multiViewLayout", value: [.int(layout)])
    }

    func setOutSource(outputId: Int, sourceId: Int) {
        outSource[outputId] = sourceId
        send(id: "outSource", value: [.int(outputId), .int(sourceId)])
    }

    func runMacro(_ index: Int) {
        send(id: "macroRunStart", value: [.int(index)])
    }

    // MARK: - 接收主機推播更新狀態

    private func applyIncoming(_ cmd: GSPCommand) {
        let values = cmd.value ?? []
        let valStr = values.map(\.description).joined(separator: ", ")
        appendLog("RX", "\(cmd.type) \(cmd.id) [\(valStr)]")

        switch cmd.id {
        case "deviceName":
            if let name = values.first?.stringValue { deviceName = name }
        case "version":
            if let ver = values.first?.stringValue { firmwareVersion = ver }
        case "pgmIndex":
            if let v = values.first?.intValue { pgmIndex = v }
        case "pvwIndex":
            if let v = values.first?.intValue { pvwIndex = v }
        case "tBar":
            if let v = values.first?.intValue { tBar = v }
        case "transitionStyle":
            if let s = values.first?.stringValue { transitionStyle = s.uppercased() }
        case "transitionMixRate", "transitionDipRate", "transitionWipeRate":
            if let v = values.first?.intValue { transitionRate = v }
        case "ftbStatus":
            if let v = values.first?.intValue { ftbStatus = v }
        case "recordStatus":
            if let v = values.first?.intValue { isRecording = (v != 0) }
        case "live":
            if let v = values.first?.intValue { isLive = (v != 0) }
        case "multiViewLayout":
            if let v = values.first?.intValue { multiViewLayout = v }
        case "keyOnAir":
            if values.count >= 2, let idx = values[0].intValue, let en = values[1].intValue {
                uskOnAir[idx] = (en != 0)
            }
        case "keyType":
            if values.count >= 2, let idx = values[0].intValue, let t = values[1].stringValue {
                uskType[idx] = t
            }
        case "dskOnAir":
            if values.count >= 2, let idx = values[0].intValue, let en = values[1].intValue {
                dskOnAir[idx] = (en != 0)
            }
        case "audioMixerEnable":
            if values.count >= 2, let ch = values[0].intValue, let en = values[1].intValue {
                audioEnable[ch] = en
            }
        case "audioMixerFader":
            if values.count >= 2, let ch = values[0].intValue, let db = values[1].doubleValue {
                audioFader[ch] = db
            }
        case "outSource":
            if values.count >= 2, let outId = values[0].intValue, let src = values[1].intValue {
                outSource[outId] = src
            }
        default:
            break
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
