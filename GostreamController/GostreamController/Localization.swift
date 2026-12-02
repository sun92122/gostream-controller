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

    static func transitionRateValueLabel(_ style: String, _ rate: Double, isSeconds: Bool, _ lang: ResolvedLanguage) -> String {
        if isSeconds {
            let formatted = String(format: "%.1f", rate)
            switch lang {
            case .zhHant: return "\(style) 轉場速度：\(formatted) 秒"
            case .en: return "\(style) Transition Rate: \(formatted) s"
            case .ja: return "\(style) トランジション速度：\(formatted) 秒"
            }
        } else {
            return transitionRateLabel(style, Int(rate.rounded()), lang)
        }
    }

    static func actionNotSupported(_ actionName: String, _ modelName: String, _ lang: ResolvedLanguage) -> String {
        switch lang {
        case .zhHant: return "\(modelName) 不支援「\(actionName)」"
        case .en: return "\(modelName) does not support \(actionName)"
        case .ja: return "\(modelName) は「\(actionName)」に非対応です"
        }
    }

    static func actionNoResponse(_ actionName: String, _ lang: ResolvedLanguage) -> String {
        switch lang {
        case .zhHant: return "裝置未回應（\(actionName)），狀態維持不變"
        case .en: return "No response for \(actionName); state unchanged"
        case .ja: return "\(actionName) に応答がありません（状態維持）"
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
        "sys.customSourceNames": ("自訂輸入來源名稱（點選編輯）", "Custom Source Labels (Tap to Edit)", "ソース名設定（タップで編集）"),
        "sys.deviceProfile": ("裝置機型設定", "Device Model", "機種プロファイル"),
        "sys.protocol": ("通訊協定", "Protocol", "プロトコル"),
        "sys.packetLog": ("即時封包監看（TX / RX）", "Live Packet Monitor (TX / RX)", "パケットログ（TX / RX）"),
        "sys.clear": ("清除", "Clear", "消去"),

        // 裝置型號與提示訊息
        "model.autoDetect": ("自動偵測（依裝置回報）", "Auto Detect (From Device)", "自動検出（機器応答）"),
        "notice.notConnected": ("尚未連線至導播機，無法執行操作", "Not connected to switcher", "スイッチャーに接続されていません"),
        "notice.storageMissing": ("未偵測到錄影儲存裝置 (SD / SSD)", "No recording storage detected (SD / SSD)", "録画ストレージ (SD / SSD) が見つかりません"),
        "notice.liveAbnormal": ("直播狀態異常，請檢查網路或推流金鑰", "Live stream abnormal — check network or key", "配信異常：ネットワークやキーを確認してください"),

        // Media & IO
        "media.recLiveTitle": ("錄影與直播串流", "Recording & Live Streaming", "録画・ライブ配信"),
        "media.startPgmRec": ("開始 PGM 錄影", "Start PGM Rec", "PGM 録画開始"),
        "media.stopRec": ("停止錄影", "Stop Recording", "録画停止"),
        "media.isoRec": ("ISO 錄影", "ISO Record", "ISO 録画"),
        "media.stopIsoRec": ("停止 ISO 錄影", "Stop ISO Rec", "ISO 録画停止"),
        "media.isoUnsupported": ("此機型不支援多軌 ISO 錄影", "ISO recording not supported on this model", "この機種は ISO 録画に非対応です"),
        "media.startLive": ("開始直播串流", "Go Live", "配信開始"),
        "media.stopLive": ("結束直播 (ON AIR)", "Stop Live (ON AIR)", "配信停止 (ON AIR)"),
        "media.liveAbnormal": ("直播異常 (重新切換)", "Stream Abnormal", "配信異常"),
        "media.outputTitle": ("輸出路由與 Multiview", "Output Routing & Multiview", "出力ルーティング・マルチビュー"),
        "media.mvLayout": ("Multiview 版型", "Multiview Layout", "マルチビュー配置"),
        "media.layoutA": ("版型 A", "Layout A", "レイアウト A"),
        "media.layoutB": ("版型 B", "Layout B", "レイアウト B"),
        "media.noOutputs": ("等待裝置回報輸出埠清單...", "Waiting for video output list...", "出力ポートリスト取得中..."),

        // Keyer / SSRC
        "keyer.uskTitle": ("Upstream Keyers (USK)", "Upstream Keyers (USK)", "Upstream Keyers (USK)"),
        "keyer.dskTitle": ("Downstream Keyers & Transition", "Downstream Keyers & Transition", "Downstream Keyers & Transition"),
        "keyer.noKeyers": ("此機型未回報可用的 Keyer", "No keyers available on this model", "この機種では利用可能な Keyer がありません"),
        "keyer.unitFrames": ("格 (Frames)", "Frames", "フレーム"),
        "keyer.unitSeconds": ("秒 (Sec)", "Seconds", "秒"),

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

        // Bitfocus Companion 獨立簡易後台
        "comp.scan": ("掃描區網", "Scan LAN", "スキャン"),
        "comp.invalidURL": ("請輸入有效的 Companion 伺服器 IP 與連接埠", "Please enter a valid Companion host IP and port", "有効な Companion IP とポートを入力してください"),
        "comp.buttonGridTitle": ("HTTP API 按鍵矩陣 (4×8)", "HTTP API Button Grid (4×8)", "HTTP API ボタンマトリクス (4×8)"),
        "comp.rescanUSB": ("重掃 USB 裝置", "Rescan USB Surfaces", "USB 機器再スキャン"),
        "comp.pingServer": ("測試連線", "Ping Server", "接続テスト"),
        "comp.customVarTitle": ("自訂變數讀寫 (Custom Variables)", "Custom Variables (GET / POST)", "カスタム変数 (GET / POST)"),
        "comp.readVar": ("讀取", "GET", "取得"),
        "comp.writeVar": ("寫入", "POST", "設定"),
        "comp.apiLog": ("通訊紀錄 (HTTP / Satellite)", "Protocol Log (HTTP / Satellite)", "通信ログ (HTTP / Satellite)"),
        "comp.discoveryTitle": ("探索 Bitfocus Companion", "Discover Bitfocus Companion", "Bitfocus Companion 探索"),
        "comp.searchingDetail": ("正在透過 Bonjour 與區網掃描尋找 Bitfocus Companion...", "Scanning LAN & Bonjour for Bitfocus Companion servers...", "Bonjour と LAN スキャンで Companion サーバーを探索中..."),
        "comp.notFoundHint": ("請確認 Companion 已啟動並監聽於同區網（HTTP 8000 / Satellite 16622），且未被電腦防火牆阻擋。", "Ensure Companion is running on the same LAN (HTTP 8000 / Satellite 16622) and allowed through firewall.", "Companion が同じ LAN 上（HTTP 8000 / Satellite 16622）で起動し、ファイアウォールで許可されているか確認してください。"),
        "comp.openAdmin": ("原版後台", "Admin GUI", "管理画面"),
        "comp.openWebButtons": ("Web Buttons", "Web Buttons", "Web ボタン"),
        "comp.toggleInspector": ("變數與日誌抽屜", "Variables & Log", "変数とログ"),
        "comp.liveMode": ("觸發模式", "LIVE", "操作"),
        "comp.editMode": ("設定按鍵", "EDIT", "設定"),
        "comp.swapHint": ("請點選另一顆按鍵以交換位置（再次點選原鍵取消）", "Tap a second key to swap positions (tap again to cancel)", "入れ替えるもう一つのボタンをタップ（再タップで解除）"),
        "comp.editModeHint": ("設定模式：點選任意按鍵即可編輯文字、配色、觸發手感並回寫 Companion", "Edit Mode: Tap any button to customize text, colors, trigger behavior, or sync style", "設定モード：ボタンをタップして文字・配色・操作感を編集"),
        "comp.satSynced": ("Satellite 即時同步", "Satellite Synced", "Satellite 同期中"),
        "comp.httpDirect": ("HTTP 指定頁", "HTTP Direct", "HTTP 制御"),
        "comp.syncBackToSat": ("回同步頁", "Sync Page", "同期頁へ"),
        "comp.gridDensity": ("版型", "Grid", "グリッド"),
        "comp.reconnect": ("重連", "Reconnect", "再接続"),
        "comp.trigTap": ("單次點按 (Tap)", "Tap (Press)", "タップ (Press)"),
        "comp.trigMomentary": ("按住不放 (Down / Up)", "Momentary (Down / Up)", "モーメンタリ (Down / Up)"),
        "comp.trigSafety": ("安全長按 (0.35s)", "Safety Hold (0.35s)", "長押し保護 (0.35s)"),
        "comp.trigRotary": ("旋鈕微調 (Rotate -/+)", "Rotary (- / +)", "ロータリー (- / +)"),
        "comp.editorTitle": ("設定按鍵", "Configure Button", "ボタン設定"),
        "comp.editorTemplates": ("快速套用範本", "Quick Templates", "テンプレート"),
        "comp.editorText": ("按鍵主標題", "Button Label", "ボタン文字"),
        "comp.editorSubtitle": ("輔助說明（僅 App 顯示）", "Subtitle (App Only)", "サブタイトル（App 内表示）"),
        "comp.editorTrigger": ("觸發手感與手勢", "Trigger Behavior", "操作タイプ"),
        "comp.editorBgColor": ("按鍵底色", "Background Color", "背景色"),
        "comp.editorTextColor": ("文字顏色", "Text Color", "文字色"),
        "comp.editorIcon": ("圖示標記", "Icon Badge", "アイコン"),
        "comp.editorPushStyle": ("儲存時同步推送文字與配色至 Companion (/style)", "Sync label & colors to Companion host (/style)", "保存時に Companion 本体へスタイルを送信"),
        "comp.editorSwap": ("與其他按鍵交換", "Swap Position", "位置を入れ替え"),
        "comp.editorReset": ("還原預設", "Reset", "リセット"),
        "comp.pinnedVars": ("常用變數捷徑", "Pinned Variables", "よく使う変数"),
        "comp.refreshVars": ("重新讀取", "Refresh", "更新"),
        "comp.moduleVarTitle": ("模組變數讀取", "Module Variable (GET)", "モジュール変数取得"),
        "comp.pageNameTitle": ("編輯分頁名稱", "Edit Page Name", "ページ名編集"),
        "comp.varNameTitle": ("輸入變數名稱", "Enter Variable Name", "変数名入力"),
        "comp.varValueTitle": ("輸入變數數值", "Enter Variable Value", "変数値入力"),
        "comp.bitmapMode": ("點陣圖模式", "Bitmaps", "ビットマップ"),
    ]
}
