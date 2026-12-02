# DuetPad (gostream-controller)

專為 **OSEE GoStream 全系列導播機**（包含 `Duet 8 ISO`、`Duet / Duet SDI`、`Deck`、`Deck FANS`、`Deck PLUS`，並向下相容舊版 `GSP v1` 韌體）打造的原生 iPad 觸控導播控制應用程式。採用 SwiftUI 與 Apple 原生 `Network.framework` 直連導播機 TCP `19010` 連接埠，免橋接主機、免付費 Apple Developer 帳號即可部署自用。

> A native iPadOS broadcast switcher controller for the OSEE GoStream series (Duet 8 ISO, Duet, Deck, FANS, PLUS), built with SwiftUI and `Network.framework` (raw TCP port 19010).

- **GitHub**: [https://github.com/sun92122/gostream-controller](https://github.com/sun92122/gostream-controller)
- **授權條款**: [Apache License 2.0](LICENSE)

## 功能特色

- **多機型自動適配與雙層式實體導播台介面**
  - **下層常駐切機區**：依機型動態顯示 4 / 8+ 路 PGM（紅燈 Tally）與 PVW（綠燈預覽）、USK / DSK 快捷鍵、MIX / DIP / WIPE 轉場風格、Macro 1–4、CUT / AUTO / FTB，以及支援雙向即時同步的垂直虛擬 T-Bar。
  - **上層可收合 5 大功能分頁**：
    - `MONITOR`：獨立 IP / Port / Path 的低延遲 Multiview 監看視窗，支援 **OBS WHIP → MediaMTX WebRTC (`:8889`)** 與 **HLS (`:8888`)**。
    - `AUDIO`：依裝置實際音訊源（`IN 1–8` / `MIC 1–2` / `AUX`）動態展開推桿（`-75` 至 `+10 dB`、0 dB 重設；麥克風軌道自動略過 `AFV`）。
    - `KEY / SSRC`：Upstream Key 類型（Luma / Chroma / Pattern / PIP）、DSK 與秒數／影格雙單位轉場速度設定。
    - `MEDIA / IO`：PGM / ISO 錄影（依機型與支援度顯示）、直播推流三態指示、Multiview 版型切換，以及動態偵測的 HDMI / SDI / USB 輸出路由。
    - `SYSTEM`：連線設定、機型覆寫切換（Auto / Duet 8 ISO / Duet / Deck / FANS / PLUS）、協定世代顯示、自訂來源名稱與即時 TX/RX 封包日誌。
- **不污染裝置狀態的防呆與非阻塞提示**
  - 所有操作嚴格等待導播機回報或推播後才更新狀態；若遇到機型不支援、缺少 SD 卡（`ISORecordStartError`）或無回應指令，裝置狀態維持不變並顯示可關閉的頂部提醒橫幅。
- **直播現場防誤觸保護**
  - **PGM 防誤切保護（預設開啟）**：PGM 列預設需長按 0.35 秒才會直接切出，避免誤觸。
  - **FTB 黑畫面鎖定（預設禁用）**：需於 `SYSTEM` 分頁手動啟用，開啟後支援 `0 / 1 / 2` 三態紅燈閃爍提醒。
  - **螢幕常亮**：預設停用 iPad 自動鎖定（`isIdleTimerDisabled`）。
- **區域網路自動探索與四格 IP 輸入**
  - 啟動時自動彈出區網探索視窗，並行掃描同網段開放 Port `19010` 的裝置並透過 GSP 協定驗證名稱與韌體版本。
  - 採用相容 iPadOS 原生系統鍵盤與外接鍵盤的四格分段 IPv4 輸入（滿 3 碼或輸入 `.` 自動跳格），並提供常用網段與 Port 快捷選項。
- **多語言支援**
  - 預設跟隨系統語言，並支援於 `SYSTEM` 分頁即時切換 **繁體中文**、**English**、**日本語**。

## 專案目錄結構

```text
gostream-controller/
├── GostreamController/
│   ├── GostreamController.xcodeproj     # Xcode iOS/iPadOS 專案檔
│   └── GostreamController/
│       ├── GostreamControllerApp.swift  # App 進入點（深色模式與語系環境注入）
│       ├── ContentView.swift            # 頂部狀態列、分頁切換與主佈局
│       ├── ConsoleView.swift            # 下層常駐實體導播台與虛擬 T-Bar
│       ├── SettingsPanels.swift         # AUDIO / KEY / MEDIA / SYSTEM 設定面板
│       ├── StreamMonitorView.swift      # 獨立 IP/Port 低延遲 Multiview 監看分頁
│       ├── DiscoverySheet.swift         # 區域網路裝置探索彈窗
│       ├── TactileInputSheet.swift      # 系統鍵盤兼容之四格 IP 與快速選項輸入彈窗
│       ├── SwitcherStore.swift          # @Observable 全機狀態中心與 200ms 指令佇列
│       ├── GSPCodec.swift               # GSP v2 二進位封包編解碼與 CRC-16 Modbus
│       ├── OseeDeviceProfile.swift      # OSEE 全系列機型定義、來源對照表與能力模型
│       ├── GSPClient.swift              # Network.framework (NWConnection) TCP 客戶端
│       ├── GSPDiscovery.swift           # 同網段並行 TCP 19010 探索與驗證器
│       ├── Localization.swift           # 系統跟隨與中／英／日三語字典
│       ├── Info.plist                   # App 名稱 (DuetPad) 與區網 HTTP 權限
│       └── Assets.xcassets/             # 1024×1024 DuetPad App Icon
├── tools/
│   ├── mock_duet8iso.py                 # 無實體導播機時可用的 Mac 虛擬 Duet 8 ISO 伺服器
│   └── mediamtx.yml                     # 純區網低延遲 OBS WHIP → WebRTC 設定檔
├── build_ipa.sh                         # 一鍵編譯並打包 SideStore 用 .ipa 腳本
├── LICENSE                              # Apache License 2.0
└── README.md
```

## 需求條件

- **導播機端**：OSEE GoStream Duet 8 ISO 韌體 **v2.1.0 或以上**（GoStream Deck / Duet 為 v2.3.0 以上），建議設定固定靜態 IP。
- **開發與建置端**：macOS 搭配 Xcode（登入免費 Apple ID 即可部署至個人 iPad）。
- **iPad 端**：iPadOS 17.0 以上，並與導播機（或開發 Mac）連在同一個區域網路。

## 建置與安裝至 iPad

### 方式一：透過 Xcode 直接安裝（官方原生，推薦）

1. 下載專案並在 Mac 打開 `GostreamController/GostreamController.xcodeproj`。
2. 在 Target → **Signing & Capabilities** 選擇你的免費 Apple ID（Personal Team），並確認 Bundle Identifier 為唯一名稱。
3. 將 iPad 以 USB-C 連接 Mac，於 iPad 開啟 **設定 → 隱私權與安全性 → 開發者模式**。
4. 在 Xcode 上方選擇你的 iPad 並按 `⌘R` 部署；首次執行請至 iPad **設定 → 一般 → VPN 與裝置管理** 信任你的 Apple ID，並允許 App 存取「區域網路」。
5. （選用）在 Xcode `⌘⇧2`（Devices and Simulators）對 iPad 勾選 **Connect via network**，日後每 7 天憑證到期只需同 Wi-Fi 按一次 `⌘R` 即可無線續簽。

### 方式二：打包 `.ipa` 並透過 SideStore 安裝

1. 在終端機執行一鍵打包腳本：
   ```bash
   ./build_ipa.sh
   ```
2. 腳本會將封裝結果輸出至 `dist/GostreamController.ipa`。
3. 將 `.ipa` 透過 AirDrop 傳至 iPad，開啟 SideStore 點選 `+` 進行簽章安裝。

## 本機開發與除錯工具

### 1. 啟動虛擬導播機（無實體機開發）

內附免第三方套件的 Python 3 模擬伺服器，完整實作 GSP v2 封包格式（`0xEB 0xA6 0x00`、Little-Endian 長度、JSON 與 CRC-16 Modbus）：

```bash
python3 tools/mock_duet8iso.py
# 或指定模擬特定機型：duet8iso | duet8iso-v2 | duet | deck | fans | plus | v1
python3 tools/mock_duet8iso.py --model deck --port 19010
```

啟動後會監聽 Port `19010`（模擬器連 `localhost`，實體 iPad 可用內建區網探索自動找到 Mac），並可在終端機輸入以下指令模擬按下實體機按鍵：

- `pgm <1-8>` / `pvw <1-8>`：切換 PGM 或 PVW 頻道並推播 `pus`
- `cut` / `auto` / `ftb`：模擬硬切、T-Bar 動畫轉場、FTB 三態閃爍
- `dsk <1|2> <0|1>` / `rec <0|1>` / `live <0|1>`：切換圖層、錄影與直播狀態
- `burst`：單次送出 4 筆黏包封包以驗證拆包緩衝區

### 2. 低延遲 Multiview 監看（OBS WHIP → MediaMTX）

1. 從 [MediaMTX Releases](https://github.com/bluenviron/mediamtx/releases) 下載對應架構執行檔放進 `tools/`，並以內附設定檔啟動：
   ```bash
   cd tools
   ./mediamtx mediamtx.yml
   ```
2. 在 OBS 新增擷取卡來源（接收 Duet 8 ISO Multiview HDMI）：
   - **設定 → 串流**：服務選 `WHIP`，伺服器填 `http://localhost:8889/multiview/whip`。
   - **設定 → 輸出（進階）**：關鍵影格間隔設為 `1` 秒，**關閉 B-Frames（設為 0）**。
3. 在 DuetPad 切到 **`MONITOR`** 分頁，選擇 `WebRTC (MediaMTX)`，輸入 Mac 區網 IP、Port `8889`、Path `/multiview` 即可低延遲監看。

## 致謝與參考

- 通訊協定規格與指令 ID 參考自 [bitfocus/companion-module-osee-gostream-series](https://github.com/bitfocus/companion-module-osee-gostream-series)（MIT License）。
- 低延遲區網影像中繼方案採用開源專案 [bluenviron/mediamtx](https://github.com/bluenviron/mediamtx)。

## 授權條款

本專案採用 [Apache License 2.0](LICENSE) 授權發布。
