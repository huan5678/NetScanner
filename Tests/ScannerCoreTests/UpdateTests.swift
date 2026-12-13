import Foundation
import Testing
@testable import ScannerCore

@Test func comparesVersions() {
    #expect(Updates.isNewer("v0.4", than: "0.3"))
    #expect(Updates.isNewer("0.3.1", than: "0.3"))
    #expect(Updates.isNewer("1.0", than: "0.10"))
    #expect(Updates.isNewer("0.10", than: "0.9"))
    #expect(!Updates.isNewer("0.3", than: "0.3.0"))
    #expect(!Updates.isNewer("v0.2", than: "0.3"))
    #expect(Updates.assetName(version: "0.4", arm64: true) == "NetScanner-v0.4-AppleSilicon-M-arm64.zip")
    #expect(Updates.assetName(version: "0.4", arm64: false) == "NetScanner-v0.4-Intel-x86_64.zip")
}

@Test func parsesLatestRelease() throws {
    let json = """
    {"tag_name":"v0.4","body":"## 新功能","html_url":"https://github.com/huan5678/NetScanner/releases/tag/v0.4",
     "assets":[{"name":"NetScanner-v0.4-Intel-x86_64.zip","browser_download_url":"https://example.com/a.zip"}]}
    """
    let r = try Updates.parseLatest(Data(json.utf8))
    #expect(r.version == "0.4")
    #expect(r.notes == "## 新功能")
    #expect(r.assets["NetScanner-v0.4-Intel-x86_64.zip"]?.absoluteString == "https://example.com/a.zip")
    #expect(throws: UpdateError.badResponse) { try Updates.parseLatest(Data("{}".utf8)) }
}

@Test func parsesRequirement() {
    let signed = "Executable=/x\n# designated => identifier \"local.netscanner\" and certificate leaf = H\"d3c7\"\n"
    #expect(Updates.parseRequirement(signed) == "identifier \"local.netscanner\" and certificate leaf = H\"d3c7\"")
    #expect(Updates.isStableRequirement(Updates.parseRequirement(signed)!))
    #expect(!Updates.isStableRequirement("cdhash H\"39fb\""))
    #expect(Updates.parseRequirement("no requirement") == nil)
}

@Test func parsesTagRedirect() {
    let r = Updates.releaseFromTagURL(URL(string: "https://github.com/huan5678/NetScanner/releases/tag/v0.4")!)
    #expect(r?.version == "0.4")
    #expect(r?.assets["NetScanner-v0.4-AppleSilicon-M-arm64.zip"]?.absoluteString
        == "https://github.com/huan5678/NetScanner/releases/download/v0.4/NetScanner-v0.4-AppleSilicon-M-arm64.zip")
    #expect(Updates.releaseFromTagURL(URL(string: "https://github.com/huan5678/NetScanner/releases")!) == nil)
}

@Test func parsesReleaseNotesBlocks() {
    let md = """
    ## 下載哪一個

    | 適用 | DMG（建議） | ZIP |
    |---|:---:|---|
    | Apple 晶片 | `a.dmg` | `a.zip` |
    | Intel | `i.dmg` | `i.zip` |

    第一行說明
    第二行說明

    **路由設定檔**
    - 存成一組
    - 一鍵切換
    """
    #expect(NotesBlock.parse(md) == [
        .heading("下載哪一個"),
        .table(header: ["適用", "DMG（建議）", "ZIP"], rows: [["Apple 晶片", "`a.dmg`", "`a.zip`"], ["Intel", "`i.dmg`", "`i.zip`"]]),
        .paragraph("第一行說明\n第二行說明"),
        .paragraph("**路由設定檔**"),
        .bullet("存成一組"),
        .bullet("一鍵切換"),
    ])
}

@Test func signingTransitionIsOneWay() {
    let old = Updates.legacyRequirement
    let apple = Updates.developerRequirement
    #expect(Updates.updateRequirement(current: old, version: "0.13.1") == apple)
    #expect(Updates.updateRequirement(current: old, version: "0.13") == old)
    #expect(Updates.updateRequirement(current: apple, version: "0.14") == apple)
    let other = old.replacingOccurrences(of: "netscanner", with: "other")
    #expect(Updates.updateRequirement(current: other, version: "0.13.1") == other)
    #expect(!Updates.isStableRequirement(Updates.updateRequirement(current: "cdhash abc", version: "0.13.1")))
    #expect(Updates.isNewer("0.13.1", than: "0.13"))
    #expect(Updates.isNewer("0.14", than: "0.13.1"))
}
