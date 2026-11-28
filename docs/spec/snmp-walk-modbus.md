# 規格：SNMP Walk 與 Modbus TCP 工具

| 項目 | 內容 |
| --- | --- |
| 狀態 | 已實作（commit `64b8c89`），本文件描述目前的行為 |
| 適用版本 | NetScanner v0.2（尚未發布） |
| 相關程式 | `Sources/ScannerCore/{BER,SNMP,CredentialStore,Modbus}.swift`、`Sources/NetScanner/{SNMPWalkView,ModbusView}.swift` |
| 測試 | `Tests/ScannerCoreTests/{SNMPTests,ModbusTests}.swift` |

## 1. 背景與目標

NetScanner 目前能找出網段內的主機與開放的 TCP／UDP port，但對於網路設備與工控設備，使用者還需要：

1. **讀出 SNMP 設備的管理資訊**（系統資訊、介面、IP 表等），且要支援企業環境常用的 SNMPv3。
2. **辨識並操作 Modbus TCP 設備**（PLC、電表、閘道器），包含讀取與寫入暫存器、找出閘道器後方的 unit ID。

### 目標

- 在掃描結果中對主機按右鍵即可開啟 SNMP Walk 或 Modbus 工具；也能從選單「工具」開啟並手動輸入主機。
- SNMP 支援 v1、v2c、v3（驗證與加密），每台主機的連線設定存進 Keychain。
- Modbus 支援讀取、寫入（含多重確認）、unit ID 掃描與裝置識別；掃描時自動辨識 502 port 的設備。

### 非目標

- 不解析 MIB 檔；只內建常用 MIB-II 名稱。
- 不支援 SNMP Set、Trap／Inform 接收。
- 不支援 SNMPv3 的 AES-192／AES-256（非 RFC 標準的延伸）與 SHA-224／SHA-384。
- 不支援 Modbus RTU（序列埠）與 Modbus over UDP；只支援 Modbus TCP。
- 不支援 Modbus FC 22／23（mask write、read/write multiple）等較少用的功能碼。

## 2. 使用者情境

| # | 身分 | 情境 | 期望 |
| --- | --- | --- | --- |
| U1 | 網管人員 | 掃到一台交換器，想看它的介面清單 | 右鍵 → SNMP Walk → 起始 OID 選 `interfaces` → 看到 ifDescr、ifOperStatus 等 |
| U2 | 網管人員 | 公司設備只開 SNMPv3（SHA + AES） | 輸入使用者與兩組密碼即可 walk；下次開同一台不用再輸入 |
| U3 | 網管人員 | 密碼打錯 | 看到「SNMPv3 驗證密碼或演算法不對」這類可理解的錯誤，而不是只顯示逾時 |
| U4 | 工控工程師 | 想知道網段裡哪些是 Modbus 設備、什麼型號 | 一般掃描就看到 `502/tcp Modbus — 廠商 型號 版本` |
| U5 | 工控工程師 | Modbus 閘道器後面接了多台 RTU 設備 | 輸入 unit ID 範圍（如 `1-247`）掃描，列出有回應的 unit，點選即可使用 |
| U6 | 工控工程師 | 需要讀電表的 Float32 數值 | 讀 holding registers，格式選 Float32，必要時切換 word 順序 |
| U7 | 工控工程師 | 需要修改一個設定值 | 輸入位址與值 → 勾選確認 → 對話框再確認 → 寫入後自動讀回顯示 |

## 3. 功能需求：SNMP Walk

### 3.1 開啟方式

- 結果／我的最愛分頁的主機列或其 port 子列按右鍵 →「SNMP Walk…」：帶入該主機 IP 與 Keychain key（主機的 `favoriteKey`：有 MAC 用 MAC，否則 `ip:<IP>`）。
- 選單「工具 → SNMP Walk…」（⇧⌘1）：開啟空白視窗，手動輸入主機。
- 每個視窗是獨立的 `WindowGroup`，可同時開多台主機。

### 3.2 設定欄位

| 欄位 | 預設 | 說明 |
| --- | --- | --- |
| 主機 | 來源主機 IP | 必須是 IPv4；改變時若 Keychain 有該 IP 的設定則自動帶入 |
| Port | 161 | |
| 版本 | v2c | v1／v2c／v3 |
| Community | `public` | v1／v2c 使用，SecureField |
| 使用者 | 空 | v3 必填 |
| 驗證 | 無 | 無／MD5／SHA-1／SHA-256／SHA-512；密碼至少 8 字元 |
| 加密 | 無 | 無／DES／AES-128；需先設定驗證，密碼至少 8 字元 |
| Context | 空 | v3 contextName |
| 起始 OID | `1.3.6.1.2.1`（mib-2） | 可從「常用」選單選：mib-2、system、interfaces、ifXTable、ipAddrTable、host、enterprises |
| 記住在 Keychain | 開 | walk 成功（至少一筆）後才儲存 |

### 3.3 走訪行為

- v1 使用 GetNext；v2c／v3 使用 GetBulk（non-repeaters = 0，max-repetitions = 25）。
- 停止條件（任一成立）：回傳 OID 不在起始 OID 子樹內、值為 `endOfMibView`、回傳 OID 沒有大於上一筆（防止設備錯誤造成無限迴圈）、達到 10,000 筆、使用者按「停止」、v1 回傳 `noSuchName`。
- 每次請求逾時 1.5 秒、重送 2 次；回應以 request-id（v3 為 msgID）比對，遲到的舊回應丟棄。
- 結果邊收邊顯示，每 200 筆更新一次表格。

### 3.4 結果顯示

| 欄位 | 內容 |
| --- | --- |
| 名稱 | 內建 MIB-II 名稱取最長相符前綴，其餘接 `.x`，例如 `ifDescr.3`；找不到則顯示數字 OID |
| OID | 數字 OID |
| 型別 | INTEGER、OCTET STRING、OID、IpAddress、Counter32、Gauge32、TimeTicks、Opaque、Counter64、noSuchObject 等 |
| 值 | 可列印字串直接顯示；6 byte 二進位顯示為 MAC（`00:1B:…`）；其他二進位以 hex 顯示；TimeTicks 顯示為 `1d 01:00:01.23`；OID 值也轉成名稱 |

- 下方可過濾（比對 OID、名稱、值），可匯出 CSV（UTF-8 BOM）。
- 「忘記這台的設定」刪除該主機的 Keychain 項目並恢復預設值。

### 3.5 SNMPv3 安全處理（USM）

| 項目 | 規格 |
| --- | --- |
| 引擎探索 | 第一次請求前送出未驗證、reportable 的空 GET，從 Report 取得 engineID、engineBoots、engineTime |
| 金鑰 | RFC 3414 A.2：密碼重複至 1 MB 後雜湊，再以 engineID localize；加密金鑰使用驗證演算法的雜湊 |
| 驗證 | HMAC-MD5-96、HMAC-SHA-96（RFC 3414）、HMAC-SHA-256-192、HMAC-SHA-512-384（RFC 7860） |
| 加密 | DES-CBC（RFC 3414 8.1.1，salt = boots + 計數器）、AES-128-CFB（RFC 3826，IV = boots + time + 64 位元 salt） |
| 回應驗證 | 有驗證旗標的回應重新計算 HMAC 比對，不符即報錯 |
| 時間窗 | 收到 notInTimeWindow 報告時以報告中的時間更新並重試一次 |
| 錯誤對應 | usmStats 報告轉成可讀訊息：不支援的安全等級、使用者不存在、驗證密碼或演算法不對、加密密碼或演算法不對 |

### 3.6 憑證儲存

- 使用 macOS 登入鑰匙圈的一般密碼項目：service `local.netscanner.snmp`，account 為主機 key，內容為 `SNMPCredentials` 的 JSON（含密碼）。
- App 簽章改變（更新版本）後第一次讀取時，macOS 會詢問是否允許存取。

## 4. 功能需求：Modbus TCP

### 4.1 掃描整合

- 預設 TCP port 清單加入 502（Modbus）。
- 502 開放時，依序對 unit 255、1、0 送 Read Device Identification（basic），取得廠商、產品代碼、版本作為 banner；若都沒有識別資料但有正常或例外回應，banner 為 `Modbus`。

### 4.2 開啟方式

- 主機右鍵 →「Modbus…」，或選單「工具 → Modbus…」（⇧⌘2）。

### 4.3 連線設定

| 欄位 | 預設 | 說明 |
| --- | --- | --- |
| 主機 | 來源主機 IP | IPv4 |
| Port | 502 | |
| Unit ID | 1 | 0～255，使用者自行輸入或從 unit ID 掃描結果點選 |

連線為持續的 TCP 連線，逾時 2 秒；逾時或回應格式錯誤後斷線，下一次請求自動重連。回應以 transaction ID 比對。

### 4.4 讀取

| 資料表 | 功能碼 | 單次上限 |
| --- | --- | --- |
| Coils | FC 1 | 2000 |
| Discrete Inputs | FC 2 | 2000 |
| Holding Registers | FC 3 | 125 |
| Input Registers | FC 4 | 125 |

- 位址為 0 起算的協定位址（不是 40001 這類文件編號）。
- 顯示格式（registers）：UInt16、Int16、Hex、UInt32、Int32、Float32；32 位元格式每兩個 register 一列，可切換「低位 word 在前（CDAB）」。
- 結果表格：位址、原始值（hex）、值。切換格式不需重新讀取。

### 4.5 寫入

| 目標 | 一個值 | 多個值 | 上限 |
| --- | --- | --- | --- |
| Coils | FC 5 | FC 15 | 1968 |
| Holding Registers | FC 6 | FC 16 | 123 |

- 值的輸入：逗號或空白分隔；register 可用十進位、`0x` 十六進位、-32768～65535（負數以二補數寫入）；coil 只接受 0／1。
- 安全流程：
  1. 必須先勾選「我了解寫入會直接改變設備狀態」，「寫入…」按鈕才會啟用。
  2. 按下後顯示確認對話框，列出主機、unit、資料表、位址範圍、值（最多列出 20 個），預設按鈕為「取消」。
  3. 寫入成功後自動以相同範圍讀回並顯示，同時取消勾選，下次寫入需重新勾選。
- 設備回傳的寫入確認必須與請求一致，否則視為錯誤。

### 4.6 Unit ID 掃描

- 使用者輸入範圍，例如 `1-247`、`1-10, 247`（0～255，自動去除重複）。
- 每個 unit 讀 holding register 0（1 個）：正常回應 →「有回應」；例外 10／11（閘道器找不到路徑／後方裝置沒回應）或逾時 → 不列出；其他例外 →「例外 N（裝置存在）」。
- 每個請求之間間隔 50 ms；可隨時停止；點選結果即設為目前的 Unit ID。

### 4.7 裝置識別

- FC 0x2B／0x0E，read code 1（basic），支援「還有更多」分段回應（最多追 8 次）。
- 顯示廠商（物件 0）、產品代碼（物件 1）、版本（物件 2）。

### 4.8 例外訊息

| 代碼 | 顯示 |
| --- | --- |
| 1 | 裝置不支援這個功能碼 |
| 2 | 位址不存在 |
| 3 | 數值或數量不合法 |
| 4 | 裝置內部錯誤 |
| 5 | 已接受，處理中 |
| 6 | 裝置忙碌中 |
| 8 | 記憶體同位檢查錯誤 |
| 10 | 閘道器找不到路徑 |
| 11 | 閘道器後方的裝置沒有回應 |

## 5. 非功能需求

| 類別 | 需求 |
| --- | --- |
| 效能 | 本機測試 agent 上，walk 10,000 筆在 6 秒內完成；UI 分批更新不卡頓 |
| 執行緒 | SNMP 與 Modbus 的網路 I/O 在背景執行緒進行，UI 不阻塞；同一個 Modbus 視窗同時只執行一個動作 |
| 安全 | 密碼只存在 Keychain，不寫入 UserDefaults 或檔案；SNMPv3 回應驗證簽章；Modbus 寫入需兩段確認 |
| 多語系 | 所有介面文字與錯誤訊息提供繁中、简中、English、日本語、한국어；翻譯 key 一致性由測試檢查 |
| 相容性 | macOS 14 以上，arm64 與 x86_64 |

## 6. 驗收標準

| # | 標準 | 驗證方式 |
| --- | --- | --- |
| A1 | BER 整數、長度、OID（含多位元組子識別碼）編碼與規格一致，解碼可還原 | `berEncodesIntegersLengthsAndOIDs` |
| A2 | SNMPv3 金鑰 localization 符合 RFC 3414 附錄 A.3（MD5、SHA-1） | `usmKeyLocalizationMatchesRFC3414` |
| A3 | 對實際 net-snmp agent：v2c get／walk、v1 walk 結果與 v2c 相同、OID 嚴格遞增且在子樹內、筆數上限生效 | `snmpAgainstRealAgent`（自動啟動 macOS 內建 snmpd） |
| A4 | 對實際 agent：v3 SHA+AES、MD5+DES、只有 SHA 驗證皆可 get 與 walk | 同上 |
| A5 | 錯誤密碼與不存在的使用者回報可理解的錯誤；沒有 agent 時逾時 | 同上 |
| A6 | Modbus 請求封包與規格範例一致 | `modbusFramesMatchSpec` |
| A7 | Modbus 讀寫 register／coil（含跨 byte 的 coil 位元順序）、例外、例外後連線可用、數量檢查、分段裝置識別、unit 探測、逾時後重連 | `modbusAgainstFakeServer` |
| A8 | 掃描時 502 port 顯示廠商型號 | `modbusBannerDuringScan` |
| A9 | 數值格式（Int16、Hex、Float32、word swap）與輸入解析（0x、負數、範圍檢查、unit 範圍） | `modbusFormatsAndInput` |
| A10 | Keychain 儲存、更新、讀取、刪除 | `keychainRoundTrip` |
| A11 | 介面：SNMP v2c 與 v3（SHA+AES）walk、Modbus 讀取、寫入（含確認對話框與讀回）、unit ID 掃描、裝置識別 | 手動以本機 snmpd 與獨立的 Python Modbus 模擬器操作驗證 |
| A12 | 對實際設備（選用）：SNMP／Modbus 唯讀測試 | `NETSCAN_LIVE=1 … --filter liveUDP`、`NETSCAN_MODBUS=ip:port … --filter liveModbus` |

## 7. 已知限制與風險

- **SHA-256／SHA-512 未對實際設備驗證**：macOS 內建的 net-snmp 5.6 只支援 MD5／SHA-1，這兩種演算法目前只依 RFC 7860 實作，尚未有互通測試。
- macOS 內建 snmpd 以 `-C` 啟動時不檢查 community，因此 community 錯誤的情境改以封包內容的單元測試驗證。
- 沒有回應的 unit ID 要等 2 秒逾時，範圍大（如 1-247）且多數不存在時，掃描約需數分鐘。
- 32 位元格式只支援 ABCD 與 CDAB 兩種 word 順序，不支援 byte swap（BADC、DCBA）。
- MIB 名稱只涵蓋常用 MIB-II；廠商私有 MIB 只顯示數字 OID。
- 掃描時的 Modbus 辨識只試 unit 255、1、0；使用其他 unit ID 的設備會顯示為一般 `Modbus` 或無 banner。

## 8. 後續可能的工作

- 對支援 SHA-256／SHA-512 的實際設備做互通測試。
- Modbus byte swap 格式、FC 23（讀寫多個 register）。
- 匯入 MIB 檔以顯示廠商私有 OID 名稱。
- Unit ID 掃描可調整逾時，以縮短大範圍掃描時間。
