import SwiftUI

nonisolated enum ResolvedLanguage: String, Sendable {
    case zhHant = "zh-Hant"
    case en = "en"
    case ja = "ja"
}

nonisolated enum AppLanguage: String, CaseIterable, Identifiable, Sendable {
    case system = "system"
    case zhHant = "zh-Hant"
    case en = "en"
    case ja = "ja"

    var id: String { rawValue }

    var resolved: ResolvedLanguage {
        switch self {
        case .zhHant: return .zhHant
        case .en: return .en
        case .ja: return .ja
        case .system:
            let preferred = Locale.preferredLanguages.first?.lowercased() ?? "en"
            if preferred.hasPrefix("ja") {
                return .ja
            } else if preferred.hasPrefix("zh") {
                return .zhHant
            } else {
                return .en
            }
        }
    }

    func displayName(in lang: ResolvedLanguage) -> String {
        switch self {
        case .system:
            switch lang {
            case .zhHant: return "跟隨系統"
            case .en: return "System Default"
            case .ja: return "システム設定"
            }
        case .zhHant:
            return "繁體中文"
        case .en:
            return "English"
        case .ja:
            return "日本語"
        }
    }
}

private struct ResolvedLanguageKey: EnvironmentKey {
    static let defaultValue: ResolvedLanguage = AppLanguage.system.resolved
}

extension EnvironmentValues {
    var resolvedLanguage: ResolvedLanguage {
        get { self[ResolvedLanguageKey.self] }
        set { self[ResolvedLanguageKey.self] = newValue }
    }
}

/// 三語字典（繁體中文 / English / 日本語）
nonisolated enum L10n {
    static func t(_ key: String, _ lang: ResolvedLanguage) -> String {
        guard let entry = table[key] else { return key }
        switch lang {
        case .zhHant: return entry.zh
        case .en: return entry.en
        case .ja: return entry.ja
        }
    }

    static func connFailed(_ detail: String, _ lang: ResolvedLanguage) -> String {
        switch lang {
        case .zhHant: return "連線異常 (\(detail))"
        case .en: return "Error (\(detail))"
        case .ja: return "接続エラー (\(detail))"
        }
    }

    static func transitionRateLabel(_ style: String, _ rate: Int, _ lang: ResolvedLanguage) -> String {
        switch lang {
        case .zhHant: return "\(style) 轉場速度：\(rate) 格"
        case .en: return "\(style) Transition Rate: \(rate) f"
        case .ja: return "\(style) トランジション速度：\(rate) F"
        }
    }

    static func lastFoundDevices(_ count: Int, _ lang: ResolvedLanguage) -> String {
        switch lang {
        case .zhHant: return "上次探索找到 \(count) 台可用裝置"
        case .en: return "Found \(count) device(s) in last scan"
        case .ja: return "前回のスキャンで \(count) 台の機器を検出"
        }
    }

    static func localIPPort(_ ip: String, _ port: Int, _ lang: ResolvedLanguage) -> String {
        switch lang {
        case .zhHant: return "本機 IP：\(ip) · 探索埠號：\(port)"
        case .en: return "Local IP: \(ip) · Port: \(port)"
        case .ja: return "ローカル IP：\(ip) · ポート：\(port)"
        }
    }

    static func noDeviceHint(_ port: Int, _ lang: ResolvedLanguage) -> String {
        switch lang {
        case .zhHant: return "請確認導播機或 Mac 虛擬導播機與 iPad 位於同一區網，且連接埠 \(port) 未被防火牆阻擋。"
        case .en: return "Ensure the switcher or Mac mock server is on the same Wi-Fi/LAN and port \(port) is not blocked by firewall."
        case .ja: return "スイッチャーまたは仮想サーバーが iPad と同じ LAN 上にあり、ポート \(port) がファイアウォールで遮断されていないか確認してください。"
        }
    }

    static func validIPv4(_ ip: String, _ lang: ResolvedLanguage) -> String {
        switch lang {
        case .zhHant: return "有效 IPv4 位址：\(ip)"
        case .en: return "Valid IPv4: \(ip)"
        case .ja: return "有効な IPv4 アドレス：\(ip)"
        }
    }

    static func watchURL(_ url: String, _ lang: ResolvedLanguage) -> String {
        switch lang {
        case .zhHant: return "觀看位址：\(url)"
        case .en: return "Playback URL: \(url)"
        case .ja: return "視聴 URL：\(url)"
        }
    }

    static func scanStatusFinished(_ count: Int, _ prefix: String, _ port: UInt16, _ lang: ResolvedLanguage) -> String {
        if count == 0 {
            switch lang {
            case .zhHant: return "在 \(prefix)0/24 未找到開放 Port \(port) 的裝置"
            case .en: return "No devices found on \(prefix)0/24 (Port \(port))"
            case .ja: return "\(prefix)0/24 でポート \(port) の機器は見つかりませんでした"
            }
        } else {
            switch lang {
            case .zhHant: return "掃描完成，找到 \(count) 台可用裝置"
            case .en: return "Scan complete: found \(count) device(s)"
            case .ja: return "スキャン完了：\(count) 台の機器を検出しました"
            }
        }
    }

    private static let table: [String: (zh: String, en: String, ja: String)] = [
        // 連線狀態
        "conn.disconnected": ("未連線", "Disconnected", "未接続"),
        "conn.connecting": ("連線中...", "Connecting...", "接続中..."),
        "conn.connected": ("已連線", "Connected", "接続済み"),

        // 分頁名稱
        "tab.monitor": ("MONITOR", "MONITOR", "MONITOR"),
        "tab.audio": ("AUDIO", "AUDIO", "AUDIO"),
        "tab.keyer": ("KEY / SSRC", "KEY / SSRC", "KEY / SSRC"),
        "tab.mediaIO": ("MEDIA / IO", "MEDIA / IO", "MEDIA / IO"),
        "tab.system": ("SYSTEM", "SYSTEM", "SYSTEM"),

        // System 設定面板
        "sys.connectionTitle": ("導播機連線設定", "Switcher Connection", "スイッチャー接続設定"),
        "sys.ipPlaceholder": ("例如 192.168.1.50", "e.g. 192.168.1.50", "例：192.168.1.50"),
        "sys.connect": ("連線", "Connect", "接続"),
        "sys.reconnect": ("重新連線", "Reconnect", "再接続"),
        "sys.disconnect": ("中斷", "Disconnect", "切断"),
        "sys.sync": ("同步狀態", "Sync State", "状態同期"),
        "sys.recentHosts": ("最近連線", "Recent Hosts", "最近の接続先"),
        "sys.lanDiscovery": ("區域網路裝置探索", "LAN Device Discovery", "LAN 機器スキャン"),
        "sys.lanDiscoveryHint": ("點擊掃描同網段可用導播機", "Scan local network for switchers", "同一 LAN 上のスイッチャーを探索"),
        "sys.openDiscovery": ("開啟探索", "Scan LAN", "スキャン"),
        "sys.pgmLock": ("PGM 防誤切保護（需長按切換）", "PGM Safety Lock (Hold to Cut)", "PGM 誤操作防止（長押し切替）"),
        "sys.enableFTB": ("啟用 FTB 黑畫面按鍵", "Enable FTB (Fade to Black)", "FTB ボタンを有効化"),
        "sys.keepAwake": ("螢幕常亮（直播防休眠）", "Keep Screen Awake", "画面を常にオンにする"),
        "sys.language": ("語言設定", "Language", "言語設定"),
        "sys.channelNames": ("自訂 8 路頻道名稱（點選編輯）", "Custom Channel Labels (Tap to Edit)", "チャンネル名設定（タップで編集）"),
        "sys.packetLog": ("即時封包監看（TX / RX）", "Live Packet Monitor (TX / RX)", "パケットログ（TX / RX）"),
        "sys.clear": ("清除", "Clear", "消去"),

        // Media & IO
        "media.recLiveTitle": ("錄影與直播串流", "Recording & Live Streaming", "録画・ライブ配信"),
        "media.startPgmRec": ("開始 PGM 錄影", "Start PGM Rec", "PGM 録画開始"),
        "media.stopRec": ("停止錄影", "Stop Recording", "録画停止"),
        "media.isoRec": ("ISO 錄影", "ISO Record", "ISO 録画"),
        "media.startLive": ("開始直播串流", "Go Live", "配信開始"),
        "media.stopLive": ("結束直播 (ON AIR)", "Stop Live (ON AIR)", "配信停止 (ON AIR)"),
        "media.outputTitle": ("輸出路由與 Multiview", "Output Routing & Multiview", "出力ルーティング・マルチビュー"),
        "media.mvLayout": ("Multiview 版型", "Multiview Layout", "マルチビュー配置"),
        "media.layoutA": ("版型 A", "Layout A", "レイアウト A"),
        "media.layoutB": ("版型 B", "Layout B", "レイアウト B"),

        // Discovery Sheet
        "disc.title": ("區域網路裝置探索", "LAN Device Discovery", "LAN 機器スキャン"),
        "disc.close": ("關閉", "Close", "閉じる"),
        "disc.scanning": ("正在掃描區域網路...", "Scanning local network...", "ローカルネットワークをスキャン中..."),
        "disc.ready": ("探索已就緒", "Ready to scan", "スキャン準備完了"),
        "disc.searchingDetail": ("正在尋找區域網路上的 GoStream 導播機與虛擬導播機...", "Searching for GoStream switchers and mock servers...", "GoStream スイッチャーおよび仮想サーバーを探索中..."),
        "disc.notFound": ("未發現可用裝置", "No Devices Found", "機器が見つかりませんでした"),
        "disc.tapToConnect": ("點選連線", "Connect", "接続"),
        "disc.stopScan": ("停止掃描", "Stop Scan", "スキャン停止"),
        "disc.rescan": ("重新掃描", "Rescan", "再スキャン"),
        "disc.manualIP": ("手動輸入 IP", "Manual IP", "手動入力"),

        // Stream Monitor
        "mon.title": ("Multiview 低延遲監看視窗", "Low-Latency Multiview Monitor", "低遅延マルチビューモニター"),
        "mon.idle": ("尚未播放（準備接收 MediaMTX WebRTC 串流）", "Idle (Ready for MediaMTX WebRTC)", "待機中（MediaMTX WebRTC 対応）"),
        "mon.configTitle": ("獨立串流來源設定", "Independent Stream Source", "独立ストリーム設定"),
        "mon.protoCustom": ("自訂網頁", "Custom Web", "カスタム Web"),
        "mon.hostLabel": ("串流主機 IP (Mac / MediaMTX)", "Stream Host IP (Mac / MediaMTX)", "配信ホスト IP (Mac / MediaMTX)"),
        "mon.pathLabel": ("串流路徑 (Path)", "Stream Path", "ストリームパス (Path)"),
        "mon.start": ("開始監看", "Start Monitor", "視聴開始"),
        "mon.reload": ("重新連線", "Reload", "再接続"),
        "mon.stop": ("停止", "Stop", "停止"),
        "mon.recentStreams": ("最近串流來源", "Recent Streams", "最近のストリーム"),

        // Tactile / System Input Sheet
        "input.ipTitle": ("輸入 IP 位址", "Enter IP Address", "IP アドレス入力"),
        "input.portTitle": ("輸入連接埠 (Port)", "Enter Port", "ポート番号入力"),
        "input.pathTitle": ("輸入串流路徑 (Path)", "Enter Stream Path", "ストリームパス入力"),
        "input.channelTitle": ("編輯頻道名稱", "Edit Channel Label", "チャンネル名編集"),
        "input.quickPresets": ("快速選項", "Quick Presets", "クイック選択"),
        "input.paste": ("貼上剪貼簿", "Paste", "ペースト"),
        "input.clear": ("清空", "Clear", "クリア"),
        "input.cancel": ("取消", "Cancel", "キャンセル"),
        "input.confirm": ("確認", "Done", "完了"),
        "input.ipHint": ("每格請輸入 0–255，輸滿 3 碼或按「.」會自動跳下一格", "Enter 0–255 per field; auto-advances on 3 digits or '.'", "各欄に 0〜255 を入力（3桁または「.」で次へ移動）"),
    ]
}
