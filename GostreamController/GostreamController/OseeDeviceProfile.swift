import Foundation

/// OSEE GoStream 產品型號識別（對齊 bitfocus/companion-module-osee-gostream-series v2.0.0）
nonisolated enum OseeModelKind: String, CaseIterable, Identifiable, Sendable, Codable {
    case auto = "auto"
    case duet8ISO = "duet_8iso"
    case duetSDI = "duet_sdi"
    case deck = "deck"
    case deckFans = "deck_fans"
    case deckPlus = "deck_plus"
    case generic = "generic"

    var id: String { rawValue }

    /// 供 SYSTEM 設定選單顯示的可選清單（排除內部 generic，保留 Auto 與各機型）
    static var selectableCases: [OseeModelKind] {
        [.auto, .duet8ISO, .duetSDI, .deck, .deckFans, .deckPlus]
    }

    /// 依據 GSP v2 `deviceType` 數值解析型號
    /// 注意：官方 enums/index.ts 定義 Duet_8ISO = 0x10 (16)，device_cmd.ts 使用 case 10，故兩者皆相容識別
    init(deviceTypeCode: Int) {
        switch deviceTypeCode {
        case 0:
            self = .deck
        case 1:
            self = .duetSDI
        case 2:
            self = .deckFans
        case 3:
            self = .deckPlus
        case 10, 0x10:
            self = .duet8ISO
        default:
            self = .generic
        }
    }

    /// 當裝置未回報 deviceType 時，從 deviceName 推測型號
    static func infer(fromDeviceName name: String) -> OseeModelKind? {
        let lower = name.lowercased()
        if lower.contains("8 iso") || lower.contains("8iso") || lower.contains("duet 8") || lower.contains("duet_8") {
            return .duet8ISO
        }
        if lower.contains("duet") {
            return .duetSDI
        }
        if lower.contains("plus") {
            return .deckPlus
        }
        if lower.contains("fan") {
            return .deckFans
        }
        if lower.contains("deck") {
            return .deck
        }
        if lower.contains("gostream") || lower.contains("omni") {
            return .generic
        }
        return nil
    }

    var displayName: String {
        switch self {
        case .auto: return "Auto Detect"
        case .duet8ISO: return "GoStream Duet 8 ISO"
        case .duetSDI: return "GoStream Duet"
        case .deck: return "GoStream Deck"
        case .deckFans: return "GoStream Deck FANS"
        case .deckPlus: return "GoStream Deck PLUS"
        case .generic: return "OSEE GoStream"
        }
    }

    var shortBadge: String {
        switch self {
        case .auto: return "Auto"
        case .duet8ISO: return "Duet 8 ISO"
        case .duetSDI: return "Duet"
        case .deck: return "Deck"
        case .deckFans: return "Deck FANS"
        case .deckPlus: return "Deck PLUS"
        case .generic: return "GoStream"
        }
    }

    func localizedOptionLabel(in lang: ResolvedLanguage) -> String {
        if self == .auto {
            return L10n.t("model.autoDetect", lang)
        }
        return displayName
    }

    /// 預設視訊輸入列表（當裝置尚未回傳 inputList 或模擬器未實作 inputList 時使用）
    var defaultInputSources: [Int] {
        switch self {
        case .duet8ISO, .generic, .auto:
            // 完整保留原 Duet 8 ISO / mock_duet8iso.py 的 1...8 頻道定義
            return Array(1...8)
        case .deck, .duetSDI, .deckFans, .deckPlus:
            // 4 路物理輸入 + AUX + MultiSource + Still 1/2
            return [1, 2, 3, 4, 4001, 5001, 3010, 3020]
        }
    }

    /// 預設音訊混音輸入列表（當裝置尚未回傳 audioMixerInputSourceList 時使用）
    var defaultAudioSources: [Int] {
        switch self {
        case .duet8ISO, .generic, .auto:
            // 完整保留原 Duet 8 ISO / mock_duet8iso.py 的 1...8 音軌
            return Array(1...8)
        case .deck, .duetSDI, .deckFans, .deckPlus:
            return [1301, 1302, 1, 2, 3, 4, 4001]
        }
    }

    /// 預設視訊輸出端口（當裝置未回傳 outSourceList 時使用）
    var defaultVideoOutSources: [Int] {
        switch self {
        case .duet8ISO, .generic, .auto:
            return [21001, 21002, 20001]
        case .duetSDI:
            return [20001, 21001, 21002, 22001]
        case .deck, .deckFans, .deckPlus:
            return [21001, 21002, 22001]
        }
    }

    var defaultKeyCount: Int {
        switch self {
        case .duet8ISO, .generic, .auto: return 2
        case .deck, .duetSDI, .deckFans, .deckPlus: return 1
        }
    }

    var defaultDskCount: Int {
        switch self {
        case .duet8ISO, .generic, .auto: return 2
        case .deck, .duetSDI, .deckFans, .deckPlus: return 1
        }
    }

    var defaultPlayCount: Int {
        switch self {
        case .duet8ISO: return 2
        case .deck, .duetSDI, .deckFans, .deckPlus, .generic, .auto: return 1
        }
    }

    var defaultSupportsISORecord: Bool {
        self == .duet8ISO
    }

    var defaultSupportsSDIOut: Bool {
        switch self {
        case .duet8ISO, .duetSDI, .generic, .auto: return true
        case .deck, .deckFans, .deckPlus: return false
        }
    }
}

/// 通訊協定世代：GSP v2（Deck/Duet >= 2.3.0, Duet 8 ISO >= 2.1.0）與舊版 v1.x（< 2.3.0）
nonisolated enum GSPProtocolDialect: String, Sendable {
    case v2 = "GSP v2"
    case v1Legacy = "GSP v1"
}

/// OSEE GSP sourceID 對照表與標籤工具（依據 companion-module-osee-gostream-series enums）
nonisolated enum GSPSourceCatalog {
    // 常見 GSP v2 sourceID
    static let black = 0
    static let colorBar = 1000
    static let mic1 = 1301
    static let mic2 = 1302
    static let color1 = 2001
    static let color2 = 2002
    static let headphone = 2301
    static let mp1 = 3010
    static let mp1Key = 3011
    static let mp2 = 3020
    static let mp2Key = 3021
    static let aux1 = 4001
    static let aux2 = 4002
    static let aux3 = 4003
    static let aux4 = 4004
    static let multiSource = 5001
    static let multiview = 9001
    static let pgm = 10010
    static let pvw = 10011
    static let sdiOut = 20001
    static let hdmiOut1 = 21001
    static let hdmiOut2 = 21002
    static let usbOut = 22001
    static let streamOut = 25001

    static func isPhysicalChannel(_ sourceId: Int, dialect: GSPProtocolDialect) -> Bool {
        switch dialect {
        case .v2:
            return (1...8).contains(sourceId)
        case .v1Legacy:
            return (0...3).contains(sourceId)
        }
    }

    static func isMicSource(_ sourceId: Int, dialect: GSPProtocolDialect) -> Bool {
        switch dialect {
        case .v2:
            return sourceId == mic1 || sourceId == mic2
        case .v1Legacy:
            return sourceId == 0 || sourceId == 1
        }
    }

    static func audioShortBadge(for sourceId: Int, dialect: GSPProtocolDialect) -> String {
        if dialect == .v1Legacy {
            switch sourceId {
            case 0: return "M1"
            case 1: return "M2"
            case 2...5: return "IN\(sourceId - 1)"
            case 6: return "AX"
            default: return "\(sourceId)"
            }
        }
        switch sourceId {
        case mic1: return "M1"
        case mic2: return "M2"
        case pgm: return "PGM"
        default: return shortBadge(for: sourceId, dialect: dialect)
        }
    }

    static func shortBadge(for sourceId: Int, dialect: GSPProtocolDialect) -> String {
        if dialect == .v1Legacy {
            switch sourceId {
            case 0...3: return "\(sourceId + 1)"
            case 4: return "AX"
            case 5: return "SS"
            case 6: return "S1"
            case 7: return "S2"
            default: return "\(sourceId)"
            }
        }

        switch sourceId {
        case 1...8: return "\(sourceId)"
        case aux1...aux4: return "A\(sourceId - 4000)"
        case mp1: return "S1"
        case mp2: return "S2"
        case multiSource: return "SS"
        case color1: return "C1"
        case color2: return "C2"
        case colorBar: return "CB"
        case black: return "BK"
        case pgm: return "PGM"
        case pvw: return "PVW"
        case multiview: return "MV"
        default: return "\(sourceId)"
        }
    }

    static func defaultShortName(for sourceId: Int, dialect: GSPProtocolDialect) -> String {
        if dialect == .v1Legacy {
            switch sourceId {
            case 0...3: return "IN \(sourceId + 1)"
            case 4: return "AUX"
            case 5: return "S/SRC"
            case 6: return "STL 1"
            case 7: return "STL 2"
            default: return "SRC \(sourceId)"
            }
        }

        switch sourceId {
        case black: return "BLK"
        case 1...8: return "IN \(sourceId)"
        case colorBar: return "BAR"
        case mic1: return "MIC 1"
        case mic2: return "MIC 2"
        case color1: return "COL 1"
        case color2: return "COL 2"
        case headphone: return "HP"
        case mp1: return "STL 1"
        case mp1Key: return "STL 1K"
        case mp2: return "STL 2"
        case mp2Key: return "STL 2K"
        case aux1...aux4: return "AUX \(sourceId - 4000)"
        case multiSource: return "S/SRC"
        case multiview: return "MV"
        case pgm: return "PGM"
        case pvw: return "PVW"
        case sdiOut: return "SDI"
        case hdmiOut1: return "HDMI 1"
        case hdmiOut2: return "HDMI 2"
        case usbOut: return "UVC"
        case streamOut: return "STREAM"
        default: return "SRC \(sourceId)"
        }
    }

    static func inputLabel(
        for sourceId: Int,
        channelNames: [String],
        customSourceLabels: [Int: String],
        dialect: GSPProtocolDialect
    ) -> String {
        if let custom = customSourceLabels[sourceId], !custom.isEmpty {
            return custom
        }
        if dialect == .v2, (1...8).contains(sourceId), channelNames.indices.contains(sourceId - 1) {
            return channelNames[sourceId - 1]
        }
        if dialect == .v1Legacy, (0...3).contains(sourceId), channelNames.indices.contains(sourceId) {
            return channelNames[sourceId]
        }
        return defaultShortName(for: sourceId, dialect: dialect)
    }

    static func audioLabel(
        for sourceId: Int,
        channelNames: [String],
        customSourceLabels: [Int: String],
        dialect: GSPProtocolDialect
    ) -> String {
        if dialect == .v1Legacy {
            switch sourceId {
            case 0: return "MIC 1"
            case 1: return "MIC 2"
            case 2...5:
                let chIdx = sourceId - 2
                return channelNames.indices.contains(chIdx) ? channelNames[chIdx] : "IN \(chIdx + 1)"
            case 6: return "AUX"
            default: return "CH \(sourceId)"
            }
        }
        if sourceId == mic1 { return "MIC 1" }
        if sourceId == mic2 { return "MIC 2" }
        if sourceId == pgm { return "PGM" }
        return inputLabel(
            for: sourceId,
            channelNames: channelNames,
            customSourceLabels: customSourceLabels,
            dialect: dialect
        )
    }

    static func outputTitle(for outputId: Int, dialect: GSPProtocolDialect) -> String {
        if dialect == .v1Legacy {
            switch outputId {
            case 0: return "HDMI Out 1"
            case 1: return "HDMI Out 2"
            case 2: return "USB / UVC"
            default: return "Out \(outputId)"
            }
        }
        switch outputId {
        case sdiOut: return "SDI Out"
        case hdmiOut1: return "HDMI Out 1"
        case hdmiOut2: return "HDMI Out 2"
        case usbOut: return "USB / UVC"
        case streamOut: return "Stream Out"
        default: return "Out \(outputId)"
        }
    }

    static func outputSourceLabel(
        for sourceId: Int,
        channelNames: [String],
        dialect: GSPProtocolDialect
    ) -> String {
        if dialect == .v1Legacy {
            switch sourceId {
            case 0...3:
                return channelNames.indices.contains(sourceId) ? channelNames[sourceId] : "IN \(sourceId + 1)"
            case 4: return "AUX"
            case 5: return "PGM"
            case 6: return "PVW"
            case 7: return "Multiview"
            default: return "SRC \(sourceId)"
            }
        }
        switch sourceId {
        case pgm: return "PGM"
        case pvw: return "PVW"
        case multiview: return "Multiview"
        case multiSource: return "MultiSource"
        case aux1...aux4: return "AUX \(sourceId - 4000)"
        case mp1: return "Still 1"
        case mp2: return "Still 2"
        case 1...8: return "IN \(sourceId)"
        default: return defaultShortName(for: sourceId, dialect: dialect)
        }
    }

    static func defaultOutSourceOptions(
        for dialect: GSPProtocolDialect,
        inputSources: [Int]
    ) -> [Int] {
        if dialect == .v1Legacy {
            return [5, 6, 7, 0, 1, 2, 3, 4]
        }
        var base = [pgm, pvw, multiview, multiSource]
        let extraInputs = inputSources.filter { !base.contains($0) && $0 != black }
        base.append(contentsOf: extraInputs)
        return base
    }
}

/// 裝置實際支援能力快照（結合機型預設與連線後從裝置動態查詢的能力）
nonisolated struct OseeDeviceCapabilities: Equatable, Sendable {
    var modelKind: OseeModelKind
    var dialect: GSPProtocolDialect
    var inputSources: [Int]
    var audioMixSources: [Int]
    var videoOutSources: [Int]
    var outSourceRanges: [Int: [Int]]
    var keyCount: Int
    var dskCount: Int
    var playCount: Int
    var multiSourceWindowCount: Int
    var supportsISORecord: Bool
    var supportsFTB: Bool
    var supportsSDIOut: Bool

    static let defaultDuet8ISO = OseeDeviceCapabilities(
        modelKind: .duet8ISO,
        dialect: .v2,
        inputSources: Array(1...8),
        audioMixSources: Array(1...8),
        videoOutSources: [21001, 21002, 20001],
        outSourceRanges: [:],
        keyCount: 2,
        dskCount: 2,
        playCount: 2,
        multiSourceWindowCount: 4,
        supportsISORecord: true,
        supportsFTB: true,
        supportsSDIOut: true
    )

    func capabilitySummary(in lang: ResolvedLanguage) -> String {
        let isoPart = supportsISORecord ? "ISO ✓" : "ISO ✕"
        let sdiPart = supportsSDIOut ? "SDI ✓" : "SDI ✕"
        let ftbPart = supportsFTB ? "FTB ✓" : "FTB ?"
        switch lang {
        case .zhHant:
            return "輸入 \(inputSources.count) · 音軌 \(audioMixSources.count) · USK \(keyCount) · DSK \(dskCount) · 輸出 \(videoOutSources.count) · \(sdiPart) · \(isoPart) · \(ftbPart)"
        case .en:
            return "In \(inputSources.count) · Audio \(audioMixSources.count) · USK \(keyCount) · DSK \(dskCount) · Out \(videoOutSources.count) · \(sdiPart) · \(isoPart) · \(ftbPart)"
        case .ja:
            return "入力 \(inputSources.count) · 音声 \(audioMixSources.count) · USK \(keyCount) · DSK \(dskCount) · 出力 \(videoOutSources.count) · \(sdiPart) · \(isoPart) · \(ftbPart)"
        }
    }
}
