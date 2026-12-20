import SwiftUI

/// 目前視窗能做的動作，給選單列用（選單項目會依目前頁面啟用或停用）
struct ScanCommands {
    var page: SidebarItem
    var online: Bool
    var scanning: Bool
    var hostBusy: Bool
    var decoding: Bool
    var editingDevice: Bool
    var hasHosts: Bool
    var hasFavorites: Bool
    var isFavorite: Bool
    let scan: () -> Void
    let rescanFavorites: () -> Void
    let refreshLocal: () -> Void
    let stop: () -> Void
    let run: () -> Void
    let selectStep: (HostSession.Step) -> Void
    let toggleFavorite: () -> Void
    let toggleInspector: () -> Void
    let exportCSV: () -> Void
    let connect: () -> Void
    let overview: () -> Void

    var onHost: Bool { if case .host = page { true } else { false } }
    var toolsEnabled: Bool { onHost && !editingDevice }
}

struct ScanCommandsKey: FocusedValueKey { typealias Value = ScanCommands }

extension FocusedValues {
    var scanCommands: ScanCommands? {
        get { self[ScanCommandsKey.self] }
        set { self[ScanCommandsKey.self] = newValue }
    }
}

/// 「掃描」選單與「顯示方式」裡的設定欄開關，讓所有操作都找得到、快捷鍵都看得到
struct AppCommands: Commands {
    @FocusedValue(\.scanCommands) private var c

    var body: some Commands {
        CommandMenu("掃描") {
            if c?.page == .local || c?.page == .routes {
                Button(c?.page == .routes ? LocalizedStringKey("重新整理路由") : "重新整理本機連線") { c?.refreshLocal() }
                    .keyboardShortcut("r")
            } else {
                Button("掃描網段") { c?.scan() }
                    .keyboardShortcut("r")
                    .disabled(c?.online != true || c?.scanning == true)
            }
            Button("設備總覽") { c?.overview() }
                .keyboardShortcut("d", modifiers: [.option,.command])
                .disabled(c == nil)
            Button("直接連線到主機…") { c?.connect() }
                .keyboardShortcut("k")
                .disabled(c == nil)
            Button("重掃我的最愛") { c?.rescanFavorites() }
                .keyboardShortcut("r", modifiers: [.command, .shift])
                .disabled(c?.online != true || c?.hasFavorites != true || c?.scanning == true)
            Button("停止") { c?.stop() }
                .keyboardShortcut(".")
                .disabled(c?.scanning != true && c?.hostBusy != true)

            Divider()

            Button("執行目前的工具") { c?.run() }
                .keyboardShortcut(.return)
                .disabled(c?.online != true || c?.toolsEnabled != true || c?.hostBusy == true || c?.decoding == true)

            Divider()

            Button("Port 掃描") { c?.selectStep(.ports) }
                .keyboardShortcut("1")
                .disabled(c?.toolsEnabled != true)
            Button("SNMP Walk") { c?.selectStep(.snmp) }
                .keyboardShortcut("2")
                .disabled(c?.toolsEnabled != true)
            Button("Modbus") { c?.selectStep(.modbus) }
                .keyboardShortcut("3")
                .disabled(c?.toolsEnabled != true)
            Button("Traceroute") { c?.selectStep(.trace) }
                .keyboardShortcut("4")
                .disabled(c?.toolsEnabled != true)
            Button("介面流量") { c?.selectStep(.traffic) }
                .keyboardShortcut("5")
                .disabled(c?.toolsEnabled != true)

            Divider()

            Button(c?.isFavorite == true ? LocalizedStringKey("從我的最愛移除") : "加入我的最愛") { c?.toggleFavorite() }
                .keyboardShortcut("d")
                .disabled(c?.onHost != true)
            Button("匯出 CSV…") { c?.exportCSV() }
                .keyboardShortcut("e", modifiers: [.command, .shift])
                .disabled(c?.hasHosts != true)
        }
        CommandGroup(after: .sidebar) {
            Button("顯示或隱藏設定欄") { c?.toggleInspector() }
                .keyboardShortcut("i", modifiers: [.command, .option])
                .disabled(c?.onHost != true && c?.page != .local)
        }
    }
}
