# MiBuds MenuBar（macOS 原生 Swift 版）

一個基於 [MiBudsClient](https://github.com/CesurPolat/MiBudsClient) 協定實作、完全以 **Apple Swift + AppKit + SwiftUI + IOBluetooth** 撰寫的 macOS **選單列應用程式**。

> **100% 開源 · 100% 離線 · 零聯網 · 不受小米伺服器控制**

## 核心特色

- **原生選單列體驗（零位移、超低待機耗電）**
  - 採用 macOS 原生 `NSStatusItem` + `NSMenu` 下拉選單，點擊選單列耳機圖示直接在正下方展開，不佔用 Dock 圖示（`LSUIElement = true`），且不需常駐 SwiftUI 視窗。
  - 可直接在選單內查看電量、切換 **降噪 / 通透 / 關閉**（含多段等級與自適應子選單）、遊戲模式、等化器、空間音訊，或開啟獨立的右上角定錨控制面板。
- **極簡模式（省電）與自訂顯示項目**
  - 可於選單或設定中一鍵開啟 **極簡模式（省電）**：只保留 **電量（左 / 右 / 充電盒）** 與 **噪音控制**，並停止背景查詢其他功能封包、關閉歷史圖表寫入與繪製。
  - 一般模式支援在「設定 → 主畫面顯示項目」自由勾選要顯示的功能（電量、噪音控制、遊戲模式、等化器、空間音訊、手勢設定、電池歷史圖表）；未勾選的功能也不會在背景發送藍牙查詢。
  - 提供 **15 秒 ~ 10 分鐘** 的電量更新間隔選項，兼顧即時性與省電。
- **完全離線，零聯網設計**
  - 專案原始碼中**沒有**任何 `URLSession`、`Network`、`WebKit`、HTTP 請求、更新檢查、錯誤回報或遙測追蹤。
  - Entitlements 沙盒設定**只**宣告 `com.apple.security.device.bluetooth`，**刻意不包含** `network.client` 與 `network.server`。
  - 內建的 `Resources/device_catalog.json` 已移除所有小米 CDN 圖片網址（`mi-img.com` / `http(s)://`），僅保留離線型號、VID/PID 與功能選項資料（共 25 款）。
- **完整本機藍牙協定（不透過小米 App）**
  - **動態 SDP 服務探索**：嚴格比對完整 128-bit UUID（依序 `FD2D` → `XiaoAI` → 標準 `SPP`），不做盲目通道掃描。
  - **雙向安全驗證**：依服務自動選擇 `command_auth`（RCSP `0x50/0x51`）或 `raw_auth`（`00/01/02 pass`），採用小米 SAFER+ 128-bit 8 輪演算法；驗證失敗即關閉連線，絕不靜默降級。
  - **電池監控**：左耳、右耳、充電盒獨立電量與充電狀態顯示，選單列可切換僅圖示、最低電量或左/右電量，並可於本機記錄 7 天歷史圖表（Swift Charts）。
  - **噪音控制**：依裝置目錄自動呈現 **降噪 / 通透 / 關閉**、離散檔位按鈕、20 階滑桿（放開才送出指令）、舊版特殊模式（自適應 / 抗風噪）與新版自適應降噪開關。
  - **遊戲模式（低延遲）**：讀取與切換低延遲模式並等待耳機確認。
  - **等化器（EQ）**：依裝置目錄顯示所有音效設定檔；若型號目錄包含 profile `10`，亦提供**自訂頻段編輯器**（預覽 / 儲存 / 重設）。
  - **空間音訊**：依裝置目錄支援空間音訊開關、頭部追蹤、虛擬環繞音效、高音質/低延遲偏好、Xiaomi/Dolby 模式與場景模式。
  - **手勢設定**：依裝置目錄支援左/右耳手勢與多功能按鈕（MFB）讀取與修改。
  - **開機自動啟動（選用）**：打包成 `.app` 後透過 macOS 原生 `SMAppService` 控制。

## 建置與執行方式

環境需求：
- macOS 13.0 以上
- **僅需 macOS Command Line Tools**（Swift 5.9+），無需安裝完整 Xcode（專案已避開獨立 Command Line Tools 未內附的 `SwiftUIMacros` `@State` macro）。

### 方式一：打包成原生 `.app`（推薦）

```bash
./scripts/make_app.sh
open build/MiBudsMenuBar.app
```

也可以將 `build/MiBudsMenuBar.app` 拖入 `/Applications` 使用，並於設定中開啟「登入時自動啟動」及接收本機通知。

### 方式二：直接從原始碼執行

```bash
swift run MiBudsMenuBar
```

> 使用前請先在 macOS「系統設定 → 藍牙」中完成 Xiaomi / Redmi 耳機配對與連線，並於首次啟動時允許藍牙權限。

### 下載 Release 預先打包版本時（Gatekeeper 說明）

由於本專案採 ad-hoc 本機簽章（不含 Apple 付費開發者憑證），若從 GitHub Releases 下載 `.app` 首次開啟遭到 macOS 阻擋，可在終端機執行：

```bash
xattr -dr com.apple.quarantine /Applications/MiBudsMenuBar.app
```

## 專案結構

```text
.
├── Package.swift
├── Info.plist                    # LSUIElement=true、藍牙權限說明
├── MiBudsMenuBar.entitlements    # Sandbox + 僅限藍牙（無網路權限）
├── LICENSE                       # GNU GPL v3
├── .gitignore
├── scripts/make_app.sh           # Release 建置與 ad-hoc .app 打包腳本
└── Sources/MiBudsMenuBar/
    ├── App/                      # 應用程式進入點、StatusBarController（NSMenu + NSPanel）、偏好設定、登入項目
    ├── Protocol/                 # SAFER+、RCSP 封包、ConfigTransport、驗證、各功能編解碼
    ├── Catalog/                  # 離線裝置目錄與 func_list 能力解析
    ├── Bluetooth/                # IOBluetooth SDP 解析、RFCOMM 工作階段、BudsManager
    ├── UI/                       # SwiftUI 精簡/標準控制面板、電池圖表、設定與日誌
    └── Resources/
        └── device_catalog.json   # 已移除所有外部 URL 的純離線裝置目錄
```

## 授權與致謝

- 本專案採 **GNU General Public License v3.0 (GPL-3.0)** 開源授權，詳見 [LICENSE](LICENSE)。
- 藍牙通訊協定與 SAFER+ 實作移植自 [MiBudsClient](https://github.com/CesurPolat/MiBudsClient)（上游 SAFER+ 來源見 [LeandroPG19/Buds](https://github.com/LeandroPG19/Buds)，並參考 Gadgetbridge 與 XiaomayEarbudsWin 之協定研究）。
- 本專案為獨立開源社群作品，與小米（Xiaomi / Redmi）無任何關係。

## 相容性備註

- 已於 **REDMI Buds 8 Lite** 實機確認成功連線、完成雙向安全驗證並讀取電量與切換降噪/通透模式。
- 其他 24 款目錄內型號支援係依離線 `func_list` 與協定規格啟用，歡迎回報實測結果或發 PR 補充。
