<p align="center"><img src="Icon/icon-1024.png" width="128" alt="NetScanner icon"></p>

# NetScanner

原生 macOS（SwiftUI）區域網路掃描工具：輸入網段，找出哪些 IP 在線、各自開了哪些 port，並查看本機哪些程式正在監聽或連線。

![掃描結果](docs/screenshots/results.jpg)

## 功能

- **網段掃描**：支援 `192.168.0.5`、`192.168.0.90-110`、`10.0.0.1-10.0.0.50`、`192.168.0.0/24`，可用逗號、空白或換行一次輸入多段（單次上限 65,536 個位址）。
- **找出在線主機**：ICMP ping（不需 root）＋ 常用 port 的 TCP 探測；有回 ARP 的主機即使擋 ping 也會列出。
- **主機資訊**：名稱（DNS／mDNS 反查）、MAC 位址、製造商（IEEE OUI 對照表），隨機（私有）MAC 會特別標示。
- **TCP port 掃描**：預設約 50 個常用 port，也可自訂（例如 `1-1024,3389`）；會抓服務 banner（例如 `SSH-2.0-OpenSSH`、HTTP 的 `Server:`）。
- **UDP port 掃描**：對 DNS（53）、NTP（123）、NetBIOS（137）、SNMP（161）、SSDP（1900）、mDNS（5353）送出各協定的查詢封包，有回應才列為開放。SNMP 會顯示裝置描述（sysDescr，community `public`）、SSDP 顯示 `Server:`，NetBIOS 回傳的 Windows 電腦名稱在查不到 DNS 名稱時會當作主機名稱。
- **我的最愛**：主機加星號後會記住；以 MAC 位址辨識，DHCP 換了 IP 也對得上（沒有 MAC 時才用 IP）。
- **本機連線**：用 `lsof` 列出本機哪些 port 在監聽、哪些連線正在使用；可選取一列結束佔用該 port 的程式。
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
./build-app.sh [universal|arm64|x86_64] [--zip]
```

| 參數 | 說明 |
| --- | --- |
| `universal`（預設） | 同時包含 Apple Silicon 與 Intel 的執行檔 |
| `arm64` | 只給 Apple Silicon（M 系列）Mac |
| `x86_64` | 只給 Intel Mac |
| `--zip` | 另外壓成 zip，版本取自 `Info.plist`：`NetScanner-v<版本>-AppleSilicon-M-arm64.zip`、`NetScanner-v<版本>-Intel-x86_64.zip`（universal 為 `-Universal.zip`） |

流程：

1. `swift build -c release --arch …`
2. 組出 `build/NetScanner.app`：放入執行檔、`Info.plist`、各語言的 `*.lproj`、`oui.txt`（若存在）
3. 由 `Icon/icon-1024.png` 產生 `AppIcon.icns`
4. 以 ad-hoc 簽章（`codesign --sign -`）
5. 加了 `--zip` 時壓成 zip

產生 Release 用的兩個壓縮檔：

```bash
./build-app.sh arm64 --zip
./build-app.sh x86_64 --zip
```

App 沒有開 App Sandbox，因為需要執行 `arp`、`lsof` 與使用 ICMP socket。第一次掃描時 macOS 會詢問「區域網路」存取權限，請允許。

### 測試

```bash
swift test
```

涵蓋網段／port 解析、ARP 與 `lsof` 輸出解析、廠商查詢、我的最愛的 key、結束程式、UDP 探測封包與回應解析、對本機的實際 TCP／UDP／ICMP 探測，以及各語言翻譯的 key 是否一致。

另有一個預設略過、會實際送出封包的 UDP 測試（本機 mDNS，以及可選的閘道器）：

```bash
NETSCAN_LIVE=1 NETSCAN_GATEWAY=192.168.1.1 swift test --filter liveUDP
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

Release 的 App 只有 ad-hoc 簽章、沒有經過 Apple 公證，第一次開啟會被 Gatekeeper 擋下。在 Finder 對 App 按右鍵 →「打開」，或在終端機執行：

```bash
xattr -dr com.apple.quarantine /Applications/NetScanner.app
```

## 注意事項

- 請只掃描你擁有或已獲授權的網路。
- 只能取得**同一個子網段**內主機的 MAC 位址與製造商。
- UDP 只掃上面列出的 6 個 port，因為每個協定都需要專用的查詢封包。沒有回應的 UDP port 無法判斷是關閉還是被防火牆丟掉，一律不列出；回 ICMP「port unreachable」的視為關閉。
- 「本機連線」只看得到目前使用者的程式；系統服務請在終端機執行 `sudo lsof -nP -i`。
- 「結束程式」只會結束選取的那一個 PID（不像 `pkill` 會用名稱一次結束所有同名程式），且會先確認。

## 專案結構

```
Sources/ScannerCore/     掃描核心（無 UI，可單元測試）
  NetScan.swift          網段解析、ping、TCP 探測、ARP、DNS、掃描流程
  LocalSockets.swift     lsof 解析、結束程式
  Models.swift           資料結構、廠商查詢
Sources/NetScanner/      SwiftUI App
Resources/*.lproj        翻譯檔
Icon/icon-1024.png       App 圖示原圖
```
