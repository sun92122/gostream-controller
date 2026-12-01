import CoreGraphics
import Foundation
import SwiftUI
import UIKit

nonisolated struct CompanionCoord: Hashable, Identifiable, Sendable {
    let page: Int
    let row: Int
    let col: Int

    var key: String { "\(page)/\(row)/\(col)" }
    var id: String { key }
}

/// 平板觸控鍵盤網格密度預設（對應 Companion Satellite KEYS_TOTAL / KEYS_PER_ROW）
nonisolated enum CompanionGridPreset: String, CaseIterable, Codable, Identifiable, Sendable {
    case deck15 = "3x5"
    case deck32 = "4x8"
    case touch16 = "4x4"
    case compact8 = "2x4"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .deck15: return "3x5 (STREAM DECK)"
        case .deck32: return "4x8 (STREAM DECK XL)"
        case .touch16: return "4x4 (16 KEYS)"
        case .compact8: return "2x4 (8 KEYS)"
        }
    }

    var rows: Int {
        switch self {
        case .deck32: return 4
        case .deck15: return 3
        case .touch16: return 4
        case .compact8: return 2
        }
    }

    var columns: Int {
        switch self {
        case .deck32: return 8
        case .deck15: return 5
        case .touch16: return 4
        case .compact8: return 4
        }
    }

    var totalKeys: Int { rows * columns }

    var keyHeight: CGFloat {
        switch self {
        case .deck32: return 78
        case .deck15: return 102
        case .touch16: return 92
        case .compact8: return 134
        }
    }

    var titleFontSize: CGFloat {
        switch self {
        case .deck32: return 13.5
        case .deck15: return 16
        case .touch16: return 16
        case .compact8: return 19
        }
    }
}

/// 按鍵在 iPad 上的觸控觸發行為
nonisolated enum CompanionTriggerBehavior: String, CaseIterable, Codable, Identifiable, Sendable {
    case tap
    case momentary
    case safetyHold
    case rotary

    var id: String { rawValue }

    var symbolName: String {
        switch self {
        case .tap: return "hand.tap"
        case .momentary: return "hand.point.up.left.fill"
        case .safetyHold: return "lock.shield.fill"
        case .rotary: return "dial.medium.fill"
        }
    }

    var badgeText: String {
        switch self {
        case .tap: return ""
        case .momentary: return "HOLD"
        case .safetyHold: return "LOCK"
        case .rotary: return "ROT"
        }
    }

    func displayName(in lang: ResolvedLanguage) -> String {
        switch self {
        case .tap: return L10n.t("comp.trigTap", lang)
        case .momentary: return L10n.t("comp.trigMomentary", lang)
        case .safetyHold: return L10n.t("comp.trigSafety", lang)
        case .rotary: return L10n.t("comp.trigRotary", lang)
        }
    }
}

/// 單一格位（page/row/col）的 App 本機觸控設定與視覺覆寫
nonisolated struct CompanionButtonConfig: Codable, Equatable, Sendable {
    var label: String?
    var subtitle: String?
    var iconName: String?
    var bgHex: String?
    var textHex: String?
    var triggerBehavior: CompanionTriggerBehavior = .tap
    var syncStyleToServer: Bool = true

    var hasCustomAppearance: Bool {
        let hasText = !(label?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        let hasIcon = !(iconName?.isEmpty ?? true)
        return hasText || hasIcon || bgHex != nil || textHex != nil
    }
}

/// 從 Companion Satellite (KEY-STATE) 即時同步過來的按鍵狀態
nonisolated struct CompanionKeyRuntimeState: Sendable {
    var keyIndex: Int
    var text: String = ""
    var colorHex: String = "#1b202a"
    var textColorHex: String = "#ffffff"
    var fontSize: Int = 14
    var pressed: Bool = false
    var keyType: String = "BUTTON"
    var location: String = ""
    var bitmapData: Data?
}

/// 釘選於側邊抽屜的常用 Companion 變數
nonisolated struct PinnedCompanionVariable: Codable, Identifiable, Equatable, Sendable {
    var id: String
    var isCustom: Bool
    var connectionLabel: String
    var name: String
    var quickPresets: [String]

    var displayToken: String {
        isCustom ? "$(custom:\(name))" : "$(\(connectionLabel):\(name))"
    }
}

/// 預設導播／廣播按鍵色票
nonisolated struct CompanionColorSwatch: Identifiable, Sendable {
    let id: String
    let name: String
    let hex: String

    static let backgroundPalette: [CompanionColorSwatch] = [
        .init(id: "slate", name: "Slate", hex: "#1e293b"),
        .init(id: "red", name: "PGM Red", hex: "#dc2626"),
        .init(id: "green", name: "PVW Green", hex: "#16a34a"),
        .init(id: "amber", name: "Cut Amber", hex: "#ca8a04"),
        .init(id: "blue", name: "Auto Blue", hex: "#2563eb"),
        .init(id: "purple", name: "Macro", hex: "#6d28d9"),
        .init(id: "teal", name: "Audio Teal", hex: "#0f766e"),
        .init(id: "crimson", name: "Live", hex: "#be123c"),
        .init(id: "indigo", name: "Cue", hex: "#4338ca"),
        .init(id: "black", name: "Black", hex: "#0b0d11"),
    ]

    static let textPalette: [CompanionColorSwatch] = [
        .init(id: "white", name: "White", hex: "#ffffff"),
        .init(id: "yellow", name: "Yellow", hex: "#fde047"),
        .init(id: "sky", name: "Sky", hex: "#bae6fd"),
        .init(id: "black", name: "Black", hex: "#000000"),
    ]

    static let iconOptions: [String] = [
        "",
        "video.fill",
        "camera.fill",
        "mic.fill",
        "mic.slash.fill",
        "record.circle",
        "dot.radiowaves.left.and.right",
        "play.fill",
        "stop.fill",
        "arrow.triangle.swap",
        "wand.and.stars",
        "speaker.wave.2.fill",
        "speaker.slash.fill",
        "slider.horizontal.3",
        "tv.fill",
        "sparkles",
        "bolt.fill",
        "chevron.left",
        "chevron.right",
    ]
}

/// 快速套用範本（供編輯器一鍵填入常用導播鍵）
nonisolated struct CompanionButtonTemplate: Identifiable, Sendable {
    let id: String
    let label: String
    let bgHex: String
    let textHex: String
    let iconName: String
    let behavior: CompanionTriggerBehavior

    static let builtIn: [CompanionButtonTemplate] = [
        .init(id: "cam", label: "CAM 1", bgHex: "#dc2626", textHex: "#ffffff", iconName: "video.fill", behavior: .tap),
        .init(id: "pvw", label: "PVW 1", bgHex: "#16a34a", textHex: "#ffffff", iconName: "tv.fill", behavior: .tap),
        .init(id: "cut", label: "CUT", bgHex: "#ca8a04", textHex: "#ffffff", iconName: "arrow.triangle.swap", behavior: .tap),
        .init(id: "auto", label: "AUTO", bgHex: "#2563eb", textHex: "#ffffff", iconName: "wand.and.stars", behavior: .tap),
        .init(id: "live", label: "LIVE", bgHex: "#be123c", textHex: "#ffffff", iconName: "dot.radiowaves.left.and.right", behavior: .safetyHold),
        .init(id: "rec", label: "REC", bgHex: "#dc2626", textHex: "#ffffff", iconName: "record.circle", behavior: .safetyHold),
        .init(id: "talk", label: "TALKBACK", bgHex: "#0f766e", textHex: "#ffffff", iconName: "mic.fill", behavior: .momentary),
        .init(id: "gain", label: "GAIN", bgHex: "#1e293b", textHex: "#bae6fd", iconName: "dial.medium.fill", behavior: .rotary),
    ]
}

/// 色彩與 Satellite 72x72 RGB 點陣圖轉換工具
nonisolated enum CompanionVisualCodec {
    static func parseRGB(_ raw: String?) -> (r: Double, g: Double, b: Double)? {
        guard let raw else { return nil }
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("#") {
            let hex = String(s.dropFirst())
            if hex.count == 6, let val = UInt32(hex, radix: 16) {
                return (
                    Double((val >> 16) & 0xFF) / 255.0,
                    Double((val >> 8) & 0xFF) / 255.0,
                    Double(val & 0xFF) / 255.0
                )
            }
            if hex.count == 3, let val = UInt32(hex, radix: 16) {
                let r = (val >> 8) & 0xF
                let g = (val >> 4) & 0xF
                let b = val & 0xF
                return (Double(r * 17) / 255.0, Double(g * 17) / 255.0, Double(b * 17) / 255.0)
            }
        } else if s.lowercased().hasPrefix("rgb("), s.hasSuffix(")") {
            let inner = s.dropFirst(4).dropLast()
            let comps = inner.split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
            if comps.count >= 3 {
                return (
                    min(1, max(0, comps[0] / 255.0)),
                    min(1, max(0, comps[1] / 255.0)),
                    min(1, max(0, comps[2] / 255.0))
                )
            }
        }
        return nil
    }

    static func color(from raw: String?, fallback: Color) -> Color {
        guard let rgb = parseRGB(raw) else { return fallback }
        return Color(red: rgb.r, green: rgb.g, blue: rgb.b)
    }

    static func normalizeToHex(_ raw: String?) -> String? {
        guard let rgb = parseRGB(raw) else { return nil }
        let r = Int((rgb.r * 255.0).rounded())
        let g = Int((rgb.g * 255.0).rounded())
        let b = Int((rgb.b * 255.0).rounded())
        return String(format: "#%02x%02x%02x", r, g, b)
    }

    /// 支援 Companion Satellite 原生 24-bit RGB (72x72x3 = 15552 bytes) 或 PNG/JPEG Data
    static func decodeUIImage(from data: Data) -> UIImage? {
        if let encoded = UIImage(data: data) {
            return encoded
        }
        let sideDouble = sqrt(Double(data.count) / 3.0)
        let side = Int(sideDouble.rounded())
        guard side >= 16, side * side * 3 == data.count else { return nil }

        // 轉換 24-bit RGB 為 32-bit RGBA 以建立 CGImage
        let pixelCount = side * side
        var rgba = Data(count: pixelCount * 4)
        data.withUnsafeBytes { srcPtr in
            rgba.withUnsafeMutableBytes { dstPtr in
                guard let src = srcPtr.bindMemory(to: UInt8.self).baseAddress,
                      let dst = dstPtr.bindMemory(to: UInt8.self).baseAddress else { return }
                for i in 0..<pixelCount {
                    let sIdx = i * 3
                    let dIdx = i * 4
                    dst[dIdx] = src[sIdx]
                    dst[dIdx + 1] = src[sIdx + 1]
                    dst[dIdx + 2] = src[sIdx + 2]
                    dst[dIdx + 3] = 255
                }
            }
        }

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let provider = CGDataProvider(data: rgba as CFData),
              let cgImage = CGImage(
                  width: side,
                  height: side,
                  bitsPerComponent: 8,
                  bitsPerPixel: 32,
                  bytesPerRow: side * 4,
                  space: colorSpace,
                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                  provider: provider,
                  decode: nil,
                  shouldInterpolate: true,
                  intent: .defaultIntent
              ) else {
            return nil
        }
        return UIImage(cgImage: cgImage)
    }
}
