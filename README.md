<p align="center"><img src="Icon/icon-1024.png" width="128" alt="NetScanner icon"></p>

# NetScanner

原生 macOS（SwiftUI）區域網路掃描工具：輸入網段，找出哪些 IP 在線、各自開了哪些 port，並查看本機哪些程式正在監聽或連線。

![掃描結果](docs/screenshots/results.jpg)

## 功能

- **案場工作區**：按搜尋欄旁的案場名稱，可以新增、改名或切換案場。預設案場沿用既有資料。每個案場分別保存掃描範圍、Port 偏好、最愛、已知設備、設備資料、Modbus 標籤與 SNMP 設定。切換會停止各視窗舊的監測與掃描，捨棄未儲存的設備編輯，回到新案場的主機清單。
- **案場提示**：編輯案場時可以關聯本機路由設定檔。網卡與 gateway 條件符合時列出所有候選，按確認才切換。系統路由須另行套用。未核對到相符 MAC 時不自動讀寫 SNMP 鑰匙圈，舊版僅依 IP 保存的項目保留原處。
- **網段掃描**：支援 `192.168.0.5`、`192.168.0.90-110`、`10.0.0.1-10.0.0.50`、`192.168.0.0/24`，可用逗號、空白或換行一次輸入多段（單次上限 65,536 個位址）。
- **找出在線主機**：ICMP ping（不需 root）＋ 常用 port 的 TCP 探測；有回 ARP 的主機即使擋 ping 也會列出。
- **主機資訊**：名稱（DNS／mDNS 反查）、MAC 位址、製造商（IEEE OUI 對照表），隨機（私有）MAC 會特別標示。
- **設備資料**：在「所有主機」點列尾的鉛筆、按右鍵選「編輯設備資料」，或在指令列輸入 `note .21`，直接在該列下方編輯別名、位置、資產編號、標籤、管理網址與備註。主機頁也有鉛筆按鈕。標籤可用逗號分隔或按 Return 加入。按「儲存」才會更新，清空別名會恢復原始名稱。搜尋欄可找別名、原始名稱、位置、資產編號與標籤。
- **TCP port 掃描**：預設約 50 個常用 port，也可自訂（例如 `1-1024,3389`）；會抓服務 banner（例如 `SSH-2.0-OpenSSH`、HTTP 的 `Server:`）。
- **單一視窗**：左側是主機清單，點一台進主機頁，用 Port｜SNMP｜Modbus｜Trace｜Traffic 分段切換五個工具（⌘1–5），每個工具各自執行（⌘↩）；右側設定欄只放目前工具的參數（⌥⌘I 開關）。
- **SNMP Walk**：支援 v1、v2c、v3；v3 驗證可選 MD5、SHA-1、SHA-256、SHA-512，加密可選 DES、AES-128。可從任意 OID 開始走訪，結果分頁顯示（每頁 50～500 筆）、可過濾、匯出 CSV；每台主機的 community／v3 帳密存在 macOS 鑰匙圈（Keychain）。
- **匯入 MIB 檔**：在 SNMP 設定欄匯入設備廠商的 .mib，結果會改用 MIB 的名稱、列舉值（例如 up (1)）與說明。
- **Modbus TCP**：掃描時對 502 port 讀取裝置識別（廠商、型號、版本）。在主機頁切到 Modbus：讀取 coils／discrete inputs／holding／input registers（UInt16、Int16、Hex、UInt32、Int32、Float32，32 位元可切換 word 順序）、寫入 coil 與 holding register（需先勾選確認，再經對話框確認，寫完自動讀回）、依你輸入的範圍掃描 unit ID、裝置識別。
- **Modbus 解碼比對**：讀取 Holding 或 Input Registers 後按「解碼比對」。上方選取位址，下方用原始 Hex 並列 32 或 64 位元的浮點數、有號與無號整數，顯示 Bit 15 至 Bit 0。可用箭頭逐格比較，或從右欄跳到有標籤的位址。切換手冊 0／1 起算只會改變顯示編號。資料不足時不補零。
  - 每個字母代表一個 byte。32 位元排列為 ABCD、BADC、CDAB、DCBA。64 位元對應 ABCDEFGH、BADCFEHG、GHEFCDAB、HGFEDCBA，反轉字序時會反轉全部四個 16 位元 word。
  - 比對固定使用開啟當下最近一次成功讀取的資料，不會另外連線或寫入設備。已啟動的輪詢繼續記錄，按「結束比對」回到原本的表格或趨勢。比對不套用標籤倍率或偏移，也不改變原本的格式、word 順序或讀寫位址。
- **Modbus 輪詢趨勢**：在主機頁 Modbus 工具的設定欄打開「輪詢」，執行鈕變成「開始輪詢」，每 250 ms／500 ms／1 s／5 s 用同一個連線重讀同一段位址。上方是選取位址的趨勢大圖（讀取失敗的時間點標成淡橙色），下方每個位址一列有各自縮放的小圖與最小／最大；每個位址保留最近 10,000 筆，可匯出 CSV。輪詢中不能寫入。
- **Modbus 位址標籤**：點表格的名稱欄，在設定欄幫位址取名字並設定倍率、偏移與單位（值 ＝ 原始值 × 倍率 ＋ 偏移），例如「位址 0 ＝ 溫度，×0.1 °C」。一般讀取與輪詢的表格、趨勢圖都改顯示換算後的值；標籤依主機、Unit ID 與資料表記住，CSV 會同時有原始值與換算值。
- **UDP port 掃描**：對 DNS（53）、NTP（123）、NetBIOS（137）、SNMP（161）、SSDP（1900）、mDNS（5353）送出各協定的查詢封包，有回應才列為開放。SNMP 會顯示裝置描述（sysDescr，community `public`）、SSDP 顯示 `Server:`，NetBIOS 回傳的 Windows 電腦名稱在查不到 DNS 名稱時會當作主機名稱。
- **新裝置偵測**：App 會記住看過的每台裝置（MAC 或 IP），掃描完成後把第一次出現的主機標成橙色「新」，並多一個「台新裝置」大數字可點來只看它們。第一次掃描只記錄、不標示；停止的掃描不記錄。
- **我的最愛**：主機加星號後會記住；以 MAC 位址辨識，DHCP 換了 IP 也對得上（沒有 MAC 時才用 IP）。
- **本機連線**：用 `lsof` 列出本機哪些 port 在監聽、哪些連線正在使用；可選取一列結束佔用該 port 的程式。
- **本機路由**：調整網路服務順序（決定哪張網卡負責對外），設定各服務的 DHCP／手動 IP，以及永久靜態路由（例如內部網段 `10.0.0.0/255.0.0.0` 走有線網路的 gateway、其餘走 Wi‑Fi）。底層是 `networksetup`，套用前會列出要執行的指令，再由 macOS 跳出管理員密碼框；也可以查看目前的路由表。
- **路由設定檔**：把服務順序、各服務的 IP 設定與靜態路由存成一組（例如「公司」「家裡」），一鍵切換；套用時只執行跟目前不同的指令，這台 Mac 沒有的服務會略過並提示。
- **路由設定檔自動切換**：每組路由設定檔可以設自動套用條件（網路服務，加上預設 gateway 所在網段），不需要定位權限。插拔網卡、換 Wi‑Fi 或 gateway 改變時自動比對：本機路由頁最上方顯示目前網路符合哪一組；App 在背景時跳 macOS 通知「偵測到『公司』的網路」，按「套用…」會打開本機路由頁並列出要執行的指令，再輸入管理員密碼。只會提醒、不會自己改設定，同一個網路只提醒一次。
- **Wake-on-LAN**：對有 MAC 的主機送喚醒封包（主機頁的「喚醒」、我的最愛卡片右鍵，或指令列打 `wake .20`、`wake AA:BB:CC:DD:EE:FF`）；送出後每隔幾秒 ping 一次，約 60 秒內回報是否上線。只能喚醒同一個區網、而且有開啟 WoL 的設備。
- **Traceroute**：主機頁的 Trace 工具（或指令列打 `trace .20`）用 macOS 內建的 traceroute 追路徑，不需要管理員權限。預設每 5 秒追一輪（可選 1／5／10 秒，或只跑一輪），累積每一跳的掉封包、平均與最差延遲，標出「從第幾跳開始變慢」；不回應的跳會註明通常不是斷線。點一跳看它最近每一輪的延遲。
- **SNMP 介面流量**：主機頁的 Traffic 工具（或指令列打 `traffic .2`）先讀交換器／路由器的介面清單，再每 2／5／10／30 秒讀一次各介面的流量計數器（64 位元 ifHC*；只支援 v1 的設備改用 32 位元並處理歸零），換算成即時速率。上方是選取介面的進出流量圖（標出線路速率的 80%），下方每個介面一列，依流量排序，有進、出、使用率與 5 分鐘最高；可切換 bps／Bytes/s。連線設定跟 SNMP 工具共用。
- **連線品質**：同時持續 ping 多台主機（預設監測我的最愛，指令列打 `ping .40` 再加一台），每 1／2／5 秒一次。頁面有正常／不穩／斷線台數、所有主機的延遲比較圖（滑鼠移上去看每台當下的延遲）、每台的延遲小圖與時間色帶（哪幾秒掉封包一目了然），以及選取主機的最低／平均／最高／抖動／掉封包率；保留最近 30 分鐘，可匯出 CSV。
- **過濾與匯出**：即時過濾名稱、IP、廠商、服務；匯出 CSV（Excel 可直接開啟中文）。
- **多語系**：繁體中文、简体中文、English、日本語、한국어。

| 本機連線 | 結束佔用 port 的程式 |
| --- | --- |
| ![本機連線](docs/screenshots/local-connections.jpg) | ![結束程式](docs/screenshots/end-process.jpg) |

## 系統需求

- macOS 14 Sonoma 以上，Apple Silicon 與 Intel Mac 皆可
- 從原始碼建置需要 Xcode（或 Command Line Tools）提供的 Swift 5.10 以上

## 建置與執行

```bash
git clone https://github.com/huan5678/NetScanner.git
cd NetScanner
./fetch-oui.sh      # 下載 IEEE 廠商對照表（約 6MB），只需執行一次
./build-app.sh      # 編譯 release 版並打包成 build/NetScanner.app
open build/NetScanner.app
```

### `fetch-oui.sh`

從 IEEE 官方下載 MAC 廠商對照表到 `Resources/oui.txt`。檔案不放進 git；沒有它也能建置，只是「製造商」欄會是空的。想更新對照表時重新執行即可，之後要再跑一次 `build-app.sh`。

### `build-app.sh`

```bash
./build-app.sh [universal|arm64|x86_64] [--zip] [--dmg]
```

| 參數 | 說明 |
| --- | --- |
| `universal`（預設） | 同時包含 Apple Silicon 與 Intel 的執行檔 |
| `arm64` | 只給 Apple Silicon（M 系列）Mac |
| `x86_64` | 只給 Intel Mac |
| `--zip` | 另外壓成 zip，版本取自 `Info.plist`：`NetScanner-v<版本>-AppleSilicon-M-arm64.zip`、`NetScanner-v<版本>-Intel-x86_64.zip`（universal 為 `-Universal.zip`） |
| `--dmg` | 另外做成 DMG（檔名規則同 zip，副檔名 `.dmg`）：裡面是 App 與「應用程式」資料夾捷徑，打開後拖過去就安裝 |

流程：

1. `swift build -c release --arch …`
2. 組出 `build/NetScanner.app`：放入執行檔、`Info.plist`、各語言的 `*.lproj`、`oui.txt`（若存在）
3. 由 `Icon/icon-1024.png` 產生 `AppIcon.icns`
4. 預設沿用本機可用的簽章身分，找不到時使用臨時簽章。正式發行須明確指定下列模式。
5. 加了 `--zip` 時壓成 zip、加了 `--dmg` 時做成 DMG

### 簽章轉換與 Apple 公證

- 在含更新器修正的 v0.13 原始碼上，以 `./build-app.sh arm64 --bridge --zip` 及 `./build-app.sh x86_64 --bridge --zip` 製作 v0.13.1。這一版必須使用與 v0.13 完全相同的舊憑證，無法以 Developer ID 代替。缺少正確憑證時會停止。
- 先讓過渡版成為最新版本，供舊版使用者更新。v0.13.1 只接受指定 Apple 團隊以 Developer ID Application 簽署的 NetScanner。待正式版取代過渡版後，仍在 v0.13 的使用者需手動安裝新版一次。
- 在已整合簽章腳本的 v0.14 以上原始碼上，使用 `--developer-id` 可用 Hardened Runtime 與安全時間戳記簽章，不提交公證。用 `--notarize` 會另外把程式送交 Apple，等待核准並附加及驗證公證票證。兩者都不會自動發布 GitHub Release。

首次使用時，在本機終端機執行下列指令，依安全提示輸入 Apple 專用密碼。僅需設定一次；若已有其他設定名稱，可用環境變數 `NOTARY_PROFILE` 選擇。不要將密碼加入命令列、專案或發行包。

```bash
xcrun notarytool store-credentials NetScanner --apple-id '你的 Apple 帳號' --team-id YR5U4S48F4
```

準備公開發行時，依序建置兩種架構。App 通過公證並附上票證後才建立更新 ZIP。DMG 會另行簽章、公證並附加票證。只有全部步驟成功的檔案才可上傳。

```bash
./build-app.sh arm64 --notarize --zip --dmg
./build-app.sh x86_64 --notarize --zip --dmg
```

若等待逾時，保留原檔和提交 ID。以 `scripts/notarize.sh build/NetScanner.app 提交ID` 續查原提交，成功後需從已附加票證的 App 重新封裝。DMG 續查時改傳原 DMG 路徑。不要用相同 ID 配對不同建置。

App 沒有開 App Sandbox，因為需要執行 `arp`、`lsof` 與使用 ICMP socket。第一次掃描時 macOS 會詢問「區域網路」存取權限，請允許。

### 測試

```bash
swift test
```

涵蓋網段／port 解析、ARP 與 `lsof` 輸出解析、廠商查詢、我的最愛的 key、結束程式、UDP 探測封包與回應解析、對本機的實際 TCP／UDP／ICMP 探測，以及各語言翻譯的 key 是否一致。

SNMP 測試會自動用 macOS 內建的 `snmpd` 在隨機 port 起一個測試 agent，實際驗證 v1／v2c／v3（MD5+DES、SHA+AES、只有驗證）與錯誤密碼的處理；Modbus 測試用程式內的假伺服器驗證讀寫、例外、裝置識別與 unit ID 探測。

另有幾個預設略過、會實際送出封包的測試：

```bash
NETSCAN_LIVE=1 NETSCAN_GATEWAY=192.168.1.1 swift test --filter liveUDP   # UDP：本機 mDNS 與閘道器
NETSCAN_MODBUS=192.168.1.50:502 swift test --filter liveModbus           # Modbus：唯讀，不會寫入
```

## 多語系

在選單 **NetScanner → 設定…**（⌘,）選擇介面語言，或選「跟隨系統」。變更後需要重新啟動 App（設定視窗裡有「立即重新啟動」按鈕）。也可以在 macOS「系統設定 → 一般 → 語言與地區 → App」為 NetScanner 單獨指定語言。

![日文介面](docs/screenshots/japanese.jpg)

翻譯檔在 `Resources/<語言>.lproj/Localizable.strings`。開發語言是繁體中文：程式中的字串本身就是繁中，也直接作為翻譯的 key。

新增一種語言：

1. 複製 `Resources/en.lproj` 為 `Resources/<代碼>.lproj`（例如 `fr.lproj`）並翻譯右側的文字
2. 在 `Info.plist` 的 `CFBundleLocalizations` 加上語言代碼
3. 在 `Sources/NetScanner/SettingsView.swift` 的 `languages` 加上一項
4. 在 `Tests/ScannerCoreTests/ScannerCoreTests.swift` 的 `translationsHaveSameKeys` 加上語言代碼，執行 `swift test` 確認沒有漏翻

## 從 Release 下載

到 [Releases](https://github.com/huan5678/NetScanner/releases) 依你的 Mac 下載對應的檔案（Apple 選單 → 關於這台 Mac，看「晶片」或「處理器」）：

- Apple M 系列晶片：`NetScanner-v<版本>-AppleSilicon-M-arm64.zip`
- Intel 處理器：`NetScanner-v<版本>-Intel-x86_64.zip`

### 打不開？

v0.13 與更早的舊簽章版本未經 Apple 公證。若 macOS 無法驗證來源，請先核對官方 Release 與簽章，勿移除隔離標記。更換發行憑證時，系統可能重新詢問鑰匙圈與區域網路權限。

## 注意事項

- **Modbus 寫入會直接改變設備狀態**（可能啟動或停止機器）。只對你負責且確認過位址意義的設備寫入；寫入前程式會要求勾選確認並再顯示一次要寫入的內容。
- 掃描 unit ID 時每個請求之間間隔 50 ms，沒回應的 unit 會等到逾時（2 秒），範圍大時會花一些時間。
- SNMP 的帳密存在登入鑰匙圈。App 更新後（簽章改變）第一次讀取時，macOS 會詢問是否允許 NetScanner 存取，選「永遠允許」即可。

- 請只掃描你擁有或已獲授權的網路。
- 只能取得**同一個子網段**內主機的 MAC 位址與製造商。
- 設備資料保存在這台 Mac，與原始掃描結果分開，不會附加到掃描 CSV。有 MAC 時依 MAC 辨識，換 IP 仍可找到註記。沒有 MAC 時僅依 IP 保存，日後取得 MAC 不會自動沿用僅依 IP 保存的資料。不同現場若使用相同 IP 且都沒有 MAC，請先確認設備身分。
- 管理網址只接受不含帳密的 HTTP 或 HTTPS 網址，點開啟按鈕才會交給瀏覽器。備註、網址與標籤不存入鑰匙圈，請勿填入密碼或權杖。
- UDP 只掃上面列出的 6 個 port，因為每個協定都需要專用的查詢封包。沒有回應的 UDP port 無法判斷是關閉還是被防火牆丟掉，一律不列出；回 ICMP「port unreachable」的視為關閉。
- 「本機連線」只看得到目前使用者的程式；系統服務請在終端機執行 `sudo lsof -nP -i`。
- 「結束程式」只會結束選取的那一個 PID（不像 `pkill` 會用名稱一次結束所有同名程式），且會先確認。

## 專案結構

```
Sources/ScannerCore/     掃描核心（無 UI，可單元測試）
  NetScan.swift          網段解析、ping、TCP 探測、ARP、DNS、掃描流程
  LocalSockets.swift     lsof 解析、結束程式
  Models.swift           資料結構、廠商查詢
  Sites.swift            案場識別、資料隔離及候選比對
  DeviceDetails.swift    本機設備註記、設備識別與搜尋
  UDPProbe.swift         UDP 探測（DNS、NTP、NetBIOS、SNMP、SSDP、mDNS）
  BER.swift              ASN.1 BER 編碼／解碼、OID
  SNMP.swift             SNMP v1/v2c/v3（USM 驗證與加密）、walk
  CredentialStore.swift  Keychain 存取
  Modbus.swift           Modbus TCP 讀寫、裝置識別、數值格式、輪詢趨勢、位址標籤
  RegisterPreview.swift  Modbus 暫存器唯讀快照與四種排列解碼
  Traceroute.swift       呼叫系統 traceroute、解析輸出、累積每一跳的統計
  Traffic.swift          IF-MIB 介面清單、流量計數器讀取與速率換算
Sources/NetScanner/      SwiftUI App
Resources/*.lproj        翻譯檔
Icon/icon-1024.png       App 圖示原圖
docs/spec/               功能規格（SNMP Walk、Modbus TCP）
```
