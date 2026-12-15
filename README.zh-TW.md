<p align="center"><img src="Icon/icon-1024.png" width="96" alt="NetScanner"></p>

# NetScanner

[English](README.md) · **繁體中文** · [下載最新版](https://github.com/huan5678/NetScanner/releases/latest) · [回報問題](https://github.com/huan5678/NetScanner/issues/new)

NetScanner 是為網管與現場工程師設計的原生 macOS 區網掃描與診斷工具。你可以在同一個視窗管理不同案場的設備、追蹤斷線、用 SNMP 查看交換器流量，以及比對 Modbus TCP 暫存器讀值。

**macOS 14 以上** · Apple Silicon 與 Intel · 繁體中文、簡體中文、英文、日文、韓文

![兩個案場使用相同網段，工具列選單列出符合的案場，主機清單保留目前案場的設備名稱和位置](docs/screenshots/sites-zh-Hant.jpg)

*兩座工廠都使用 192.168.1.0/24。選單會列出符合目前網路的案場，由你確認要開啟哪一份設備清單。本文截圖均使用示範資料。*

## 下載與更新

前往 [GitHub Releases](https://github.com/huan5678/NetScanner/releases/latest)，展開 **Assets**。不確定機型時，打開 Apple 選單 →「關於這台 Mac」。

| 你的 Mac | 選擇檔名結尾 |
| --- | --- |
| 「晶片」顯示 Apple M 系列 | `AppleSilicon-M-arm64.dmg` |
| 「處理器」顯示 Intel | `Intel-x86_64.dmg` |

打開 DMG，將 **NetScanner** 拖到「應用程式」。也可以解壓縮同架構的 ZIP，再將 App 移到「應用程式」。[v0.14 正式版](https://github.com/huan5678/NetScanner/releases/tag/v0.14) 已使用 Developer ID 簽章並通過 Apple 公證。

> **從 v0.13 或更早版本升級**　因發行憑證已更換，請結束舊版，手動安裝最新版一次。使用 v0.13.1 過渡版或更新正式版，可從「NetScanner → 檢查更新…」選擇「更新並重新開啟」。

## 第一次使用

1. **確認案場。** 查看搜尋欄旁的案場名稱。第一次開啟可直接使用「預設案場」，升級時原有資料也會保留在這裡。
2. **找出設備。** 在「所有主機」確認網段後按 Return。若 macOS 詢問「區域網路」權限，請允許。已知設備 IPv4 位址時，可按 **⌘K** 直接開啟主機，不必先掃描整個網段。
3. **從結果選下一步。** 點「台有 SNMP」或「台有 Modbus」篩選設備。按兩下主機列開啟工具，點列尾鉛筆可編輯設備資料。

請只在你擁有或獲授權維護的網路使用。介面語言可在「NetScanner → 設定…」（⌘,）變更，重新開啟 App 後生效。

## 現場工作流程

### 兩個案場都有同一個 IP

一廠的 `192.168.1.21` 是「一號產線 PLC」，二廠的同一個位址卻是「包裝線電表」。從工具列新增案場後，分別保存網段、連接埠偏好、最愛、已知設備、註記與 Modbus 標籤。即使重新命名案場，紀錄也會保留。

按列尾鉛筆或在指令列輸入 `note .21`，就能填入別名、位置、資產編號、標籤、管理網址與備註。之後可用「產線一」或資產編號搜尋。清除別名會恢復原始主機名稱。

**切換案場前，請先儲存設備資料。** 切換案場會停止所有視窗的掃描與監測，捨棄未儲存的設備編輯。關聯路由設定檔只用來提示候選案場，套用系統路由仍須另外確認。

<details>
<summary>查看設備編輯畫面與資料保存方式</summary>

![在 .21 下方編輯別名、位置、資產編號、管理網址、標籤與備註](docs/screenshots/device-editor-zh-Hant.jpg)

- 設備註記保存在這台 Mac，掃描結果 CSV 不含這些註記。管理網址只接受不含帳密的 HTTP 或 HTTPS，點選才會開啟。請勿在註記或網址存放密碼與權杖。
- 同一案場內，設備換 IP 後仍可用相同 MAC 找回註記。拿不到 MAC 時，註記只依 IP 保存。日後取得 MAC 時，App 不會自動把 IP 註記轉給該設備。
- SNMP 連線設定依案場與設備區分。只有目前觀測到的 MAC 與設備身分相符時，App 才會讀寫 macOS 鑰匙圈。舊版只依 IP 儲存的項目仍留在原處。

</details>

### 比對施工前後的設備變化

掃描後按「儲存快照」，命名為「施工前」。驗收時再儲存一份，從「掃描快照」選取同一案場的兩筆紀錄。每一列左右並排顯示前後資料。點變更台數篩選，再用名稱、IP 或 MAC 搜尋，按「匯出差異 CSV」只會匯出目前顯示的項目。「查看歷史」可依 MAC 或 IP 回查已儲存快照的首次和最後觀測時間。

同一個唯一的 MAC 換了 IP 會列為位址變更。同 IP 換了 MAC 則保留兩筆資料供確認。兩次範圍或條件不同、中途停止、無法取得 ARP 或只重查最愛時，未配對的設備會列為「無法判定」。「未再出現」只代表該次沒有觀測到設備。

快照保存在這台 Mac 的 Application Support 目錄，包含設備名稱、別名、位址、製造商與觀測到的連接埠編號。快照不含備註、管理網址、服務回應原文或帳密。匯出的設備清單仍屬內部資料，請妥善保管。

### 找出哪些設備同時斷線

把閘道器、交換器和需要追蹤的設備加入「我的最愛」，再開啟「連線品質」。先比較各列時間色帶，看看掉封包是否集中在同一時段，再點選主機查看延遲、抖動與掉封包率。

![連線品質以時間色帶對照六台主機，核心交換器不穩，PLC-B 斷線](docs/screenshots/quality-zh-Hant.jpg)

- **即時** 每 1、2 或 5 秒取樣，可匯出最近 30 分鐘的 CSV。
- **歷史** 將各設備與預設路由放在同一條時間軸。選取設備可查看監測時間、失聯時長、區段平均延遲並加入現場註記。斜線代表未監測，含暫停、休眠、App 未執行及缺少取樣的期間，均不計入正常或失聯時間。
- **事件** 合併 5 秒內的失聯，展開後可查閱各台恢復時間。路由變更與失聯時間相近時，仍須另行確認原因。
- **監測設定** 可逐台開啟重要設備通知。拒絕通知權限仍可查閱歷史。啟用選單列後，關閉主視窗仍會監測，選「結束 NetScanner」才停止。未啟用時關閉最後一個視窗仍會結束 App。
- 歷史依案場保存在本機，預設保留 30 天，可改為 7 或 90 天。清除歷史會移除本案場的監測紀錄與歷史註記，保留我的最愛和設備備註。
- **Trace** 比較每一跳的延遲與封包遺失。若中間某一跳沒有回應，但後續各跳與終點正常，單靠這筆缺值無法判定斷線。
- **Traffic** 透過 SNMP 查看交換器各介面的進出速率、使用率與最近 5 分鐘最高值。可選 2、5、10 或 30 秒取樣，切換 bps 或 Bytes/s。
- **埠位面板** 優先採用交換器提供的對應，從介面名稱推估的埠位會標明來源。可用「校正埠位」對照機身調整排列，依案場與設備儲存在本機。無法確認唯一埠號的介面仍可從「表格」查看。
- **需注意** 會篩出連線中斷、近期恢復、讀取失敗或有錯誤與丟棄的介面。數字只計入最近 5 分鐘的有效增量，「—」表示資料不足。事件時間是 App 觀測到變化的時間。

### 服務連線走哪張網卡？

打開「網路診斷」，選「編輯」或「新增清單」。各案場分開保存清單，可指定單一 IPv4 目標、TCP 連接埠、ICMP 延遲門檻和獨立的 DNS 名稱。預設不填入任何外部目標。離線清單會略過閘道檢查，DNS 名稱留白就不會呼叫系統解析器。

按「開始檢查」後，可分別查看預設路由與目標出口。綠色實線表示已建立 TCP 連線且來源位址能唯一對應網卡，灰色虛線表示推估，橙色點線表示證據不足，例如 VPN 與其他網卡並存且無法確認出口。TCP 通過只代表連線成功。點選項目查看時間、耗時、條件和建議，或將本次結果匯出為 CSV。診斷不會修改路由。

### 電表或 PLC 讀值與面板對不上

讀取 Holding 或 Input Registers 後，按「解碼比對」。上方選取起始位址，下方會並列四種位元組排列。圖中的 `CC41 0000` 按 **BADC** 解讀為 Float32 時得到 **25.5**。請對照設備手冊與面板讀值確認格式。

![位址 101 的原始資料並列四種解碼結果，下方顯示 Bit 15 到 Bit 0](docs/screenshots/decode-zh-Hant.jpg)

比對使用開啟當下最近一次成功讀取的資料，不額外連線或寫入。切換手冊編號的 0／1 起算只會改變顯示，通訊位址保持不變。已啟動的輪詢會繼續記錄。

> **寫入前請確認設備、Unit ID、資料表和位址。** 寫入 Coil 或 Holding Register 會直接改變設備狀態，可能啟停機器。App 要求二次確認，寫完會自動讀回。輪詢期間禁止寫入。

### 將點位設定套用到另一台電表

在 **Modbus → 點位範本** 打開來源選單，匯入 [UTF-8 CSV 範例](docs/modbus-template.csv)，或選用目前設備、Unit ID 與資料表的標籤。沒有指定格式的舊標籤會沿用目前的讀取格式。從分享選單可將範本命名並儲存在本案場，或匯出 CSV。

選擇目標設備及 Unit ID，點選衝突列，左右核對現況與範本。僅對要取代的項目勾選「改用範本」。無效列會略過。「套用」只更新本機顯示設定，「取消」會捨棄預覽。請讀取對應的資料表與位址範圍查看結果。

CSV v1 請保留範例標題列。`base` 可填 0 或 1，從 1 起算的 101 對應設備位址 100。每個點位須完整落在 0～65535 內且不可重疊。16 位元使用 `AB`，位元資料表使用 `UInt16` 和 `AB`。上限為 2 MB、10,000 筆。範本不含連線資料或 Unit ID，與輪詢歷史 CSV 格式不同。

<details>
<summary>查看 Modbus 格式、趨勢與換算規則</summary>

- 一般讀取支援 Coils、Discrete Inputs、Holding Registers 與 Input Registers。可顯示 UInt16、Int16、Hex、UInt32、Int32 或 Float32。也可查看裝置識別與查詢 Unit ID。
- 解碼比對並列 32／64 位元浮點數、有號與無號整數。每個字母代表一個 byte。32 位元排列為 ABCD、BADC、CDAB、DCBA，64 位元為 ABCDEFGH、BADCFEHG、GHEFCDAB、HGFEDCBA。資料不足時不補零。
- 位址標籤依案場、設備、Unit ID 與資料表保存。一般讀值和趨勢圖使用「原始值 × 倍率 ＋ 偏移」，解碼比對則使用原始資料。
- 輪詢間隔可選 250 ms、500 ms、1 秒或 5 秒。每個位址保留最近 10,000 筆，CSV 包含原始值與換算值。

</details>

### 製作客戶驗收報告

先在工具列選擇案場，儲存掃描快照。完成網路診斷、Modbus 讀取或 Traffic 監測後，按「保存驗收結果」將副本留在本機。連線品質使用所選 IP 在本案場保留的取樣區段。預覽與匯出只讀本機資料，不會向設備發送請求。

開啟「工程驗收」，選擇施工前、完工快照、檢測結果和章節，再編輯驗收條件。只有一份快照也能製作設備清單。缺少觀測、不完整的比對及未填妥的人工檢查均不計為通過。Modbus 請選取要驗收的點位，依顯示單位設定上下限。

預覽和 PDF 的系統文字會跟隨目前介面語言，即使檢測結果是在其他語系下保存也適用。專案名稱、設備別名、快照名稱與工程備註保留輸入原文。

按「遮蔽核對」再儲存 PDF。預設遮蔽 IP、MAC 與設備名稱。請自行核對檢測人員、專案名稱、自訂文字、工程備註和 Logo，勿填入帳密。報告不會讀取鑰匙圈的連線密鑰。原始紀錄仍以未遮蔽狀態保存在本機。

## 工具與快捷鍵

在主機頁用 **⌘1–5** 切換 Port、SNMP、Modbus、Trace、Traffic。**⌘Return** 執行目前工具，**⌥⌘I** 顯示或隱藏設定欄。下列指令輸入在「所有主機」的指令列。

| 操作 | 指令或快捷鍵 |
| --- | --- |
| 開啟主機，或直接編輯其註記 | `open .21`、`note .21` |
| 加入連線品質監測，或查看路徑 | `ping .21`、`trace .21` |
| 查看交換器的 SNMP 資料或介面流量 | `snmp .2`、`traffic .2` |
| 重新掃描、只重掃最愛、停止目前工作 | ⌘R、⇧⌘R、⌘. |
| 加入或移除最愛、匯出主機清單 | ⌘D、⇧⌘E |

`.21` 會取目前範圍第一個 IPv4 位址的前三段補齊。跨網段時請用完整 IP。`ping`、`traffic` 等指令會立刻啟動工具。想先確認設備時，請用 `open`。

<details>
<summary>其他工具與結果判讀</summary>

- **區網掃描** 支援單一 IPv4、位址範圍及 CIDR，可混合多段，單次上限 65,536 個位址。首次完整掃描建立已知清單，之後才標示新裝置。中途停止的掃描不更新已知清單。
- **MAC 與製造商** 通常只在本機直連的子網段可見。跨路由或 VPN 可能缺少資料。若同網段也完全看不到 MAC，請檢查「系統設定 → 隱私權與安全性 → 區域網路」。
- **Port** 支援自訂 TCP 連接埠和服務資訊。UDP 檢查涵蓋 DNS、NTP、NetBIOS、SNMP、SSDP 和 mDNS。沒有回應無法證明連接埠已關閉。
- **SNMP Walk** 支援 v1、v2c、v3，可指定起始 OID、匯入廠商 MIB、篩選並匯出 CSV。v3 支援 MD5、SHA-1、SHA-256、SHA-512 驗證和 DES、AES-128 加密。
- **本機連線** 顯示目前使用者的監聽與連線程序。確認後只會結束選取的 PID。
- **本機路由** 可儲存網路服務順序、DHCP／手動 IP 和永久靜態路由。套用前會列出變更，並由 macOS 要求管理員授權。
- **Wake-on-LAN** 可喚醒同區網內已啟用此功能且已知 MAC 的設備。送出後最多約 60 秒內檢查是否上線。

</details>

## 從原始碼建置

需要 macOS 14 以上和提供 Swift 5.10 以上的 Xcode 或 Command Line Tools。一般使用者可直接[下載安裝檔](https://github.com/huan5678/NetScanner/releases/latest)。

```bash
git clone https://github.com/huan5678/NetScanner.git
cd NetScanner
./fetch-oui.sh
./build-app.sh
open build/NetScanner.app
```

`fetch-oui.sh` 從 IEEE 下載製造商對照表至 `Resources/oui.txt`。省略此步仍可建置，但製造商欄會缺少資料。App 未啟用 App Sandbox。預設建置 Universal App，使用本機可用的簽章身分，找不到時才使用臨時簽章。

<details>
<summary>開發、測試與翻譯</summary>

- [ScannerCore](Sources/ScannerCore/) 負責網路與通訊邏輯，[NetScanner](Sources/NetScanner/) 是 SwiftUI 介面。另見 [UI 設計規格](DESIGN.md) 與 [測試案例](Tests/ScannerCoreTests/)。
- 執行 `swift test`。測試使用本機回送、測試用 SNMP agent 和模擬 Modbus 伺服器。需要現場設備的 `liveUDP` 與 `liveModbus` 預設略過。可用 [QA 腳本](scripts/qa-run.sh) 建置獨立的截圖版。
- 繁體中文是開發語言。新增語系時，複製 [英文翻譯檔](Resources/en.lproj/Localizable.strings)，翻譯等號右側，再更新 [Info.plist](Info.plist)、[SettingsView.swift](Sources/NetScanner/SettingsView.swift) 和 [translationsHaveSameKeys 測試](Tests/ScannerCoreTests/ScannerCoreTests.swift)。

</details>

<details>
<summary>維護者專用 · 簽章、Apple 公證與發行封裝</summary>

[建置腳本](build-app.sh) 支援 `universal`、`arm64`、`x86_64`。使用 `--zip` 產生更新包，`--dmg` 產生拖曳安裝映像。`--developer-id` 只簽章，不送交公證。舊版的 `--bridge` 僅供從含更新器修正的 [過渡版原始碼](https://github.com/huan5678/NetScanner/tree/v0.13.1) 建立 v0.13.1 過渡版。

建置腳本會核對本專案的 Apple Team ID。首次設定時，使用下列指令並在安全提示中輸入 Apple 專用密碼。已有設定可用 `NOTARY_PROFILE` 指定鑰匙圈設定名稱。請勿把密碼放入命令列、專案或發行包。

```bash
xcrun notarytool store-credentials NetScanner --apple-id '你的 Apple 帳號' --team-id YR5U4S48F4
```

以下兩個指令會將 App 和 DMG 送交 Apple 公證。請依序執行，等第一個完成再開始下一個。

```bash
./build-app.sh arm64 --notarize --zip --dmg
./build-app.sh x86_64 --notarize --zip --dmg
```

[公證腳本](scripts/notarize.sh) 會附加並驗證票證。若逾時，保留原檔並執行 `scripts/notarize.sh build/NetScanner.app 提交ID` 續查，DMG 請改用原 DMG 路徑。核准後須用已附加票證的 App 重新封裝。腳本不會自動發布 GitHub Release。

</details>
