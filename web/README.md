# MiBuds Web（PWA 離線網頁版）

託管於 **GitHub Pages**、採用 **Android Material 3** 風格的開源離線網頁控制器。透過 **Chromium Web Serial API（藍牙 RFCOMM）** 直接與 Xiaomi / Redmi 耳機通訊，不經過小米伺服器，加入主畫面後即可完全離線開啟。

> **100% 開源（GPL-3.0）· 100% 離線 PWA · 零追蹤 / 零外部 CDN**

## 特色功能

- **Android Material 3 設計 + RWD 響應式介面**：手機單欄大按鈕好點擊，電腦/平板自動展開為雙欄卡片配置，支援系統淺色/深色模式。
- **五檔配色主題**（預設為**淺藍**）：
  - 淺藍（Sky）、薄荷（Mint）、薰衣草（Lavender）、暖橘（Peach）、霧灰（Slate），切換即時生效並儲存於本機。
- **電量監控**：圓形進度環獨立顯示 **左耳 / 右耳 / 充電盒** 電量與充電狀態（`⚡`）。
- **噪音控制**：大面積按鈕切換 **降噪 / 通透 / 關閉**，依裝置目錄自動提供離散檔位按鈕、20 階滑桿、舊版特殊模式（自適應 / 抗風噪）與新版自適應降噪開關。
- **控制手勢編輯**：依耳機型號自動列出支援的手勢（按一下、按兩下、三下、長按、捏按、滑動、MFB 多功能按鈕），直接下拉修改並寫入耳機驗證。
- **PWA 離線安裝**：內建 `manifest.webmanifest` 與離線優先 `sw.js`，所有 SVG 圖示、CSS、JS、離線裝置目錄皆快取於本機，加到主畫面後無網路也能開啟。
- **離線展示模式**：內建虛擬耳機（REDMI Buds 8 Lite / Redmi Buds 6 Pro / Xiaomi Buds 3），在 Safari / iOS 或未連線耳機時也能體驗完整介面。

## 瀏覽器支援說明

| 平台 / 瀏覽器 | 藍牙直接控制 | 離線安裝 / 展示模式 |
| --- | --- | --- |
| **Android Chrome / Chromium** | 支援（Web Serial RFCOMM） | 支援 |
| **桌面版 Chrome / Edge / Brave** | 支援（Web Serial RFCOMM） | 支援 |
| **Safari / iOS（WebKit）** | 暫不支援（WebKit 未開放藍牙串列 API） | 支援（可瀏覽與體驗展示模式） |

> 藍牙連線前請先於系統「藍牙設定」完成耳機配對與連線，再於網頁點擊「連線耳機」。

## 專案結構（模組化多檔案）

```text
web/
├── index.html                  # 主頁面入口
├── manifest.webmanifest        # PWA 加入主畫面設定
├── sw.js                       # 離線優先 Service Worker
├── assets/
│   ├── icon.svg                # 向量圖示
│   ├── icon-192.png            # PWA 圖示 (192×192)
│   └── icon-512.png            # PWA 圖示 (512×512)
├── data/
│   └── device_catalog.json     # 純離線、已移除所有外部 URL 的裝置目錄
├── styles/
│   ├── tokens.css              # Material 3 設計 Token（圓角、陰影、字體、間距）
│   ├── themes.css              # 五檔配色主題 + 自動深色模式
│   └── app.css                 # RWD 排版與元件樣式
└── js/
    ├── app.js                  # 主應用狀態與事件控制
    ├── protocol/
    │   ├── safer-plus.js       # SAFER+ 128-bit 8 輪驗證演算法
    │   ├── rcsp.js             # RCSP 封包組裝 / 串流重組 / 身分識別 TLV
    │   ├── transport.js        # 序列化交易與狀態確認（含 FF/0034 延伸欄位）
    │   ├── auth-command.js     # MIUI FD2D 雙向驗證（0x50/0x51）
    │   ├── auth-raw.js         # XiaoAI / SPP 雙向驗證（00/01/02 pass）
    │   ├── battery.js          # 電量解碼（0xFF 未知 / >=128 充電中）
    │   ├── noise.js            # 噪音控制能力與指令編解碼
    │   └── gestures.js         # 手勢 / MFB 編解碼
    ├── catalog/
    │   ├── catalog.js          # 離線目錄載入
    │   └── capabilities.js     # 依裝置 func_list 解析能力
    ├── transport/
    │   ├── web-serial.js       # Chromium Web Serial API 藍牙 RFCOMM 傳輸
    │   └── demo-device.js      # 離線展示模式虛擬耳機
    └── ui/
        ├── icons.js            # 內聯 SVG 圖示（零外部請求）
        ├── theme.js            # 五色主題切換
        ├── storage.js          # 本機偏好設定
        └── renderer.js         # 電量環、噪音控制、手勢編輯卡片渲染
```

## 啟用 GitHub Pages 與推送 `web-version` Tag

本倉庫已內建 `.github/workflows/pages.yml`：

1. 在 GitHub 倉庫頁面前往 **Settings → Pages**。
2. 在 **Build and deployment → Source** 選擇 **GitHub Actions**。
3. 在終端機將變更提交並加上 `web-version` tag 推送：

```bash
cd /Users/r-beechen/Downloads/MiBudsClient-main/macos-swift
git add web .github/workflows/pages.yml
git commit -m "Add Material 3 offline PWA web version"
git push origin main
git tag -a web-version -m "MiBuds Web (Material 3 PWA) initial version"
git push origin web-version
```

推送後 GitHub Actions 會自動將 `web/` 發佈到你的 GitHub Pages 網址（例如 `https://rbeechen.github.io/MiBudsMenuBar/`）。

## 授權與致謝

- 採用 **GNU GPL v3** 開源授權。
- 藍牙通訊協定與 SAFER+ 演算法移植自 [MiBudsClient](https://github.com/CesurPolat/MiBudsClient)（上游 SAFER+ 來自 [LeandroPG19/Buds](https://github.com/LeandroPG19/Buds)）。
- 獨立開源社群專案，與小米（Xiaomi / Redmi）無任何關係。
