#if QA
// QA 模式：只在用 -DQA 編譯的版本裡（scripts/qa-run.sh）。
// 依序把視窗切到每個情景、截圖，寫出 manifest.json 給審查頁用，跑完自動結束。
import AppKit
import PDFKit
import ScannerCore
import SwiftUI

@MainActor enum QARunner {
    static let snapshotFolder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    static let showHistory = Notification.Name("QAShowSnapshotHistory")
    static var sidebarChanges = 0
    static let changeSimulation = Notification.Name("ChangeSimulation")
    static let certificateSelection = Notification.Name("CertificateSelection")
    static let showDNS = Notification.Name("ShowDNS")
    static let alertCommand = Notification.Name("AlertCommand")
    static let wifiMode = Notification.Name("WiFiMode")
    static let caseDemo = Notification.Name("CaseDemo")
    static let routineMode = Notification.Name("RoutineMode")
    static let rackMode = Notification.Name("RackMode")
    static let deliveryMode = Notification.Name("DeliveryMode")
    static let clockSelection = Notification.Name("ClockSelection")
    static let showLabels = Notification.Name("ShowLabels")
    static let dualHistory = Notification.Name("QADualHistory")
    static let dualPDF = Notification.Name("QADualPDF")
    static let showTopologyChanges = Notification.Name("TopologyChanges")
    static let ipamTable = Notification.Name("QAIPAMTable")
    static let ipamFocus = Notification.Name("QAIPAMFocus")
    static let assetCompare = Notification.Name("QAAssetCompare")
    static let maintenancePreview = Notification.Name("QAMaintenancePreview")
    static let previewReplay = Notification.Name("QAReplay")
    static let previewManifest = Notification.Name("QAManifest")
    static var replayFixture: ReplayInput?
    static let reviewVersions = Notification.Name("QAReviewVersions")
    static let reviewPhotos = Notification.Name("QAReviewPhotos")
    static let inspectionMissing = Notification.Name("QAInspectionMissing")
    static let showWindow = Notification.Name("QAWindow")
    static let reviewReport = Notification.Name("QAReviewReport")
    static let openSites = Notification.Name("QAOpenSites")
    static let selectFirstSNMPRow = Notification.Name("QASelectFirstSNMPRow")
    struct Scenario {
        let id: String
        let title: String
        let expect: String
        let setup: @MainActor () async -> Void
    }

    static func runIfRequested(model: AppModel, routes: RoutesModel, quality: QualityModel, selection: Binding<SidebarItem?>, showInspector: Binding<Bool>,
                               connecting: Binding<Bool>) async {
        let env = ProcessInfo.processInfo.environment
        guard let dir = env["NETSCAN_QA_DIR"] else { return }
        let out = URL(fileURLWithPath: dir)
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        if env["NETSCAN_QA_CLOSE"] == "1" {
            try? await Task.sleep(for: .milliseconds(700))
            let enabled = UserDefaults.standard.bool(forKey: "qualityMenu")
            let ip = IPv4.parse("127.0.0.1")!
            let host = ScanHost(ipValue: ip)
            if model.favoriteKey(for: host) == nil { model.toggleFavorite(host) }
            var details = DeviceDetails()
            details.notes = "QA retained"
            try! model.devices.save(details, for: host)
            quality.add(ip)
            try? await Task.sleep(for: .milliseconds(1100))
            let count = quality.samples[ip]?.count ?? 0
            precondition(count > 0)
            quality.suspend(sleep: true)
            precondition(quality.status(ip) == nil)
            quality.resume(sleep: true)
            quality.togglePause()
            precondition(quality.paused && quality.status(ip) == nil)
            quality.togglePause()
            let window = mainWindow()!
            try? Data("closing".utf8).write(to: out.appendingPathComponent("closing"))
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(3))
                precondition(enabled && !window.isVisible && (quality.samples[ip]?.count ?? 0) > count + 1)
                let favorites = Set(model.favorites.keys)
                quality.history.note("QA history", at: Date(), ip: ip)
                quality.flush(sync: true)
                let reloaded = QualityModel(site: model.site)
                precondition(!reloaded.history.spans.isEmpty && reloaded.history.notes.last?.ip == ip)
                quality.clear()
                let cleared = QualityModel(site: model.site)
                precondition(cleared.history.spans.isEmpty && cleared.history.notes.isEmpty)
                precondition(!favorites.isEmpty && Set(model.favorites.keys) == favorites && model.devices[host].notes == "QA retained")
                quality.stopMonitoring()
                quality.record(ip, PingSample(t: Date(), rtt: 1))
                precondition(quality.samples.isEmpty)
                try? Data("continued".utf8).write(to: out.appendingPathComponent("continued"))
                NSApp.terminate(nil)
            }
            window.performClose(nil)
            return
        }
        let prefix = env["NETSCAN_QA_PREFIX"] ?? ""
        let only = env["NETSCAN_QA_ONLY"].flatMap { $0.isEmpty ? nil : Set($0.split(separator: ",").map(String.init)) }

        try? await Task.sleep(for: .milliseconds(800))   // 等視窗出現
        if let w = mainWindow() {
            w.setContentSize(NSSize(width: 1100, height: 720))
            w.center()
        }

        var manifest: [[String: String]] = []
        for sc in scenarios(model: model, routes: routes, quality: quality, selection: selection, showInspector: showInspector, connecting: connecting) {
            if let only, !only.contains(sc.id) { continue }
            await sc.setup()
            try? await Task.sleep(for: .milliseconds(900))   // 等畫面與動畫穩定
            let file = "\(prefix)\(sc.id).png"
            capture(to: out.appendingPathComponent(file))
            var entry = ["id": prefix + sc.id, "title": sc.title, "expect": sc.expect, "image": file]
            if let d = defaultButtonTitle(), !d.isEmpty { entry["auto"] = "對話框的預設按鈕（Return）：\(d)" }
            manifest.append(entry)
            if sc.id == "54b-template" || sc.id == "54d-compare" {
                NotificationCenter.default.post(name:routineMode,object:sc.id == "54b-template" ? "editor" : "compare")
                try? await Task.sleep(for:.milliseconds(420))
            }
            if sc.id == "56b-masks" {
                NotificationCenter.default.post(name:deliveryMode,object:-2)
                try? await Task.sleep(for:.milliseconds(490))
            }
            if sc.id == "51d-rules" {
                NotificationCenter.default.post(name:alertCommand,object:"close")
                try? await Task.sleep(for:.milliseconds(400))
            }
            if sc.id == "44d-redacted" {
                NotificationCenter.default.post(name: dualPDF, object: nil)
                try? await Task.sleep(for: .milliseconds(380))
            }
            if sc.id == "32c-redaction" {
                NotificationCenter.default.post(name: reviewReport, object: nil)
                try? await Task.sleep(for: .milliseconds(450))
            }
            if quality.settings { quality.settings = false; try? await Task.sleep(for: .milliseconds(450)) }
            if quality.previewMenu { quality.previewMenu = false; try? await Task.sleep(for: .milliseconds(450)) }
            if model.namingSnapshot {
                model.namingSnapshot = false
                try? await Task.sleep(for: .milliseconds(450))
            }
        }
        // 清掉測試時加的最愛
        for h in model.hosts.values where model.favoriteKey(for: h) != nil { model.toggleFavorite(h) }

        if let data = try? JSONSerialization.data(withJSONObject: manifest, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: out.appendingPathComponent("\(prefix)manifest.json"))
        }
        try? FileManager.default.removeItem(at: snapshotFolder)
        NSApp.terminate(nil)
    }

    /// 連線品質的示範資料：跟視覺稿同一組情境（.23 延遲常飆高、.31 最後 90 秒斷線）
    static func demoSamples() -> [UInt32: [PingSample]] {
        var seed: UInt64 = 7
        func rnd() -> Double { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Double(seed >> 11) / Double(1 << 53) }
        let spec: [(Int, Double, Double, Double, Double, Double, Int?)] = [
            (1, 1.2, 0.5, 0.01, 6, 0, nil), (20, 2.2, 0.8, 0.02, 12, 0, nil), (23, 9, 7, 0.12, 125, 0.035, nil),
            (30, 4.5, 1.2, 0.02, 16, 0.003, nil), (31, 5, 1.4, 0.02, 14, 0, 210), (50, 3, 1, 0.03, 20, 0.004, nil),
        ]
        let now = Date()
        var out: [UInt32: [PingSample]] = [:]
        for (n, base, jit, sp, spMax, loss, down) in spec {
            out[IPv4.parse("192.168.1.\(n)")!] = (0..<300).map { i in
                let t = now.addingTimeInterval(Double(i - 299))
                if let down, i >= down { return PingSample(t: t, rtt: nil) }
                if rnd() < loss { return PingSample(t: t, rtt: nil) }
                var v = base + (rnd() - 0.5) * 2 * jit
                if rnd() < sp { v += rnd() * spMax }
                return PingSample(t: t, rtt: max(0.3, v))
            }
        }
        return out
    }

    /// v0.12 的情景可單獨執行，不掃描網路、不開啟管理網址。
    private static func deviceDemo(_ model: AppModel, selection: Binding<SidebarItem?>,
                                   size: NSSize, editing: Bool, hostPage: Bool = false) {
        mainWindow()?.setContentSize(size)
        let demo = [
            (1, "gateway.test", "廠區閘道器", "機房 A"),
            (2, "core.test", "核心交換器", "機房 A"),
            (8, "storage.test", "備份伺服器", "機房 B"),
            (12, "ap.test", "倉庫基地台", "倉庫 1F"),
            (21, "plc-line01.test", "一號產線 PLC", "A 棟 2F 控制箱"),
            (22, "panel.test", "操作面板", "A 棟 2F"),
            (23, "meter.test", "三相電表", "A 棟 2F"),
            (30, "env.test", "", ""),
        ]
        model.range = "192.168.1.0/24"
        model.hasScanned = true
        model.newKeys = []
        model.deviceDraft = nil
        model.hosts = [:]
        model.favorites = [:]
        for (n, name, alias, location) in demo {
            var h = ScanHost(ipValue: IPv4.parse("192.168.1.\(n)")!)
            h.name = name
            h.mac = String(format: "02:44:6A:7B:01:%02d", n)
            h.vendor = n == 21 ? "Mitsubishi" : "Example"
            h.ports = [OpenPort(port: 443, service: "HTTPS", banner: nil)]
            if [21, 23, 30].contains(n) { h.ports.append(OpenPort(port: 502, service: "Modbus", banner: nil)) }
            if [1, 2, 12].contains(n) { h.ports.append(OpenPort(port: 161, transport: .udp, service: "SNMP", banner: nil)) }
            model.hosts[h.id] = h
            if [1, 2, 21].contains(n) { model.toggleFavorite(h) }
            var details = DeviceDetails()
            details.alias = alias
            details.location = location
            if n == 21 {
                details.assetID = "PLC-A-001"
                details.tags = ["產線一", "重要設備"]
                details.managementURL = "https://plc-line01.test"
                details.notes = "12/10 已更換網路模組。\n維護前請先通知產線負責人。"
            }
            try! model.devices.save(details, for: h)
        }
        let plc = model.hosts[IPv4.parse("192.168.1.21")!]!
        selection.wrappedValue = hostPage ? .host(plc.favoriteKey) : .all
        if editing { model.editDevice(plc) }
    }

    private static func saveDemoReport(_ report: AcceptanceReport, name: String) {
        let env = ProcessInfo.processInfo.environment
        guard let folder = env["NETSCAN_QA_DIR"] else { return }
        let file = (env["NETSCAN_QA_PREFIX"] ?? "") + name + ".pdf"
        let data = try! ReportPDF.render(report, logo: nil)
        try! data.write(to: URL(fileURLWithPath: folder).appendingPathComponent(file))
    }

    private static func inspectionDemo(_ site: Site) -> InspectionProject {
        var project = InspectionProject(siteID: site.id, name: "Line 1 · QA", client: "Field Demo")
        let names = ["Gateway", "Core SW", "PLC-A", "Meter", "Control", "Chiller", "PLC-B"]
        for (i, name) in names.enumerated() {
            let device = InspectionDevice(name: name, ip: "192.0.2.\(i+1)", checks: Set(InspectionKind.allCases), rule: .init())
            project.devices.append(device)
            for (j, task) in device.tasks.enumerated() {
                let n = i*4+j
                if n >= 26 { continue }
                let status: InspectionStatus = [9,16].contains(n) ? .fail : [14,21,22].contains(n) ? .missing : .pass
                try! project.record(.init(status: status, rule: task.rule,
                                          value: task.kind == .latency ? (n == 16 ? 83 : 5) : nil), for: task.id)
            }
        }
        return project
    }

    static func revisionDemo(_ site: Site) -> InspectionProject {
        var p = InspectionProject(siteID: site.id, name: "Line 1 · QA", client: "Field Demo")
        let start = Date().addingTimeInterval(-7200)
        for (i, value) in [37,46,33,6,4,3,15].enumerated() {
            let d = InspectionDevice(name: "Station-\(i+1)", ip: "192.0.2.\(i+1)", checks: [.latency], rule: .init())
            p.devices.append(d)
            try! p.record(.init(status: value > 30 ? .fail : .pass, rule: .init(), value: Double(value), time: start), for: d.tasks[0].id)
        }
        for i in 0...1 {
            let image = NSImage(size: NSSize(width: 640, height: 350))
            image.lockFocus()
            NSColor.darkGray.setFill()
            NSRect(x: 0, y: 0, width: 640, height: 350).fill()
            for row in 0..<3 {
                NSColor.black.setFill()
                NSRect(x: 35, y: 30 + row*80, width: 570, height: 68).fill()
                for n in 0..<12 {
                    NSColor.gray.setFill()
                    NSRect(x: 56 + n*44, y: 50 + row*80, width: 32, height: 26).fill()
                    NSColor.green.setFill()
                    NSRect(x: 58 + n*44, y: 40 + row*80, width: 6, height: 4).fill()
                }
            }
            ((i == 0 ? "A-03   /   QA" : "OMITTED") as NSString).draw(at: NSPoint(x: 36,y: 280),
                 withAttributes: [.font: NSFont.monospacedSystemFont(ofSize: 28, weight: .bold), .foregroundColor: NSColor.white])
            image.unlockFocus()
            let png = NSBitmapImageRep(data: image.tiffRepresentation!)!.representation(using: .png, properties: [:])!
            var photo = try! InspectionPhoto(data: png, deviceID: p.devices[1].id, role: i == 0 ? .cabinet : .before)
            photo.include = i == 0
            try! p.attach(photo)
        }
        try! p.finalize(at: start.addingTimeInterval(30))
        var rule = InspectionRule()
        rule.limit = 40
        try! p.reassess(rule: rule, selected: Set(p.tasks.map(\.id)), reason: "RTT ≤ 40 ms", at: start.addingTimeInterval(1800))
        let id = p.tasks[1].id
        try! p.beginRetest([id], reason: "A-03 · Patch 02", at: start.addingTimeInterval(3600))
        try! p.record(.init(status: .pass, rule: rule, value: 18, time: start.addingTimeInterval(3700)), for: id)
        try! p.finalize()
        return p
    }

    static func assetDemo(_ model: AppModel) async {
        let now = Date()
        func assetHost(_ n: Int, _ mac: String, _ name: String) -> SnapshotHost {
            var h = ScanHost(ipValue: IPv4.parse("192.0.2.\(n)")!)
            h.mac = mac
            h.name = name
            return SnapshotHost(h)
        }
        for i in 0..<2 {
            let hosts = [assetHost(i == 0 ? 41 : 21,"00:11:22:33:44:21","A · Line 1"),
                         assetHost(2,"00:11:22:33:44:02","Core SW"),
                         assetHost(22,i == 0 ? "02:AA:BB:CC:DD:04" : "02:AA:BB:CC:DD:05","HMI"),
                         assetHost(31,"00:11:22:33:44:31","Meter")]
            let snapshot = ScanSnapshot(siteID: model.site.id, name: "S\(i+1)", time: now.addingTimeInterval(Double(i-1)*3600),
                                        targets: (1...254).map { IPv4.parse("192.0.2.\($0)")! }, ports: [], observed: hosts)
            try! await model.archive.save(snapshot)
            model.assets.change { try $0.observe(snapshot) }
        }
        model.assets.change { ledger in
            ledger.expected = [
                .init(number: "PLC-001", address: DeviceAddress("192.0.2.41")!, mac: "00:11:22:33:44:21"),
                .init(number: "SW-02", address: DeviceAddress("192.0.2.2")!, mac: "00:11:22:33:44:02"),
                .init(number: "HMI-04", address: DeviceAddress("192.0.2.22")!, mac: "02:AA:BB:CC:DD:04"),
                .init(number: "PWR-08", address: DeviceAddress("192.0.2.33")!, mac: "00:11:22:33:44:33")
            ]
        }
    }

    static func topologyDemo(_ model: AppModel, extra: Int = 0) async {
        let now = Date()
        var records = [AssetEvidence]()
        let names = ["Core SW","Edge SW","Warehouse AP","PLC-A","HMI","Meter","Backup"]
        for i in 0..<(extra == 0 ? names.count : extra) {
            let n = (extra == 0 ? 0 : names.count) + i
            let ip = IPv4.parse("192.0.2.\(n+1)")!
            var host = ScanHost(ipValue: ip)
            host.mac = String(format:"00:10:22:33:44:%02X",n+1)
            host.name = n < names.count ? names[n] : "Station-\(n)"
            model.hosts[ip] = host
            records.append(AssetEvidence(source: .inventory, sourceID: "fixture-\(n)", address: DeviceAddress(host.ip)!,
                                         mac: host.mac, observed: now, name: host.name!, assetNumber: "QA-\(n)"))
        }
        model.assets.change { ledger in try ledger.ingest(records, siteID: model.site.id) }
        let links = model.assets.ledger.links
        let index = Dictionary(uniqueKeysWithValues: links.filter { $0.evidence.sourceID.hasPrefix("fixture-") }.map { ($0.evidence.assetNumber,$0.owner) })
        func wire(_ from: Int, _ to: Int, _ port: Int, _ kind: WireConfidence, old: Bool = false) -> Wire {
            Wire(port: SwitchPort(device:index["QA-\(from)"]!,slot:"Gi1/0/\(port)")!, target:index["QA-\(to)"]!,
                 source:"A-03 · \(port)",time:now.addingTimeInterval(old ? -3200000 : -3600),claim:kind)
        }
        let all = Set(index.values)
        if extra > 0 {
            let more = (7..<(7+extra)).map { wire(1,$0,$0+1,.manual) }
            model.topology.change { try $0.apply(more,assets:all) }
            return
        }
        let first = [wire(0,1,2,.verified),wire(0,2,4,.manual),wire(1,3,7,.verified),
                     wire(1,4,7,.indirect),wire(0,5,8,.verified,old:true),wire(1,6,9,.inferred)]
        model.topology.change { try $0.apply(first,assets:all) }
        let hosts = model.sortedHosts
        var snap = ScanSnapshot(siteID:model.site.id,name:"S1",time:now.addingTimeInterval(-300),targets:hosts.map(\.id),
                                ports:[],observed:hosts.map { SnapshotHost($0) })
        snap.topology = first
        try! await model.archive.save(snap)
        model.topology.change { try $0.apply([wire(0,6,10,.manual)], assets:all, correcting:true) }
        var after = ScanSnapshot(siteID:model.site.id,name:"S2",time:now,targets:hosts.map(\.id),ports:[],observed:hosts.map { SnapshotHost($0) })
        after.topology = model.topology.graph.wires
        try! await model.archive.save(after)
        let session = model.session(for: hosts[0].favoriteKey)
        let interfaces = (1...12).map { NetInterface(index:UInt32($0),name:"Gi1/0/\($0)",up:true,speedMbps:1000) }
        var readings = [Traffic.Reading]()
        for i in 0...10 {
            let count = UInt64(i * 8000000)
            readings.append(.init(t:now.addingTimeInterval(Double(i-10)*5),counters:[2:.init(count,count/2)],wide:true,
                                  uptime:UInt32(200+i*500),health:[2:.init(admin:1,oper:1)]))
        }
        session.traffic.loadDemo(interfaces,readings:readings)
        precondition(first[0].port.panelPort(session.traffic.ports,layout:session.traffic.layout)?.index == 2)
    }

    static func deliveryDemo(_ model: AppModel) async -> DeliveryPlan {
        let t = Date()
        var project = InspectionProject(siteID:model.site.id,name:"QA-PRIVATE-PROJECT",client:"QA-PRIVATE-CLIENT")
        let host = InspectionDevice(name:"QA-SECRET-NAME",ip:"192.0.2.201",checks:[.latency,.label],rule:.init())
        project.devices = [host]
        var plan = DeliveryPlan()
        plan.projectID = project.id
        plan.layout.name = "QA Delivery"
        plan.layout.brand = "FIELD LAB"
        plan.layout.header = "LAB 07"
        plan.layout.footer = "QA  /  2026"
        plan.date = t
        var images: [InspectionPhoto] = []
        for i in 0...1 {
            let photo = NSImage(size:NSSize(width:720,height:410))
            photo.lockFocus()
            NSColor(calibratedWhite:0.92,alpha:1).setFill()
            NSRect(x:0,y:0,width:720,height:410).fill()
            NSColor(calibratedWhite:0.15,alpha:1).setFill()
            NSRect(x:20,y:50,width:680,height:236).fill()
            for col in 0..<8 {
                NSColor.lightGray.setFill()
                NSRect(x:44+col*81,y:115,width:58,height:86).fill()
                (i == 0 ? NSColor.systemOrange : NSColor.systemGreen).setFill()
                NSRect(x:48+col*81,y:98,width:18,height:9).fill()
            }
            ("192.0.2.201" as NSString).draw(at:NSPoint(x:42,y:310),withAttributes:[
                .font:NSFont.monospacedSystemFont(ofSize:48,weight:.bold),.foregroundColor:NSColor.black])
            photo.unlockFocus()
            let png = NSBitmapImageRep(data:photo.tiffRepresentation!)!.representation(using:.png,properties:[:])!
            var image = try! InspectionPhoto(data:png,deviceID:host.id,role:i == 0 ? .before : .after)
            image.include = true
            images.append(image)
        }
        try! project.attach(images[0])
        for task in host.tasks {
            try! project.record(.init(status:task.kind == .latency ? .fail : .pass,rule:task.rule,
                                      value:task.kind == .latency ? 84 : nil,note:"QA-SECRET-NOTE",
                                      time:t.addingTimeInterval(-7200)),for:task.id)
        }
        try! project.finalize(at:t.addingTimeInterval(-7100))
        let id = host.tasks[0].id
        try! project.beginRetest([id],reason:"QA-PRIVATE-REASON",at:t.addingTimeInterval(-500))
        try! project.attach(images[1])
        try! project.record(.init(status:.pass,rule:host.tasks[0].rule,value:14,time:t.addingTimeInterval(-120)),for:id)
        try! project.finalize(at:t)
        model.inspections.add(project)
        if model.racks.value.cabinets.isEmpty { rackDemo(model) }
        plan.cabinetID = model.racks.value.cabinets[0].id
        var incident = IncidentCase(anchor:t,minutes:5,points:[
            IncidentPoint(.ping,.fault,"QA-SECRET-NAME",at:t),
            IncidentPoint(.topology,.upstream,"QA-SECRET-NAME",at:t,parent:"QA-SECRET-UPSTREAM")
        ])
        incident.title = "QA-PRIVATE-CASE"
        incident.note = "QA-PRIVATE-OPERATOR"
        incident.finding = .related
        model.cases.change { $0.append(incident) }
        plan.incidentID = incident.id
        let originals = DeliveryPhoto.collect(project:project,ledger:model.racks.value,cabinet:plan.cabinetID)
        precondition(originals.count == 2)
        for image in originals {
            let boxes = try! await Task.detached { try PhotoRedaction.suggestions(image.bytes) }.value
            precondition(boxes.contains { $0.rect.contains(CGPoint(x:0.23,y:0.17)) })
            let manual = PhotoMask(CGRect(x:0.04,y:0.06,width:0.53,height:0.22))!
            plan.photos.insert(image.id)
            plan.reviews[image.id] = try! ReviewedPhoto(image,masks:[manual])
        }
        var executive = plan
        executive.layout.preset(.executive)
        let executiveDoc = try! DeliveryDocument(plan:executive,project:project,rack:model.racks.value,incident:incident)
        let executivePDF = try! ReportPDF.delivery(executiveDoc)
        precondition(PDFDocument(data:executivePDF)?.pageCount == 5)
        return plan
    }

    static func rackDemo(_ model: AppModel) {
        var room = RackLedger()
        var rack = Cabinet()
        rack.name = "R-01"
        rack.units = 16
        try! room.put(rack)
        var patch = RackMount(cabinet:rack.id)
        patch.name = "PP-01"
        patch.start = 14
        patch.panel = true
        patch.ports = 12
        var sw = RackMount(cabinet:rack.id)
        sw.name = "SW-01"
        sw.start = 12
        sw.ports = 24
        var storage = RackMount(cabinet:rack.id)
        storage.name = "NAS-02"
        storage.height = 3
        storage.start = 3
        storage.ports = 4
        storage.rear = true
        for mount in [patch,sw,storage] { try! room.put(mount) }
        var first = RackCable(RackJack(sw.id,port:5),RackJack(patch.id,port:1))
        first.number = "CAB-001"
        first.color = "Blue"
        first.purpose = "LAN"
        first.length = 2
        try! room.put(first)
        var second = RackCable(RackJack(patch.id,port:1,rear:true),RackJack(storage.id,port:2,rear:true))
        second.number = "CAB-032"
        second.length = 10
        try! room.put(second)
        second.length = 15
        try! room.put(second)
        let csv = Data("id,result\nCAB-001,QA\n".utf8)
        try! room.attach(CableProof(cable:first.id,source:"QA-T01.csv",kind:.csv,bytes:csv))
        precondition(room.trace(from:first.first).hops.count == 4)
        precondition(model.racks.change { $0 = room })
        precondition(model.labels.change { try $0.record(.issue,devices:[first.id]) })
        let token = model.labels.value.code(for:first.id)!
        let entry = LabelPDF.Entry(id:first.id,title:first.number,subtitle:first.specification,payload:token)
        let pdf = try! LabelPDF.render([entry],sheet:LabelSheet(widthMM:62,heightMM:30,single:true)!,logo:nil)
        let code = try! AssetQR.read(LabelPDF.png(pdf,page:0))
        precondition(model.labels.value.resolve(code,allowed:Set(room.cables.map(\.id))) == first.id)
    }

    static func dualDemo(_ model: AppModel) async {
        let t = Date()
        let addresses = ["192.0.2.21","2001:db8:1234:abcd:1234:5678:90ab:cdef","fe80::21%en0","fe80::21%en5","2001:db8::90"].map { DeviceAddress($0)! }
        let asset = UUID()
        var owner = asset
        model.assets.change { ledger in
            owner = try ledger.addManual(name:"PLC-A", address:addresses[0], at:t.addingTimeInterval(-12000))
            for address in addresses.dropFirst(2) {
                try ledger.associate(AssetEvidence(source:.manual,sourceID:UUID().uuidString,address:address,
                                       observed:t.addingTimeInterval(-7200),name:"PLC-A"),with:owner)
            }
        }
        for i in 0...1 {
            if i == 1 {
                model.assets.change { ledger in
                    let old = ledger.links.first { $0.evidence.address == addresses[4] }!.id
                    try ledger.associate(AssetEvidence(source:.manual,sourceID:UUID().uuidString,address:addresses[1],
                                           observed:t.addingTimeInterval(-900),name:"PLC-A"),with:owner,replacing:old)
                }
            }
            var snapshot = ScanSnapshot(siteID:model.site.id,name:"S\(i+1)",time:t.addingTimeInterval(i == 0 ? -3600 : 0),
                                        targets:[],ports:[],observed:[])
            snapshot.addressLinks = model.assets.ledger.assets.compactMap(\.addressSnapshot)
            try! await model.archive.save(snapshot)
        }
        for i in 0..<40 {
            let address = i == 0 ? addresses[0] : i == 1 ? addresses[2] : i == 2 ? addresses[3] : addresses[1]
            let loss = i == 16
            let result = AddressReading(siteID:model.site.id,asset:owner,address:address,time:t.addingTimeInterval(Double(i-39)*5),
                                        route:i == 2 ? nil : "en0",gateway:"fe80::ffff%en0",latency:loss || i == 2 ? nil : 3.2 + sin(Double(i)),
                                        status:i == 2 ? .noRoute : loss ? .timeout : .reply)
            model.addressHistory.append(result)
        }
        let readings = model.addressHistory.readings.filter { $0.asset == owner }
        let input = ReportInput(site:model.site,snapshots:[],evidence:[],history:.init(),addresses:readings)
        var draft = input.initial()
        draft.project = "Plant A"
        draft.sections = []
        draft.includeAddressDiagnostics = true
        draft.note = "192.0.2.21 · fe80::21%en0 · [2001:0db8:1234:abcd:1234:5678:90ab:cdef]"
        saveDemoReport(AcceptanceReport(input,draft),name:"dual")
        draft.masks.remove(.ip)
        saveDemoReport(AcceptanceReport(input,draft),name:"dual-internal")
        let env = ProcessInfo.processInfo.environment
        if let folder = env["NETSCAN_QA_DIR"] {
            let csv = SiteCSV.encode(AddressReading.csv(readings,mask:true))
            let name = (env["NETSCAN_QA_PREFIX"] ?? "") + "dual.csv"
            try! csv.write(to: URL(fileURLWithPath:folder).appendingPathComponent(name),atomically:true,encoding:.utf8)
        }
    }

    // MARK: 情景

    private static func scenarios(model: AppModel, routes: RoutesModel, quality: QualityModel, selection: Binding<SidebarItem?>,
                                  showInspector: Binding<Bool>, connecting: Binding<Bool>) -> [Scenario] {
        func waitScan() async { while model.scanTask != nil { try? await Task.sleep(for: .milliseconds(100)) } }
        var key: String { model.sortedHosts.first.map(\.favoriteKey) ?? "ip:127.0.0.1" }
        var session: HostSession { model.session(for: key) }
        func waitSession() async { while session.busy { try? await Task.sleep(for: .milliseconds(100)) } }

        func pollDemo(stale: Bool, narrow: Bool = false) {
            let size = narrow ? NSSize(width: 1000, height: 600) : NSSize(width: 1320, height: 840)
            deviceDemo(model, selection: selection, size: size, editing: false, hostPage: true)
            showInspector.wrappedValue = narrow
            let ip = IPv4.parse("192.168.1.21")!
            let host = model.hosts[ip]!
            let session = model.session(for: host.favoriteKey)
            session.step = .modbus
            let mb = session.modbus
            mb.labelHost = model.site.key(host.favoriteKey)
            mb.polling = true
            mb.pollInterval = 5
            mb.start = 100
            mb.count = 4
            mb.labels = [
                100: ModbusLabel(name: String(localized: "溫度"), scale: 0.1, unit: "°C"),
                101: ModbusLabel(name: String(localized: "壓力"), unit: "kPa"),
                102: ModbusLabel(name: String(localized: "流量"), scale: 0.1, unit: "L/min"),
                103: ModbusLabel(name: String(localized: "轉速"), unit: "rpm")
            ]
            var tr = ModbusTrend(addresses: Array(100...103), source: mb.source(ip: host.ip))
            let now = Date()
            var history = QualityHistory()
            history.route("en0 · 192.168.1.1", at: now.addingTimeInterval(-360))
            history.route("en5 · 192.168.1.1", at: now.addingTimeInterval(-120))
            for i in 0...60 {
                let date = now.addingTimeInterval(Double(i-60)*5)
                history.record(ip, sample: .init(t: date, rtt: 2), state: .ok, interval: 5)
                if (39...41).contains(i) || (stale && i > 57) {
                    tr.record(date, regs: nil, rows: nil, error: .timeout)
                    continue
                }
                let x = Double(i)
                let temp = 224 + 7 * sin(x*0.21) + 2 * sin(x*1.3)
                let pressure = 310 + 9 * cos(x*0.39) + 3 * sin(x*1.7)
                let flow = 480 + 9 * sin(x*0.53) + 5 * cos(x*0.97)
                let regs = [temp, pressure, flow, 1450].map { UInt16($0.rounded()) }
                tr.record(date, regs: regs, rows: ModbusFormat.uint16.rows(regs, start: 100, wordSwap: false))
            }
            quality.loadDemo([:], now: now)
            quality.history = history
            mb.trend = tr
            mb.resetCharts()
            mb.showingEvents = !narrow
            mb.state = .done(String(localized: "已停止輪詢"))
            precondition(tr.events.count == (stale ? 3 : 2) && tr.events.first?.count == 3)
            let item = tr.evidence(matching: mb.source(ip: host.ip), at: now, cycles: 3,
                                   selected: mb.chartAddresses, labels: mb.labels)
            precondition((item == nil) == stale)
            if let item, !narrow {
                let input = ReportInput(site: model.site, snapshots: [], evidence: [item], history: history)
                var draft = input.initial()
                draft.sections = [.modbus]
                draft.lower = 20
                draft.upper = 25
                let report = AcceptanceReport(input, draft)
                let env = ProcessInfo.processInfo.environment
                if let folder = env["NETSCAN_QA_DIR"] {
                    let file = (env["NETSCAN_QA_PREFIX"] ?? "") + "events.pdf"
                    let data = try! ReportPDF.render(report, logo: nil)
                    try! data.write(to: URL(fileURLWithPath: folder).appendingPathComponent(file))
                }
            }
        }

        func historyDemo() {
            deviceDemo(model, selection: selection, size: NSSize(width: 1220, height: 800), editing: false)
            let base = Calendar.current.startOfDay(for: Date()).addingTimeInterval(14 * 3600)
            var history = QualityHistory()
            var samples: [UInt32: [PingSample]] = [:]
            for t in stride(from: 0, through: 3600, by: 2) {
                let time = base.addingTimeInterval(Double(t))
                if t == 0 { history.route("en0 · 10.0.0.1", at: time) }
                if t == 1860 { history.route("en5 · 192.168.1.1", at: time) }
                if t == 960 { history.interrupt(String(localized: "恢復監測"), at: base.addingTimeInterval(960)) }
                if (481..<960).contains(t) { continue }
                for n in [1, 2, 21, 22, 23] {
                    let ip = IPv4.parse("192.168.1.\(n)")!
                    let down = t >= 1920 && (n == 23 || n == 21 && t < 2160 || n == 22 && t < 2280)
                    let sample = PingSample(t: time, rtt: down ? nil : 2.1)
                    history.record(ip, sample: sample, state: down ? .down : .ok, interval: 2)
                    if t > 3300 { samples[ip, default: []].append(sample) }
                }
                if t == 480 { history.interrupt(String(localized: "Mac 休眠"), at: time, gap: .sleep) }
            }
            quality.loadDemo(samples, now: base.addingTimeInterval(3600))
            quality.paused = false
            quality.denied = false
            quality.interval = 2
            quality.history = history
            quality.page = 1
            quality.selected = IPv4.parse("192.168.1.23")
            selection.wrappedValue = .quality
        }

        func reportDemo() async {
            historyDemo()
            // Localized sample input only. Real project names and notes are always entered by the user.
            let examples: [String: (project: String, note: String, line: String)] = [
                "zh-Hant": ("一號產線網路改善工程", "連線異常，請安排複測並補測電表。", "工程備註第"),
                "zh-Hans": ("一号产线网络改造工程", "连接异常，请安排复测并补测电表。", "工程备注第"),
                "en": ("Line 1 network upgrade", "Check connectivity again and record the meter reading.", "Field note"),
                "ja": ("第1ラインのネットワーク改善工事", "接続を再確認し、電力計の測定値を記録してください。", "作業メモ"),
                "ko": ("1호 라인 네트워크 개선 공사", "연결 상태를 다시 확인하고 전력계 측정값을 기록하세요.", "작업 메모")
            ]
            let example = examples[Bundle.main.preferredLocalizations.first ?? ""] ?? examples["zh-Hant"]!
            mainWindow()?.setContentSize(NSSize(width: 1340, height: 860))
            let t = quality.now
            let hosts = (1...68).map { n -> SnapshotHost in
                var h = ScanHost(ipValue: IPv4.parse("192.168.1.\(n)")!)
                h.name = "internal-\(n).test"
                h.mac = String(format: "02:FA:10:AB:CD:%02X", n)
                h.ports = [OpenPort(port: 443, service: "HTTPS", banner: "private-banner")]
                return SnapshotHost(h, alias: "控制站代號\(n)")
            }
            let before = ScanSnapshot(siteID: model.site.id, name: String(localized: "施工前"), time: t.addingTimeInterval(-21600),
                                      targets: hosts.map { IPv4.parse($0.ip)! }, ports: [443], observed: Array(hosts.dropLast(2)))
            let after = ScanSnapshot(siteID: model.site.id, name: String(localized: "完工"), time: t,
                                     targets: hosts.map { IPv4.parse($0.ip)! }, ports: [443], observed: hosts)
            try! await model.archive.save(before)
            try! await model.archive.save(after)
            let sample = ReportEvidence(siteID: model.site.id, kind: .traffic, source: "192.168.1.2 · IF-MIB · 5 min",
                                        time: t, readings: [.init("ifIndex 1002", value: 0, time: t)])
            try! model.evidence.save(sample)
            let input = ReportInput(site: model.site, snapshots: [before,after], evidence: [sample], history: quality.history)
            var d = input.initial()
            d.project = example.project
            d.engineer = "QA-Inspector-791"
            d.masks.insert(.engineer)
            d.minDevices = 68
            d.qualityIPs = [IPv4.parse("192.168.1.23")!]
            d.sections.remove(.diagnostics)
            d.note = "控制站代號23 (192.168.1.23) · " + example.note
            model.reportDraft = d
            let env = ProcessInfo.processInfo.environment
            if let folder = env["NETSCAN_QA_DIR"] {
                func write(_ key: String) {
                    let pdf = try! ReportPDF.render(AcceptanceReport(input, d), logo: nil)
                    let name = (env["NETSCAN_QA_PREFIX"] ?? "") + key + ".pdf"
                    try! pdf.write(to: URL(fileURLWithPath: folder).appendingPathComponent(name), options: .atomic)
                }
                write("report")
                // Replay a legacy Traditional Chinese archive and a language-neutral reading together.
                let diagnostic = ReportEvidence(siteID: model.site.id, kind: .diagnostics, source: "192.168.1.23",
                    time: t, readings: [
                        .init("本機介面 · 使用中的 IPv4 介面", value: 8, unit: "ms", status: .passed, time: t),
                        .init("預設閘道 · 預設路由", value: 4, unit: "ms", status: .passed, time: t),
                        .init("DNS 解析 · internal-23.test · IPv4 · 2 s", value: 10, unit: "ms", status: .passed, time: t),
                        .init("192.168.1.23 · TCP 443 · 2 s", value: 12, unit: "ms", status: .passed, time: t, check: .service)
                    ], dnsName: "internal-23.test")
                let meter = ReportEvidence(siteID: model.site.id, kind: .modbus,
                    source: "192.168.1.23 · Unit 1 · holdingRegisters", time: t,
                    readings: [.init("100 · L1", value: 230.5, unit: "V", time: t)])
                let mixed = ReportInput(site: model.site, snapshots: [before, after], evidence: [sample,diagnostic,meter], history: quality.history)
                var switched = d
                switched.sections.insert(.diagnostics)
                switched.sources[.diagnostics] = diagnostic.id
                switched.sources[.modbus] = meter.id
                let decoded = try! JSONDecoder().decode(ReportEvidence.self, from: JSONEncoder().encode(diagnostic))
                precondition(decoded.displayLabel(decoded.readings[0]).hasPrefix(DiagnosticCheck.local.title))
                let data = try! ReportPDF.render(AcceptanceReport(mixed, switched), logo: nil)
                let file = (env["NETSCAN_QA_PREFIX"] ?? "") + "switched.pdf"
                try! data.write(to: URL(fileURLWithPath: folder).appendingPathComponent(file), options: .atomic)
                if let path = env["NETSCAN_QA_LOGO"], let image = NSImage(contentsOfFile: path) {
                    let logo = ReportPDF.rasterLogo(image)
                    precondition(logo != nil)
                    let data = try! ReportPDF.render(AcceptanceReport(input, d), logo: logo)
                    let directory = URL(fileURLWithPath: folder)
                    try! data.write(to: directory.appendingPathComponent((env["NETSCAN_QA_PREFIX"] ?? "") + "logo.pdf"))
                    let panel = NSSavePanel()
                    let filename = "cancel-" + UUID().uuidString + ".pdf"
                    panel.directoryURL = directory
                    panel.nameFieldStringValue = filename
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { panel.cancel(nil) }
                    let saved = try! await ReportPDF.save(data, panel: panel, allowed: { true })
                    precondition(!saved && !FileManager.default.fileExists(atPath: directory.appendingPathComponent(filename).path))
                    print("QA report: logo rendered, cancel left no file")
                }
                d.before = nil
                d.note += "\n" + (1...110).map { "\(example.line) \($0) · \(example.note) internal-23.test 02:FA:10:AB:CD:17 QA-Inspector-791" }.joined(separator: "\n")
                write("long")
            }
            selection.wrappedValue = .report
        }

        func diagnostics(_ scenario: Int) async {
            let size = scenario == 2 ? NSSize(width: 1000, height: 600) : NSSize(width: 1230, height: 790)
            deviceDemo(model, selection: selection, size: size, editing: false)
            let model = model.diagnostics
            var list = DiagnosticList()
            list.name = "Plant A"
            list.offline = false
            list.target = "192.168.1.41"
            list.dns = "hmi.plant.test"
            list.port = "443"
            model.select(list)
            selection.wrappedValue = .diagnostics
            try? await Task.sleep(for: .milliseconds(100))
            model.start { check, _, current in
                var d = current
                switch check {
                case .local:
                    d.interfaces = [.init("en0","10.0.0.36","Wi-Fi"), .init("en5","192.168.1.36","USB Ethernet"), .init("utun4","172.20.0.6","VPN")]
                case .gateway:
                    d.tableAvailable = true
                    d.gateways = ["en0 · 10.0.0.1"]
                case .dns: d.resolved = scenario == 2 ? [] : ["192.168.1.41"]
                case .route: d.routeDevice = "en5"
                case .latency: d.latency = 4.2
                case .service:
                    d.service = .passed
                    if scenario != 1 { d.source = "192.168.1.36" }
                }
                try? await Task.sleep(for: .milliseconds(12))
                return d
            }
            while model.active != nil { try? await Task.sleep(for: .milliseconds(20)) }
        }

        func decode(_ address: Int, wide: Bool, narrow: Bool = false) async {
            let size = narrow ? NSSize(width: 1000, height: 600) : NSSize(width: 1320, height: 820)
            deviceDemo(model, selection: selection, size: size, editing: false, hostPage: true)
            showInspector.wrappedValue = true
            let plc = model.hosts[IPv4.parse("192.168.1.21")!]!
            let host = model.session(for: plc.favoriteKey)
            host.step = .modbus
            try? await Task.sleep(for: .milliseconds(200))
            host.modbus.previewDemo(address: address, wide: wide)
        }

        func panelDemo(_ count: Int, table: Bool = false) {
            model.namingSnapshot = false
            model.capture = nil
            let size = count <= 8 ? NSSize(width: 1000, height: 600) : NSSize(width: 1340, height: 860)
            deviceDemo(model, selection: selection, size: size, editing: false)
            let key = model.hosts[IPv4.parse("192.168.1.2")!]!.favoriteKey
            let host = model.session(for: key)
            host.step = .traffic
            selection.wrappedValue = .host(key)
            showInspector.wrappedValue = true
            var names = (0..<count).map { "Gi1/0/\($0 + 1)" }
            if count > 8 { names += (1...4).map { (count == 48 ? "SFP+" : "SFP") + String($0) } }
            names += ["Vlan1", "Loopback0", "Port-channel2"]
            let list = names.enumerated().map { k, name in
                NetInterface(index: UInt32(10003 + k * 3), name: name, up: true, speedMbps: k < count ? 1000 : 10000)
            }
            let start = Date().addingTimeInterval(-300)
            var readings: [Traffic.Reading] = []
            var totals = [UInt64](repeating: 0, count: list.count)
            for i in 0...60 {
                var counters: [UInt32: Traffic.Counters] = [:]
                var health: [UInt32: InterfaceHealth] = [:]
                for (k, item) in list.enumerated() {
                    let n = k + 1
                    let disabled = n > 15 && n <= count && n % 3 == 0
                    let down = disabled || (n == 7 && i >= 55) || (n == 9 && (50..<58).contains(i))
                    if !down && n != 3 { totals[k] += UInt64(180_000_000 + 90_000_000 * sin(Double(i + n) / 4)) }
                    counters[item.index] = .init(totals[k], totals[k] / 3)
                    health[item.index] = .init(admin: disabled ? 2 : 1, oper: down ? 2 : 1, discontinuity: 0,
                        values: [.inErrors: n == 2 && i == 60 ? 106 : 100, .outErrors: 0,
                                 .inDiscards: 0, .outDiscards: n == 4 && i >= 56 ? 12 : 0],
                        failed: n == 12 && i == 60)
                }
                readings.append(.init(t: start.addingTimeInterval(Double(i * 5)), counters: counters, wide: true,
                                      uptime: UInt32(10000 + i * 500), health: health))
            }
            let step = host.traffic
            step.loadDemo(list, readings: readings)
            step.panel = !table && !step.ports.isEmpty
            step.selected = 10006
            step.allEvents = true
            if count == 48 { step.draft = step.layout }
            if table { step.filter = .attention }
        }

        return [
            Scenario(id: "01-empty", title: "第一次開啟",
                     expect: "掃描列在最上方；下面顯示「共 254 個位址、49 個 port」；引導說明在下方空白區域的正中央（垂直、水平都置中），提到 ⌘R 與區域網路權限。") {
                selection.wrappedValue = .all
                model.range = "192.168.0.0/24"
                model.portsText = ""
            },
            Scenario(id: "02-range-large", title: "網段很大時的提醒",
                     expect: "網段 10.0.0.0/16：掃描列下方出現橙色警告，說範圍很大、掃描可能要好幾分鐘。") {
                model.range = "10.0.0.0/16"
            },
            Scenario(id: "03-range-invalid", title: "網段打錯",
                     expect: "網段 192.168.0.300：停止打字約 0.6 秒後，掃描列下方才出現紅色錯誤；打字當下不會一個字就跳錯。") {
                model.range = "192.168.0.300"
                try? await Task.sleep(for: .milliseconds(900))
            },
            Scenario(id: "03b-cidr-host-bits", title: "ip/n 的 IP 不是網段開頭",
                     expect: "網段 192.168.1.5/24：下方橙色提醒「不是網段開頭，實際會掃 192.168.1.0/24（192.168.1.1～192.168.1.254）」，旁邊有「改成 192.168.1.0/24」按鈕。") {
                model.range = "192.168.1.5/24"
                try? await Task.sleep(for: .milliseconds(900))
            },
            Scenario(id: "04-scanning", title: "掃描進行中",
                     expect: "工具列有進度條；掃描按鈕變成「停止」；表格邊掃邊出現。") {
                model.range = "127.0.0.1"
                model.startScan()
            },
            Scenario(id: "05-results", title: "所有主機（掃描結果）",
                     expect: "表格欄位都看得到；上方篩選有數量；底部有「按兩下一列打開主機頁」與匯出 CSV；左側列出主機。") {
                await waitScan()
            },
            Scenario(id: "05b-new-devices", title: "掃描結果有新裝置",
                     expect: "大數字多一個橙色的「1 台新裝置」；那台主機的位址旁有橙色「新」；右側下一步第一個是「open .x 查看新裝置」。") {
                if let h = model.sortedHosts.first { model.newKeys = [h.favoriteKey] }
            },
            Scenario(id: "06-host-ports", title: "主機頁：Port",
                     expect: "上方是 Port｜SNMP｜Modbus 分段切換，旁邊只有一顆「▶ 掃描 Port」；下方是 Port 結果表格；右側設定欄只有這台的 port 欄位（有外框），底部沒有按鈕。") {
                showInspector.wrappedValue = true
                session.step = .ports
                selection.wrappedValue = .host(key)
            },
            Scenario(id: "06b-narrow", title: "視窗縮到最小",
                     expect: "視窗縮到最小（1000×600）：分段切換、執行按鈕、表格與右側設定欄都完整，沒有東西被切掉。") {
                if let w = mainWindow() { w.setContentSize(NSSize(width: 1000, height: 600)) }
                try? await Task.sleep(for: .milliseconds(500))
            },
            Scenario(id: "07-inspector-hidden", title: "設定欄關起來時",
                     expect: "右側設定欄收起，左側邊欄維持展開（開關設定欄時左側不會先收合再展開）。") {
                QARunner.sidebarChanges = 0
                let mins = await measureToggles(showInspector)
                print("QA sidebar before/min pairs=\(mins)")
                print("QA sidebarChanges=\(QARunner.sidebarChanges)")
                if let w = mainWindow() { w.setContentSize(NSSize(width: 1280, height: 800)) }
                setSidebarWidth(250)   // 量測時拉寬過，還原給後面的截圖
            },
            Scenario(id: "07b-open-from-list", title: "從所有主機點進主機頁",
                     expect: "視窗 1027 寬、從「所有主機」點進主機頁（設定欄隨之出現）：左側邊欄維持原寬度，設定欄完整顯示。") {
                showInspector.wrappedValue = true
                mainWindow()?.setContentSize(NSSize(width: 1027, height: 660))
                var log: [String] = []
                for _ in 0..<3 {
                    selection.wrappedValue = .all
                    try? await Task.sleep(for: .milliseconds(600))
                    let before = sidebarWidth()
                    selection.wrappedValue = .host(key)
                    var low = before
                    for _ in 0..<60 { try? await Task.sleep(for: .milliseconds(12)); low = min(low, sidebarWidth()) }
                    log.append("\(Int(before))->min \(Int(low)) end \(Int(sidebarWidth()))")
                }
                print("QA open-from-list", log)
            },
            Scenario(id: "08-snmp-error", title: "SNMP 失敗時的錯誤訊息",
                     expect: "切到 SNMP：分段切換旁的按鈕變成「▶ 開始 Walk」；下方紅色錯誤（含警告圖示）文字完整、可換行。") {
                showInspector.wrappedValue = true
                session.step = .snmp
                session.perform { await session.snmp.run(ip: "127.0.0.1", account: key) }
                await waitSession()
            },
            Scenario(id: "09-snmp-sheet-v2c", title: "SNMP 連線設定（v2c）",
                     expect: "設定視窗高度剛好包住內容；版本、Port（附範圍說明）、Community、存進鑰匙圈、按鈕都看得到。") {
                session.editingSNMP = true
            },
            Scenario(id: "10-snmp-sheet-v3", title: "SNMP 連線設定（v3，資料不完整）",
                     expect: "v3 沒填使用者：底部紅字「請填使用者名稱」，「完成」按鈕變灰不能按；按鈕沒被擠出視窗。") {
                session.editingSNMP = false
                try? await Task.sleep(for: .milliseconds(500))
                session.snmp.creds.version = .v3
                session.snmp.creds.user = ""
                session.editingSNMP = true
            },
            Scenario(id: "11-modbus", title: "主機頁：Modbus 步驟",
                     expect: "右側設定欄分成「連線」「讀取」；可輸入的欄位（Port、Unit ID、起始位址、數量）都有外框，一眼看得出能輸入；多筆寫入在表格下方，Unit ID 掃描收在可展開區塊。") {
                session.editingSNMP = false
                session.snmp.creds = SNMPCredentials()
                try? await Task.sleep(for: .milliseconds(500))
                session.step = .modbus
            },
            Scenario(id: "12-modbus-confirm", title: "Modbus 寫入確認",
                     expect: "確認對話框寫清楚主機、unit、位址與值；預設（藍色）按鈕是「取消」，不是「寫入」。") {
                if let ticket = model.policy.gate.ticket {
                    session.modbus.pendingWrite = .init(target: .holding, address: 4, values: [55], ticket: ticket)
                }
            },
            Scenario(id: "13-run-port", title: "執行 Port 之後",
                     expect: "三個工具各自獨立：在 Port 按「掃描 Port」只重掃 port，完成後狀態顯示 ✓ 與開放數；沒有「全部執行」，工具列也沒有第二顆執行鈕。") {
                session.modbus.pendingWrite = nil
                try? await Task.sleep(for: .milliseconds(500))
                session.step = .ports
                model.run(key: key)
                try? await Task.sleep(for: .milliseconds(200))
                await waitSession()
            },
            Scenario(id: "13b-snmp-large", title: "SNMP Walk 大量結果",
                     expect: "對本機測試 agent 走整棵樹（約上萬筆）：結果邊收邊顯示，App 不會卡住或閃退；完成後狀態顯示筆數與時間。") {
                guard let port = ProcessInfo.processInfo.environment["NETSCAN_QA_SNMP_PORT"].flatMap(UInt16.init) else { return }
                session.snmp.creds = SNMPCredentials()
                session.snmp.creds.port = port
                session.snmp.rootText = "1.3.6.1"
                session.step = .snmp
                session.perform { await session.snmp.run(ip: "127.0.0.1", account: key) }
                // 跑的同時切換步驟與設定欄，模擬使用者操作
                for i in 0..<6 {
                    try? await Task.sleep(for: .milliseconds(400))
                    showInspector.wrappedValue.toggle()
                                        session.step = i.isMultiple(of: 2) ? .ports : .snmp
                }
                session.step = .snmp
                showInspector.wrappedValue = true
                await waitSession()
            },
            Scenario(id: "13c-mib", title: "匯入 MIB 檔後的 SNMP 結果",
                     expect: "右側設定欄的「MIB 檔」列出匯入的 MIB 與定義數；結果的名稱改用 MIB（例如 ifOperStatus.1），列舉值顯示成 up (1)；選一列時下方顯示 MIB 說明；表格上方是分頁（第 1–100 筆，共 N 筆）。") {
                let dir = URL(fileURLWithPath: "/usr/share/snmp/mibs")
                let names = ["SNMPv2-SMI", "SNMPv2-TC", "SNMPv2-CONF", "SNMPv2-MIB", "IF-MIB", "IANAifType-MIB", "HOST-RESOURCES-MIB"]
                MIBLibrary.shared.importURLs(names.map { dir.appendingPathComponent("\($0).txt") })
                while MIBLibrary.shared.loading || MIBLibrary.shared.index.isEmpty { try? await Task.sleep(for: .milliseconds(100)) }
                // 再匯入一次資料夾裡已經有的同一個檔案：檔案不能因此不見
                let lib = MIBLibrary.shared
                let before = lib.index.modules.count
                lib.importURLs([lib.folder.appendingPathComponent("IF-MIB.txt")])
                try? await Task.sleep(for: .milliseconds(300))
                while lib.loading { try? await Task.sleep(for: .milliseconds(100)) }
                print("QA mib reimport before=\(before) after=\(lib.index.modules.count) ifmib=\(FileManager.default.fileExists(atPath: lib.folder.appendingPathComponent("IF-MIB.txt").path)) error=\(lib.error ?? "-")")
                session.snmp.rootText = "1.3.6.1.2.1.2.2.1.8"   // ifOperStatus
                session.step = .snmp
                session.perform { await session.snmp.run(ip: "127.0.0.1", account: key) }
                await waitSession()
                NotificationCenter.default.post(name: QARunner.selectFirstSNMPRow, object: nil)
                try? await Task.sleep(for: .milliseconds(300))
            },
            Scenario(id: "13d-connect-sheet", title: "直接連線到主機",
                     expect: "「直接連線到主機」視窗：輸入 IP、選要先打開的工具（Port｜SNMP｜Modbus）；IP 格式不對時紅字提示、「開啟」不能按。") {
                connecting.wrappedValue = true
            },
            Scenario(id: "13e-manual-host", title: "手動輸入的主機",
                     expect: "沒掃描過的 192.0.2.10 出現在左側主機清單，主機頁直接切在 SNMP；提示「沒偵測到 161/udp，仍可執行」，可以直接按「開始 Walk」。") {
                connecting.wrappedValue = false
                try? await Task.sleep(for: .milliseconds(400))
                if let k = try? model.openManualHost("192.0.2.10") {
                    model.session(for: k).step = .snmp
                    selection.wrappedValue = .host(k)
                }
            },
            Scenario(id: "14-favorites", title: "我的最愛",
                     expect: "卡片顯示名稱、在線狀態、IP 與 port；左側這台只出現在「我的最愛」區，不會在「主機」區重複；工具列是「↻ 重掃最愛」。") {
                if let h = model.host(for: key), model.favoriteKey(for: h) == nil { model.toggleFavorite(h) }
                selection.wrappedValue = .favorites
            },
            Scenario(id: "15-local", title: "本機連線",
                     expect: "表格列出程式與 port；右側設定欄在沒選列時顯示「選一列查看程式細節」；上方有篩選與「重新整理」。") {
                selection.wrappedValue = .local
                try? await Task.sleep(for: .milliseconds(1500))   // 等 lsof
            },
            Scenario(id: "15b-local-toggle", title: "本機連線：開關設定欄",
                     expect: "在本機連線頁開關設定欄（包含左側邊欄拉寬到 320 的情況），左側邊欄寬度都不變。") {
                let mins = await measureToggles(showInspector)
                print("QA local sidebar before/min pairs=\(mins)")
                showInspector.wrappedValue = true
                mainWindow()?.setContentSize(NSSize(width: 1280, height: 800))
                setSidebarWidth(250)
                try? await Task.sleep(for: .milliseconds(400))
            },
            Scenario(id: "17-update", title: "有新版本",
                     expect: "對話框標題列是「update v9.9」與目前版本；中間的版本說明有粗體標題、對齊的表格（沒有 | 與 --- 符號）、• 清單與等寬的行內程式碼；右下是「稍後」與橙色「更新並重新開啟」，左下是「查看說明」。") {
                selection.wrappedValue = .all
                // 跟實際一樣：視窗先以「檢查中」打開，查到之後才換成有新版本
                Updater.shared.state = .checking
                Updater.shared.showing = true
                try? await Task.sleep(for: .milliseconds(500))
                Updater.shared.state = .available(Release(version: "9.9", notes: """
                    ## 下載哪一個

                    | 適用 | DMG（建議） | ZIP |
                    |---|---|---|
                    | Apple 晶片的 Mac | `NetScanner-v9.9-AppleSilicon-M-arm64.dmg` | `…-arm64.zip` |
                    | Intel 處理器的 Mac | `NetScanner-v9.9-Intel-x86_64.dmg` | `…-x86_64.zip` |

                    已安裝 v0.5.1：選單「NetScanner › 檢查更新…」→「更新並重新開啟」即可。

                    ## 新功能

                    **路由設定檔**
                    - 把服務順序、IP 設定和靜態路由存成一組，一鍵切換。
                    - 在指令列打 `wake .20` 叫醒設備。
                    """,
                                                          page: URL(string: "https://github.com/huan5678/NetScanner/releases")!, assets: [:]))
                Updater.shared.showing = true
                try? await Task.sleep(for: .milliseconds(600))
            },
            Scenario(id: "17b-up-to-date", title: "已是最新版本",
                     expect: "對話框顯示「已經是最新版本。」，只有「稍後」按鈕。") {
                Updater.shared.state = .upToDate
                try? await Task.sleep(for: .milliseconds(400))
            },
            Scenario(id: "16-routes", title: "本機路由",
                     expect: "列出服務順序（含裝置名稱與上下移動鈕）、選中服務的 IPv4 設定與靜態路由、目前的路由表（不含 ARP 快取）；沒有設定欄。") {
                Updater.shared.showing = false   // 前面「有新版本」情景開的對話框
                selection.wrappedValue = .routes
                try? await Task.sleep(for: .milliseconds(2000))   // 等 networksetup、netstat
            },
            Scenario(id: "16b-route-profiles", title: "本機路由：設定檔",
                     expect: "最上方多一個「設定檔」區塊：選單選著「公司」，旁邊有「刪除」和橙色「套用設定檔…」，右下有「存成設定檔…」。") {
                let lan = routes.services.first { $0.device != nil && $0.name != "Wi-Fi" }?.name ?? "Ethernet"
                routes.profiles = [RouteProfile(
                    name: "公司", order: ["Wi-Fi", lan, "Dock LAN"],
                    configs: [lan: ServiceConfig(manual: true, ip: "10.10.1.50", mask: "255.255.255.0", router: "10.10.1.1")],
                    routes: [lan: [StaticRoute(destination: "10.0.0.0", mask: "255.0.0.0", gateway: "10.10.1.1")]])]
                routes.profile = "公司"
            },
            Scenario(id: "16c-route-profile-confirm", title: "套用設定檔前的確認",
                     expect: "對話框標題「套用設定檔「公司」（略過這台沒有的服務：Dock LAN）」，內容列出只有差異的 networksetup 指令（-setmanual、-setadditionalroutes、-ordernetworkservices）。不要按「輸入密碼並套用」。") {
                await routes.confirmProfile()
                try? await Task.sleep(for: .milliseconds(500))
            },
            Scenario(id: "16d-route-auto", title: "本機路由：設定檔的自動套用條件",
                     expect: "設定檔區最上方顯示目前網路（服務、介面、gateway）與「符合『公司』，但目前的設定跟它不同」，右邊是橙色「套用『公司』…」；下面是三組設定檔的表格（公司那列的「現在」是橙色「符合 · 設定不同」）；再下面是「公司」的條件：網路服務、gateway 網段與「用目前的網路」；最後是「偵測到符合的網路時通知我」開關。") {
                routes.pending = nil
                selection.wrappedValue = .routes
                await routes.reload()
                guard let n = routes.network else { return }
                let subnet = n.gateway.flatMap { IPv4.parse($0) }.map { IPv4.string($0 & 0xFFFF_FF00) + "/24" } ?? ""
                routes.profiles = [
                    RouteProfile(name: "公司", order: routes.services.map(\.name).reversed(), configs: [:], routes: [:],
                                 trigger: RouteTrigger(service: n.service, subnet: subnet)),
                    RouteProfile(name: "家裡", order: [], configs: [:], routes: [:], trigger: RouteTrigger(service: "Wi-Fi", subnet: "192.168.50.0/24")),
                    RouteProfile(name: "機房", order: [], configs: [:], routes: [:], trigger: RouteTrigger(subnet: "10.20.0.0/16")),
                ]
                routes.profile = "公司"
                await routes.refreshMatch()
                try? await Task.sleep(for: .milliseconds(500))
            },
            Scenario(id: "18-wake", title: "喚醒主機（Wake-on-LAN）",
                     expect: "主機頁標題右邊有「喚醒」按鈕（有 MAC 的主機才有）；標題下方一行灰字「已送出喚醒封包，等待 192.168.1.20 回應…」。") {
                routes.pending = nil
                routes.profiles = []
                let ip = IPv4.parse("192.168.1.20")!
                var nas = ScanHost(ipValue: ip)
                nas.name = "NAS"
                nas.mac = "AA:BB:CC:DD:EE:20"
                model.hosts[ip] = nas
                model.wakeNote = AppModel.WakeNote(mac: "AA:BB:CC:DD:EE:20", text: String(localized: "已送出喚醒封包，等待 \(IPv4.string(ip)) 回應…"), failed: false)
                selection.wrappedValue = .host("AA:BB:CC:DD:EE:20")
            },
            Scenario(id: "19a-quality-empty", title: "連線品質：還沒有主機",
                     expect: "標題「ping 0 台」；下面是「還沒有要監測的主機」與說明，以及一顆橙色按鈕（監測我的最愛或先掃描網段）。") {
                quality.loadDemo([:], now: Date())
                selection.wrappedValue = .quality
            },
            Scenario(id: "19b-quality", title: "連線品質：監測 6 台",
                     expect: "大數字 4 台正常、1 台不穩（橙）、1 台斷線（橙）；延遲比較圖灰線正常、橙線有問題、黑線是選取的主機；表格每列有小延遲圖與時間色帶；下方是 .23 核心交換器的詳細圖，掉封包處有橙色短線；側邊欄「連線品質」顯示 2。") {
                let names = [(1, "路由器"), (20, "NAS"), (23, "核心交換器"), (30, "PLC-A"), (31, "PLC-B"), (50, "印表機")]
                for (n, name) in names {
                    let ip = IPv4.parse("192.168.1.\(n)")!
                    var h = model.hosts[ip] ?? ScanHost(ipValue: ip)
                    h.name = name
                    model.hosts[ip] = h
                }
                quality.loadDemo(demoSamples(), now: Date())
                quality.selected = IPv4.parse("192.168.1.23")
                selection.wrappedValue = .quality
            },
            Scenario(id: "20a-modbus-poll", title: "Modbus 輪詢中（本機測試伺服器）",
                     expect: "執行鈕是「停止輪詢」；狀態行「輪詢中 · 每 250 ms · 第 N 次 · 讀取失敗 0 次」；上方是位址 0 的趨勢大圖，下方 8 列各有小趨勢圖；右側「輪詢」開關打開、多筆寫入的說明改成「輪詢中不能寫入」。") {
                if let w = mainWindow() { w.setContentSize(NSSize(width: 1100, height: 720)) }
                let ip = IPv4.parse("127.0.0.1")!
                if model.hosts[ip] == nil { model.hosts[ip] = ScanHost(ipValue: ip) }
                let key = model.hosts[ip]!.favoriteKey
                let s = model.session(for: key)
                s.step = .modbus
                s.modbus.port = UInt16(ProcessInfo.processInfo.environment["NETSCAN_QA_MODBUS_PORT"] ?? "15020") ?? 15020
                s.modbus.table = .holdingRegisters
                s.modbus.start = 0
                s.modbus.count = 8
                s.modbus.format = .uint16
                s.modbus.polling = true
                s.modbus.pollInterval = 0.25
                showInspector.wrappedValue = true
                selection.wrappedValue = .host(key)
                model.run(key: key)
                try? await Task.sleep(for: .seconds(6))
            },
            Scenario(id: "20b-modbus-trend", title: "Modbus 輪詢：5 分鐘的趨勢",
                     expect: "停止後保留趨勢；大圖是位址 4，中段掉到約 900，有淡橙色讀取失敗直條；各列小圖各自縮放；狀態行「已停止輪詢」。") {
                let ip = IPv4.parse("127.0.0.1")!
                let s = model.session(for: model.hosts[ip]!.favoriteKey)
                s.stop()
                try? await Task.sleep(for: .milliseconds(600))
                var tr = ModbusTrend(addresses: Array(0..<8))
                let now = Date()
                for i in 0..<600 {
                    let t = now.addingTimeInterval(Double(i - 599) * 0.5)
                    if [240, 241, 500].contains(i) { tr.record(t, regs: nil, rows: nil); continue }
                    func r(_ a: Double) -> Double { Double.random(in: -a...a) }
                    let v: [Double] = [235 + 15 * sin(Double(i) / 90) + r(2), 1013 + r(3), 1200 + Double(i / 8), (360..<420).contains(i) ? 0 : 1,
                                       (470..<490).contains(i) ? 900 + r(20) : 1450 + r(8), 52 + 4 * sin(Double(i) / 40) + r(1), i >= 495 ? 3 : 0, 2205 + r(5)]
                    let regs = v.map { UInt16(max(0, $0.rounded())) }
                    tr.record(t, regs: regs, rows: ModbusFormat.uint16.rows(regs, start: 0, wordSwap: false))
                }
                s.modbus.trend = tr
                s.modbus.trendSelected = 4
            },
            Scenario(id: "21a-modbus-labels", title: "Modbus 位址標籤：趨勢顯示換算後的值",
                     expect: "表格多「名稱」欄：溫度、壓力…，位址 7 顯示「＋ 加標籤」；最新、最小、最大是換算後的值（23.x °C、101.x kPa）；大圖標題「位址 0 · 溫度」，數字後有 °C；右側「標籤 · 位址 0」顯示名稱、倍率 0.1、單位 °C 與「原始 … → … °C」預覽。") {
                let ip = IPv4.parse("127.0.0.1")!
                let s = model.session(for: model.hosts[ip]!.favoriteKey)
                s.stop()
                try? await Task.sleep(for: .milliseconds(600))
                s.modbus.labels = [
                    0: ModbusLabel(name: String(localized: "溫度"), scale: 0.1, unit: "°C"),
                    1: ModbusLabel(name: String(localized: "壓力"), scale: 0.1, unit: "kPa"),
                    2: ModbusLabel(name: String(localized: "計數器")),
                    3: ModbusLabel(name: String(localized: "運轉")),
                    4: ModbusLabel(name: String(localized: "轉速"), unit: "rpm"),
                    5: ModbusLabel(name: String(localized: "流量"), scale: 0.1, unit: "L/min"),
                    6: ModbusLabel(name: String(localized: "警報碼")),
                ]
                s.modbus.trendSelected = 0
            },
            Scenario(id: "21b-modbus-labels-read", title: "Modbus 位址標籤：一般讀取的表格",
                     expect: "一般讀取結果的表格有「名稱」欄，「值」顯示換算後的值加單位；沒有標籤的位址照舊顯示原始格式。") {
                let ip = IPv4.parse("127.0.0.1")!
                let s = model.session(for: model.hosts[ip]!.favoriteKey)
                s.modbus.trend = nil
                s.modbus.labelAddress = 7
            },
            Scenario(id: "22a-trace-live", title: "Traceroute：實際追 1.1.1.1",
                     expect: "主機頁 Trace 工具；狀態「持續追蹤中 · 每 1 秒 · 第 N 輪」；表格列出各跳的位址、掉封包、平均、最差與延遲長條；下方是選取那一跳的每輪延遲。") {
                if let w = mainWindow() { w.setContentSize(NSSize(width: 1100, height: 760)) }
                guard let key = try? model.openManualHost("1.1.1.1") else { return }
                let s = model.session(for: key)
                s.step = .trace
                s.trace.interval = 1
                s.trace.maxHops = 12
                showInspector.wrappedValue = true
                selection.wrappedValue = .host(key)
                model.run(key: key)
                try? await Task.sleep(for: .seconds(9))
            },
            Scenario(id: "22b-trace-demo", title: "Traceroute：第 3 跳開始變慢、第 4 跳不回應",
                     expect: "大數字：6 跳、到目標平均約 4x ms、掉封包 2.8%、#3（橙色）；第 3 跳的長條與「+3x ms」是橙色；第 4 跳顯示「* * *」與「不回應」；下方是第 3 跳 36 輪的長條圖，偶爾有橙色尖峰，有一輪底部是深橙短條。") {
                guard let key = try? model.openManualHost("1.1.1.1") else { return }
                let s = model.session(for: key)
                s.stop()
                try? await Task.sleep(for: .milliseconds(800))
                s.step = .trace
                selection.wrappedValue = .host(key)
                var seed: UInt64 = 7
                func rnd() -> Double { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Double(seed >> 11) / Double(1 << 53) }
                let rounds: [[Traceroute.Hop]] = (0..<36).map { i in
                    let base = 30 + (rnd() - 0.5) * 8 + (rnd() < 0.14 ? 40 + rnd() * 45 : 0), lost = i == 22
                    return [
                        .init(n: 1, ip: "192.168.1.1", ms: 0.8 + rnd() * 0.5),
                        .init(n: 2, ip: "10.0.0.1", ms: 1.4 + rnd()),
                        .init(n: 3, ip: lost ? nil : "10.10.0.1", ms: lost ? nil : base),
                        .init(n: 4, ip: nil, ms: nil),
                        .init(n: 5, ip: lost ? nil : "10.20.0.1", ms: lost ? nil : base + 2.5 + rnd() * 0.6),
                        .init(n: 6, ip: lost ? nil : "1.1.1.1", ms: lost ? nil : base + 3.2 + rnd() * 0.6),
                    ]
                }
                s.trace.loadDemo(rounds, target: "1.1.1.1")
            },
            Scenario(id: "23a-traffic-live", title: "介面流量：實際監看本機 snmpd",
                     expect: "主機頁 Traffic 工具；狀態「監看中 · 每 2 秒 · 第 N 次 · 讀取失敗 0 次 · 64 位元計數器」；表格列出 lo0、en0 等介面與速率；上方是選取介面的進出流量圖。") {
                if let w = mainWindow() { w.setContentSize(NSSize(width: 1100, height: 760)) }
                let ip = IPv4.parse("127.0.0.1")!
                if model.hosts[ip] == nil { model.hosts[ip] = ScanHost(ipValue: ip) }
                let key = model.hosts[ip]!.favoriteKey
                let s = model.session(for: key)
                s.stop()
                try? await Task.sleep(for: .milliseconds(600))
                s.step = .traffic
                s.snmp.creds.port = UInt16(ProcessInfo.processInfo.environment["NETSCAN_QA_SNMP_PORT"] ?? "16161") ?? 16161
                s.traffic.interval = 2
                showInspector.wrappedValue = true
                selection.wrappedValue = .host(key)
                model.run(key: key)
                try? await Task.sleep(for: .seconds(9))
            },
            Scenario(id: "23b-traffic-demo", title: "介面流量：交換器 5 分鐘的示範資料",
                     expect: "大數字：8/26 啟用中、全部進來／出去、最高使用率約 9x%（橙色，Gi1/0/24）；大圖是 Gi1/0/24，中段衝過 80% 虛線；表格依流量排序，使用率超過 80% 的用橙色。") {
                let ip = IPv4.parse("127.0.0.1")!
                let s = model.session(for: model.hosts[ip]!.favoriteKey)
                s.stop()
                try? await Task.sleep(for: .milliseconds(800))
                var seed: UInt64 = 5
                func rnd() -> Double { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Double(seed >> 11) / Double(1 << 53) }
                func n(_ a: Double) -> Double { (rnd() - 0.5) * 2 * a }
                // 名稱、說明、速率（Mbps）、進出流量（Mbps，依第 i 次）
                let ports: [(String, String, Double, (Int) -> Double, (Int) -> Double)] = [
                    ("Te1/1/1", "core-uplink", 10_000, { 2100 + 300 * sin(Double($0) / 9) + n(80) }, { 1800 + 200 * sin(Double($0) / 7) + n(60) }),
                    ("Gi1/0/24", "uplink-fw-01", 1000, { (40..<47).contains($0) ? 920 + n(25) : 420 + n(40) }, { _ in 180 + n(25) }),
                    ("Gi1/0/2", "NAS-01", 1000, { _ in 60 + n(10) }, { $0 >= 30 ? 310 + n(30) : 40 + n(8) }),
                    ("Gi1/0/1", "AP-3F-01", 1000, { 120 + 40 * sin(Double($0) / 5) + n(15) }, { _ in 35 + n(6) }),
                    ("Gi1/0/3", "cam-01", 100, { _ in 0.2 + n(0.05) }, { _ in 6 + n(0.6) }),
                    ("Gi1/0/7", "HMI", 100, { _ in 1.2 + n(0.3) }, { _ in 0.8 + n(0.2) }),
                    ("Gi1/0/5", "PLC-A", 100, { _ in 0.4 + n(0.08) }, { _ in 0.3 + n(0.05) }),
                    ("Gi1/0/12", "printer-2F", 100, { $0 == 52 ? 8 : 0.05 + n(0.02) }, { _ in 0.03 + n(0.01) }),
                ]
                var list = ports.enumerated().map { k, p in NetInterface(index: UInt32(k + 1), name: p.0, alias: p.1, up: true, speedMbps: p.2) }
                for k in 0..<18 { list.append(NetInterface(index: UInt32(100 + k), name: "Gi1/0/\(13 + k)", up: false, speedMbps: 1000)) }
                var totals = [UInt64](repeating: 0, count: ports.count * 2)
                let start = Date().addingTimeInterval(-300)
                var readings: [Traffic.Reading] = []
                for i in 0...60 {
                    if i > 0 {
                        for (k, p) in ports.enumerated() {
                            totals[2 * k] += UInt64(max(0, p.3(i)) * 1_000_000 / 8 * 5)
                            totals[2 * k + 1] += UInt64(max(0, p.4(i)) * 1_000_000 / 8 * 5)
                        }
                    }
                    var c: [UInt32: Traffic.Counters] = [:]
                    for k in ports.indices { c[UInt32(k + 1)] = .init(totals[2 * k], totals[2 * k + 1]) }
                    readings.append(.init(t: start.addingTimeInterval(Double(i) * 5), counters: c, wide: true))
                }
                s.traffic.loadDemo(list, readings: readings)
            },
            Scenario(id: "19c-quality-narrow", title: "連線品質：視窗縮到最小",
                     expect: "視窗 1000×600：表格八個欄位（位址到狀態）都看得到，沒有被切掉的欄。") {
                if let w = mainWindow() { w.setContentSize(NSSize(width: 1000, height: 600)) }
            },
            Scenario(id: "24a-device-list", title: "設備管理：清單",
                     expect: "名稱下方顯示位置，原始名稱保留，星號、IP、MAC、編輯鉛筆均可見。") {
                deviceDemo(model, selection: selection, size: NSSize(width: 1260, height: 800), editing: false)
            },
            Scenario(id: "24b-device-editor", title: "設備管理：列內編輯",
                     expect: "編輯區緊接在 .21 下方，六個欄位、原始名稱與取消、儲存可見。") {
                deviceDemo(model, selection: selection, size: NSSize(width: 1260, height: 800), editing: true)
            },
            Scenario(id: "24c-device-narrow", title: "設備管理：最小視窗",
                     expect: "1000×600 可捲動至編輯區並看見儲存。欄位對齊且沒有橫向裁切。") {
                deviceDemo(model, selection: selection, size: NSSize(width: 1000, height: 600), editing: true)
            },
            Scenario(id: "24d-device-host", title: "設備管理：主機頁",
                     expect: "主機頁有別名、原始名稱、註記、管理網址和編輯入口。") {
                showInspector.wrappedValue = true
                deviceDemo(model, selection: selection, size: NSSize(width: 1260, height: 800), editing: false, hostPage: true)
            },
            Scenario(id: "24e-device-host-editor", title: "設備管理：主機頁編輯",
                     expect: "主機頁在工具列下方使用同一份設備編輯表單，可捲動。") {
                showInspector.wrappedValue = true
                deviceDemo(model, selection: selection, size: NSSize(width: 1100, height: 720), editing: true, hostPage: true)
            },
            Scenario(id: "25a-decode", title: "Modbus 解碼比對",
                     expect: "位址 101 的 CC41 0000 在 BADC 顯示 25.5。") {
                await decode(101, wide: false)
            },
            Scenario(id: "25b-decode-wide", title: "64 位元比對",
                     expect: "位址 104 在 ABCDEFGH 顯示 25.5，各欄可查閱完整數值。") {
                await decode(104, wide: true)
            },
            Scenario(id: "25c-decode-narrow", title: "最小視窗",
                     expect: "位址 103，8001 的 Bit 15 與 0 亮起。") {
                await decode(103, wide: false, narrow: true)
            },
            Scenario(id: "25d-decode-end", title: "尾端缺值",
                     expect: "111 只剩一個暫存器，顯示缺值，下一個位址停用。") {
                await decode(111, wide: true)
            },
            Scenario(id: "27a-snapshots", title: "快照左右比對",
                     expect: "相同 MAC 換 IP、同 IP 換 MAC、名稱變更、缺 MAC、未再出現與新增。") {
                mainWindow()?.setContentSize(NSSize(width: 1280, height: 800))
                func device(_ n: Int, _ name: String, mac: Int?) -> SnapshotHost {
                    var h = ScanHost(ipValue: IPv4.parse("192.168.1.\(n)")!)
                    h.mac = mac.map { String(format: "02:AA:10:00:00:%02d", $0) }
                    h.name = name
                    return SnapshotHost(h)
                }
                let first = [device(40, "Collector", mac: 40), device(50, "Printer", mac: 50),
                             device(23, "Meter", mac: 23), device(30, "Sensor", mac: 30),
                             device(65, "Controller", mac: 65), device(8, "NAS-01", mac: 8)]
                let last = [device(41, "Collector", mac: 40), device(55, "Printer", mac: 50),
                            device(23, "Meter", mac: 73), device(30, "Sensor", mac: nil),
                            device(8, "NAS-02", mac: 8), device(31, "PLC-B", mac: 31), device(32, "Meter-B", mac: 32)]
                let targets = try! NetScan.parseRange("192.168.1.0/24")
                for (i, records) in [first, last].enumerated() {
                    let snapshot = ScanSnapshot(siteID: model.site.id, name: i == 0 ? "Before" : "After",
                                                time: Date().addingTimeInterval(Double(i - 1) * 3600),
                                                targets: targets, ports: [443], observed: records)
                    try! await model.archive.save(snapshot)
                }
                selection.wrappedValue = .snapshots
            },
            Scenario(id: "27b-history", title: "設備歷史",
                     expect: "顯示首次及最後觀測時間與位址變更。") {
                NotificationCenter.default.post(name: showHistory, object: nil)
            },
            Scenario(id: "27c-snapshots-narrow", title: "窄視窗快照比對",
                     expect: "1000 × 600 仍看得到左右兩次的 IP 與 MAC。") {
                NotificationCenter.default.post(name: showHistory, object: nil)
                mainWindow()?.setContentSize(NSSize(width: 1000, height: 600))
            },
            Scenario(id: "27d-snapshot-partial", title: "僅重查最愛",
                     expect: "未涵蓋的位址列為無法判定，不列為未再出現。手動加入但沒有觀測到的設備不列入快照。") {
                let h = ScanHost(ipValue: IPv4.parse("192.168.1.41")!)
                model.hosts[h.id] = h
                let prior = model.observedCount
                _ = try! model.openManualHost("192.0.2.199")
                precondition(model.observedCount == prior)
                model.finishScan(observed: [h], ips: [h.id], ports: [443], favoritesOnly: true, cancelled: false)
                var copy = model.capture!
                precondition(copy.hosts.count == 1 && copy.hosts.first?.ip == h.ip)
                copy.name = "Favorites"
                try! await model.archive.save(copy)
                model.savedSnapshot = copy.id
                selection.wrappedValue = .snapshots
            },
            Scenario(id: "27e-snapshot-save", title: "儲存快照",
                     expect: "顯示目標位址、檢查條件和觀測台數，名稱空白時不可儲存。") {
                let h = ScanHost(ipValue: IPv4.parse("192.168.1.41")!)
                model.finishScan(observed: [h], ips: [h.id], ports: [443], favoritesOnly: false, cancelled: false)
                model.savedSnapshot = nil
                model.namingSnapshot = true
            },
            Scenario(id: "28a-panel", title: "介面健康：28a-panel",
                     expect: "24 埠與 SFP 分組，錯誤增加 6，另有 3 個邏輯介面") { panelDemo(24, table: false) },
            Scenario(id: "28b-calibrate", title: "介面健康：28b-calibrate",
                     expect: "48 埠與 SFP+，側欄可校正") { panelDemo(48, table: false) },
            Scenario(id: "28c-panel-narrow", title: "介面健康：28c-panel-narrow",
                     expect: "最小視窗可捲動查看 8 埠") { panelDemo(8, table: false) },
            Scenario(id: "28d-attention", title: "介面健康：28d-attention",
                     expect: "需注意表格列出中斷、異常與讀取失敗") { panelDemo(24, table: true) },
            Scenario(id: "28e-unmapped", title: "介面健康：無法配對",
                     expect: "只有邏輯介面，停用面板切換，窄視窗仍能查看表格。") { panelDemo(0) },
            Scenario(id: "29a-templates", title: "點位範本", expect: "左右核對 ABCD 和 CDAB，4 新增、1 衝突、1 無效。") {
                deviceDemo(model, selection: selection, size: NSSize(width: 1260, height: 800), editing: false, hostPage: true)
                showInspector.wrappedValue = true
                let h = model.hosts[IPv4.parse("192.168.1.21")!]!
                let session = model.session(for: h.favoriteKey)
                var l = ModbusLabel(name: "功率", unit: "kW")
                l.encoding = PointEncoding(.float32, swap: false)
                ModbusLabels.save([102: l], host: model.site.key(h.favoriteKey), unit: 1, table: .holdingRegisters)
                session.step = .modbus
                session.modbus.unit = 1
                session.modbus.templateDemo = true
                session.modbus.templatesOpen = true
            },
            Scenario(id: "29b-templates-narrow", title: "點位範本窄視窗", expect: "仍可選擇設備及取消套用。") {
                mainWindow()?.setContentSize(NSSize(width: 1000, height: 600))
            },
            Scenario(id: "30a-path", title: "多網卡實測", expect: "預設 en0，實測 en5。") { await diagnostics(0) },
            Scenario(id: "30b-unknown", title: "多網卡不確定", expect: "不將預設路由視為實測。") { await diagnostics(1) },
            Scenario(id: "30c-dns", title: "窄視窗 DNS 失敗", expect: "名稱解析失敗，指定服務仍通過。") { await diagnostics(2) },
            Scenario(id: "31a-history", title: "監測時間軸", expect: "失聯 28 分鐘、未監測 8 分鐘，路由切換早於失聯。") { historyDemo() },
            Scenario(id: "31b-events", title: "合併事件", expect: "三台失聯，兩台恢復，一台仍失聯。") {
                historyDemo()
                quality.page = 2
            },
            Scenario(id: "31c-menu", title: "選單列內容預覽", expect: "一台失聯，與主畫面一致。") {
                historyDemo()
                quality.previewMenu = true
            },
            Scenario(id: "31d-narrow", title: "暫停與通知遭拒", expect: "沒有通知權限仍能查看歷史。") {
                quality.previewMenu = false
                historyDemo()
                quality.paused = true
                quality.denied = true
                mainWindow()?.setContentSize(NSSize(width: 1000, height: 600))
            },
            Scenario(id: "31e-settings", title: "通知與保留期限", expect: "逐台選擇重要設備，提供清除入口。") {
                historyDemo()
                quality.settings = true
            },
            Scenario(id: "32a-report", title: "工程驗收", expect: "即時 PDF 預覽顯示缺資料與未通過。") { await reportDemo() },
            Scenario(id: "32b-report-narrow", title: "窄視窗驗收", expect: "窄視窗可捲動與預覽。") {
                mainWindow()?.setContentSize(NSSize(width: 1000, height: 600))
            },
            Scenario(id: "32c-redaction", title: "遮蔽核對", expect: "比對原始欄位與客戶版。") {
                mainWindow()?.setContentSize(NSSize(width: 1340, height: 860))
                NotificationCenter.default.post(name: reviewReport, object: nil)
            },
            Scenario(id: "34a-window", title: "驗收時段", expect: "各設備分開判定，逾時與休眠分色。") {
                deviceDemo(model, selection: selection, size: NSSize(width: 1300, height: 820), editing: false)
                let start = Calendar.current.startOfDay(for: Date()).addingTimeInterval(14*3600)
                var history = QualityHistory()
                let devices = [1,2,21,41].map { IPv4.parse("192.168.1.\($0)")! }
                for (i, ip) in devices.enumerated() {
                    for t in stride(from: 0, to: 3600, by: 5) {
                        let time = start.addingTimeInterval(Double(t))
                        if i == 1 && (1200..<1680).contains(t) {
                            if t == 1200 { history.interrupt("QA", at: time, ip: ip, gap: .sleep) }
                            continue
                        }
                        let loss = i == 2 && t % 100 == 50
                        history.record(ip, sample: PingSample(t: time, rtt: loss ? nil : Double(2+i*5)),
                                       state: loss ? .warn : .ok, interval: 5)
                    }
                }
                quality.loadDemo([:], now: start.addingTimeInterval(3600))
                quality.history = history
                let input = ReportInput(site: model.site, snapshots: [], evidence: [], history: history)
                var draft = input.initial()
                draft.sections = [.quality]
                draft.qualityIPs.remove(devices[3])
                model.reportDraft = draft
                let report = AcceptanceReport(input, draft)
                precondition(report.count(.fail) == 1 && report.count(.missing) == 1 && report.count(.pass) == 1)
                let env = ProcessInfo.processInfo.environment
                if let folder = env["NETSCAN_QA_DIR"] {
                    let data = try! ReportPDF.render(report, logo: nil)
                    let file = (env["NETSCAN_QA_PREFIX"] ?? "") + "window.pdf"
                    try! data.write(to: URL(fileURLWithPath: folder).appendingPathComponent(file))
                }
                selection.wrappedValue = .report
                try? await Task.sleep(for: .milliseconds(400))
                NotificationCenter.default.post(name: showWindow, object: nil)
            },
            Scenario(id: "34b-window-narrow", title: "窄視窗驗收時段", expect: "門檻、時區及時間軸可見。") {
                mainWindow()?.setContentSize(NSSize(width: 1000, height: 600))
            },
            Scenario(id: "33a-readonly", title: "工控唯讀", expect: "可讀取、寫入按鈕停用。") {
                deviceDemo(model, selection: selection, size: NSSize(width: 1280, height: 810), editing: false, hostPage: true)
                showInspector.wrappedValue = true
                let h = model.hosts[IPv4.parse("192.168.1.21")!]!
                let current = model.session(for: h.favoriteKey)
                current.step = .modbus
                current.modbus.previewDemo(address: 101, wide: false)
                current.modbus.preview = nil
                model.policy.set(.readOnly)
                current.modbus.writeText = "1,2"
                current.modbus.writeArmed = true
                current.modbus.prepareWrite()
                precondition(current.modbus.pendingWrite == nil)
                current.modbus.writeArmed = false
            },
            Scenario(id: "33b-temporary", title: "臨時授權", expect: "倒數與立即恢復唯讀。") {
                model.policy.grant()
                precondition(model.policy.canWrite && model.policy.temporary)
            },
            Scenario(id: "33c-offline", title: "離線檢視", expect: "窄視窗可檢視結果，讀取和寫入均停用。") {
                model.policy.set(.offline)
                let key = model.hosts[IPv4.parse("192.168.1.21")!]!.favoriteKey
                let current = model.session(for: key)
                precondition(!model.policy.canWrite && !model.policy.temporary)
                precondition(!current.perform { preconditionFailure("offline operation") })
                precondition(!quality.online)
                mainWindow()?.setContentSize(NSSize(width: 1000, height: 600))
            },
            Scenario(id: "35a-trends", title: "同步趨勢", expect: "三個點位對齊，三次逾時與一次恢復。") {
                pollDemo(stale: false)
            },
            Scenario(id: "35b-stale", title: "過期讀值", expect: "最新值留空，前值標示時間與過期。") {
                pollDemo(stale: true)
            },
            Scenario(id: "35c-review", title: "窄視窗事件回看", expect: "歷史缺口與最後有效值。") {
                pollDemo(stale: false, narrow: true)
                let host = model.hosts[IPv4.parse("192.168.1.21")!]!
                let mb = model.session(for: host.favoriteKey).modbus
                mb.cursor = mb.trend?.events.first?.start
            },
            Scenario(id: "36a-project", title: "巡檢專案", expect: "28 項，21 通過、2 未通過、3 缺資料及 2 未執行。") {
                mainWindow()?.setContentSize(NSSize(width: 1320, height: 820))
                let project = inspectionDemo(model.site)
                model.inspections.add(project)
                let input = ReportInput(site: model.site, snapshots: [], evidence: [], history: .init(), inspection: project)
                let report = AcceptanceReport(input, project.draft)
                precondition(report.checks.count == 28 && report.count(.pass) == 21 && report.count(.missing) == 5)
                saveDemoReport(report, name: "inspection")
                selection.wrappedValue = .inspections
            },
            Scenario(id: "36b-missing", title: "漏測", expect: "待辦篩選保留 7 項。") {
                NotificationCenter.default.post(name: inspectionMissing, object: nil)
            },
            Scenario(id: "36c-project-narrow", title: "巡檢窄視窗", expect: "可捲動檢視檢測項目。") {
                mainWindow()?.setContentSize(NSSize(width: 1000, height: 600))
            },
            Scenario(id: "37a-revisions", title: "驗收版本", expect: "3 → 1 → 0") {
                mainWindow()?.setContentSize(NSSize(width: 1300, height: 800))
                let p = revisionDemo(model.site)
                model.inspections.add(p)
                let input = ReportInput(site: model.site, snapshots: [], evidence: [], history: .init(), inspection: p)
                let report = AcceptanceReport(input, p.draft)
                precondition(report.attachments.count == 1 && report.overall == .pass)
                saveDemoReport(report, name: "revision")
                selection.wrappedValue = .inspections
                try? await Task.sleep(for: .milliseconds(320))
                NotificationCenter.default.post(name: reviewVersions, object: nil)
            },
            Scenario(id: "37b-photos", title: "現場照片", expect: "附件選擇") {
                NotificationCenter.default.post(name: reviewPhotos, object: nil)
            },
            Scenario(id: "37c-revision-narrow", title: "驗收版本", expect: "R3") {
                NotificationCenter.default.post(name: reviewPhotos, object: nil)
                mainWindow()?.setContentSize(NSSize(width: 1000, height: 600))
            },
            Scenario(id: "38a-replay", title: "離線重播", expect: "來源、取樣間隔與缺口。") {
                mainWindow()?.setContentSize(NSSize(width: 1260, height: 780))
                let t = Date().addingTimeInterval(-3600)
                let ip = IPv4.parse("192.0.2.21")!
                var history = QualityHistory()
                var trend = ModbusTrend(addresses: [100,101], source: .init(siteID: model.site.id, hostKey: "M", ip: IPv4.string(ip),
                                      port: 502, unit: 1, table: .holdingRegisters, interval: 5))
                for i in 0..<720 {
                    let date = t.addingTimeInterval(Double(i)*5)
                    if i == 110 || i == 432 { history.route(i == 110 ? "en0" : "en5", at: date) }
                    if i == 400 { history.interrupt("QA", at: date, gap: .sleep) }
                    if (400..<490).contains(i) { continue }
                    history.record(ip, sample: .init(t: date, rtt: 4), state: .ok, interval: 5)
                    if (180..<226).contains(i) {
                        trend.record(date, regs: nil, rows: nil, error: .timeout)
                    } else {
                        trend.record(date, regs: [225,312], rows: ModbusFormat.uint16.rows([225,312], start: 100, wordSwap: false))
                    }
                }
                let labels = [100: ModbusLabel(name: "Temperature", scale: 0.1, unit: "°C"), 101: ModbusLabel(name: "Pressure", unit: "kPa")]
                let sample = ReportEvidence(siteID: model.site.id, kind: .traffic, source: "192.0.2.21 · IF-MIB · 5 min",
                                            time: t.addingTimeInterval(1800), readings: [.init("ifIndex 2", value: 0, time: t.addingTimeInterval(1800))])
                replayFixture = ReplayInput(site: model.site, devices: [SnapshotHost(ScanHost(ipValue: ip))], snapshots: [],
                                            history: history, evidence: [sample], project: nil, trends: [(trend,labels)])
                selection.wrappedValue = .replay
                try? await Task.sleep(for: .milliseconds(300))
                NotificationCenter.default.post(name: previewReplay, object: nil)
            },
            Scenario(id: "38b-manifest", title: "封存清單", expect: "預設客戶遮蔽。") {
                NotificationCenter.default.post(name: previewManifest, object: nil)
            },
            Scenario(id: "38c-replay-narrow", title: "唯讀重播", expect: "窄視窗") {
                NotificationCenter.default.post(name: previewManifest, object: nil)
                try? await Task.sleep(for: .milliseconds(300))
                mainWindow()?.setContentSize(NSSize(width: 1000, height: 600))
            },
            Scenario(id: "39a-groups", title: "智慧群組", expect: "維護靜音／暫停監測") {
                deviceDemo(model, selection: selection, size: NSSize(width: 1260, height: 800), editing: false)
                let now = Date()
                quality.loadDemo(demoSamples(), now: now)
                let a = IPv4.parse("192.168.1.21")!, b = IPv4.parse("192.168.1.22")!, c = IPv4.parse("192.168.1.23")!
                quality.configure { schedule in
                    var one = SmartGroup()
                    one.name = "Line 1"
                    one.location = "2F"
                    var two = SmartGroup()
                    two.name = "Room A"
                    two.location = "機房 A"
                    schedule.groups = [one,two]
                    try schedule.add(.init(targets: [a,b,c], start: now.addingTimeInterval(-300), end: now.addingTimeInterval(900), mode: .mute, reason: "Line 1 · A"))
                    try schedule.add(.init(targets: [b], start: now.addingTimeInterval(-120), end: now.addingTimeInterval(300), mode: .pause, reason: "Panel B"))
                }
                precondition(quality.schedule.active[b] == .pause && quality.status(b) == nil)
                selection.wrappedValue = .groups
            },
            Scenario(id: "39b-windows", title: "維護時段", expect: "確認設備範圍") {
                NotificationCenter.default.post(name: maintenancePreview, object: nil)
            },
            Scenario(id: "39c-groups-narrow", title: "智慧群組", expect: "窄視窗") {
                NotificationCenter.default.post(name: maintenancePreview, object: nil)
                try? await Task.sleep(for: .milliseconds(280))
                mainWindow()?.setContentSize(NSSize(width: 1000, height: 600))
            },
            Scenario(id: "39d-menu", title: "維護時段", expect: "選單列") {
                selection.wrappedValue = .quality
                try? await Task.sleep(for: .milliseconds(280))
                quality.previewMenu = true
            },
            Scenario(id: "40a-assets", title: "資產身分", expect: "保留兩次觀測") {
                mainWindow()?.setContentSize(NSSize(width: 1220, height: 750))
                await assetDemo(model)
                selection.wrappedValue = .assets
            },
            Scenario(id: "40b-design", title: "配置差異", expect: "五種狀態") {
                NotificationCenter.default.post(name: assetCompare, object: nil)
            },
            Scenario(id: "40c-identity-narrow", title: "位址紀錄", expect: "窄視窗") {
                NotificationCenter.default.post(name: assetCompare, object: nil)
                mainWindow()?.setContentSize(NSSize(width: 1000, height: 600))
            },
            Scenario(id: "41a-ipam", title: "位址規劃", expect: "256 / 254") {
                mainWindow()?.setContentSize(NSSize(width: 1310, height: 880))
                var plan = AddressPlan()
                plan.ranges = [AddressReservation(first: "192.0.2.100", last: "192.0.2.179", dhcp: true, purpose: "Office")!]
                let file = SiteFile<[String:AddressPlan]>(base: model.storageBase, siteID: model.site.id, name: "addressPlans")
                try! file.save(["192.0.2.0/24": plan])
                let targets = (1...254).map { IPv4.parse("192.0.2.\($0)")! }
                for round in 0...1 {
                    var hosts = [SnapshotHost]()
                    for n in (round == 0 ? Array(1...38) : Array(1...18) + [21,21]) {
                        var h = ScanHost(ipValue: targets[n-1])
                        h.mac = String(format: "00:11:22:33:44:%02X", hosts.count+1)
                        h.name = "QA-\(n)"
                        hosts.append(SnapshotHost(h))
                    }
                    let snapshot = ScanSnapshot(siteID: model.site.id, name: "Rack A · S\(round+1)", time: Date().addingTimeInterval(Double(round-1)*3600),
                                                targets: targets, ports: [], observed: hosts)
                    try! await model.archive.save(snapshot)
                }
                selection.wrappedValue = .ipam
                try? await Task.sleep(for: .milliseconds(450))
                NotificationCenter.default.post(name: ipamFocus, object: nil)
            },
            Scenario(id: "41b-addresses", title: "位址規劃", expect: "表格") {
                NotificationCenter.default.post(name: ipamTable, object: nil)
            },
            Scenario(id: "41c-ipam-narrow", title: "位址規劃", expect: "窄視窗") {
                NotificationCenter.default.post(name: ipamTable, object: nil)
                mainWindow()?.setContentSize(NSSize(width: 1000, height: 600))
            },
            Scenario(id: "42a-metrics", title: "自訂監測", expect: "數值、門檻、趨勢") {
                deviceDemo(model, selection: selection, size: NSSize(width: 1270,height: 810), editing: false)
                showInspector.wrappedValue = false
                let host = model.hosts[IPv4.parse("192.168.1.2")!]!
                let s = model.session(for: host.favoriteKey)
                s.step = .snmp
                let metric = s.snmp.metrics
                let base = OID("1.3.6.1.4.1.32473.1")!
                var rows = (1...4).map { i in
                    WalkRow(id: i, oid: base.appending(UInt32(i),0), value: .gauge32(i == 4 ? 110 : 20))
                }
                let main = OID("1.3.6.1.2.1.105.1.3.1.1")!
                rows.append(.init(id: 5,oid: main.appending(2,1),value: .gauge32(125)))
                rows.append(.init(id: 6,oid: main.appending(4,1),value: .gauge32(67)))
                let port = OID("1.3.6.1.2.1.105.1.1.1.6")!
                for i in 1...8 { rows.append(.init(id: i+6,oid: port.appending(1,UInt32(i)),value: .integer(i == 3 ? 4 : 3))) }
                metric.capture(rows,key: model.site.key(host.favoriteKey) + "|" + host.ip,time: Date())
                let names = [String(localized: "溫度"),"CPU","Uptime",String(localized: "供電預算")]
                let units = ["°C","%","h","W"]
                var definitions: [DeviceMetric] = []
                for i in 0..<4 {
                    var d = metric.catalog.definition(rows[i].oid, name: names[i])!
                    d.unit = units[i]
                    if i == 0 { d.scale = 0.1; d.limit = 45 }
                    if i == 1 { d.limit = 80 }
                    if i == 3 { d.power = .budget }
                    definitions.append(d)
                }
                model.metrics.change { $0.devices[host.favoriteKey] = definitions }
                for i in 0..<56 {
                    let samples = [365 + 18*sin(Double(i)*0.37), 42 + 27*sin(Double(i)*0.7), 156, 110]
                    var values: [OID:SNMPValue] = [:]
                    for j in 0..<4 where j != 1 || i != 27 { values[rows[j].oid] = .gauge32(UInt32(samples[j])) }
                    _ = metric.record(definitions,values:values,at:Date().addingTimeInterval(Double(i-55)*5),muted:false)
                }
                metric.visible = true
                selection.wrappedValue = .host(host.favoriteKey)
            },
            Scenario(id: "42b-poe", title: "PoE", expect: "額定、預算與實測分欄。") {
                let h = model.hosts[IPv4.parse("192.168.1.2")!]!
                model.session(for: h.favoriteKey).snmp.metrics.power = true
            },
            Scenario(id: "42c-metrics-narrow", title: "自訂監測", expect: "窄視窗") {
                let h = model.hosts[IPv4.parse("192.168.1.2")!]!
                model.session(for: h.favoriteKey).snmp.metrics.power = false
                showInspector.wrappedValue = true
                mainWindow()?.setContentSize(NSSize(width:1000,height:600))
            },
            Scenario(id: "43a-map", title: "網路拓樸", expect: "共用、間接及過期") {
                mainWindow()?.setContentSize(NSSize(width: 1350, height: 800))
                await topologyDemo(model)
                selection.wrappedValue = .topology
            },
            Scenario(id: "43b-changes", title: "施工前後", expect: "Backup") {
                NotificationCenter.default.post(name: showTopologyChanges, object: nil)
            },
            Scenario(id: "43c-map-narrow", title: "網路拓樸", expect: "窄視窗") {
                NotificationCenter.default.post(name: showTopologyChanges, object: nil)
                mainWindow()?.setContentSize(NSSize(width: 1000, height: 600))
            },
            Scenario(id: "43d-large", title: "網路拓樸", expect: "127") {
                mainWindow()?.setContentSize(NSSize(width: 1310, height: 810))
                await topologyDemo(model,extra:120)
            },
            Scenario(id: "44a-dual", title: "雙協定設備", expect: "IPv6") {
                mainWindow()?.setContentSize(NSSize(width:1250,height:800))
                await dualDemo(model)
                selection.wrappedValue = .dual
            },
            Scenario(id: "44b-history", title: "位址紀錄", expect: "同一設備換址") {
                NotificationCenter.default.post(name: dualHistory, object: nil)
            },
            Scenario(id: "44c-narrow", title: "雙協定設備", expect: "窄視窗") {
                NotificationCenter.default.post(name: dualHistory, object: nil)
                mainWindow()?.setContentSize(NSSize(width:1000,height:600))
            },
            Scenario(id: "44d-redacted", title: "遮蔽核對", expect: "IP") {
                mainWindow()?.setContentSize(NSSize(width:1250,height:800))
                NotificationCenter.default.post(name: dualPDF, object: nil)
            },
            Scenario(id: "45a-overview", title: "設備總覽", expect: "觀測與上游") {
                mainWindow()?.setContentSize(NSSize(width: 1260,height: 820))
                UserDefaults.standard.set("", forKey: "workspace.pinned")
                await topologyDemo(model)
                _ = try! await model.refreshAssets()
                let asset = model.assets.ledger.assets.first { $0.number == "QA-3" }!
                let host = model.hosts[IPv4.parse("192.0.2.4")!]!
                model.overviewID = asset.id
                var details = DeviceDetails()
                details.location = "Line A · R03"
                details.assetID = "QA-3"
                try! model.devices.save(details,for: host)
                let t = Date()
                let session = model.session(for: host.favoriteKey)
                let metric = session.snmp.metrics
                let oid = OID("1.3.6.1.4.1.32473.1.1.0")!
                let key = model.site.key(host.favoriteKey)
                metric.capture([WalkRow(id:1,oid:oid,value:.gauge32(35))],key:key+"|"+host.ip,time:t)
                var temp = metric.catalog.definition(oid,name:String(localized:"溫度"))!
                temp.unit = "°C"
                model.metrics.change { $0.devices[host.favoriteKey] = [temp] }
                var trend = ModbusTrend(addresses:[100],source:.init(siteID:model.site.id,hostKey:key,ip:host.ip,
                                         port:502,unit:1,table:.holdingRegisters,interval:5))
                for j in 0..<6 {
                    let time = t.addingTimeInterval(Double(j-5)*5)
                    quality.samples[host.ipValue,default:[]].append(PingSample(t:time,rtt:j == 2 ? nil : 1.2 + Double(j)/10,interval:5))
                    _ = metric.record([temp],values:[oid:.gauge32(UInt32(35+j))],at:time,muted:true)
                    let regs = [UInt16(41+j)]
                    trend.record(time.addingTimeInterval(-40),regs:regs,rows: ModbusFormat.uint16.pointRows(regs,start:100,wordSwap:false,labels:[:]))
                }
                session.modbus.trend = trend
                selection.wrappedValue = .overview
            },
            Scenario(id: "45b-empty", title: "未監測", expect: "未監測不判定失聯") {
                model.overviewID = model.assets.ledger.assets.first { $0.number == "QA-2" }?.id
            },
            Scenario(id: "45c-narrow", title: "設備總覽", expect: "窄視窗") {
                model.overviewID = model.assets.ledger.assets.first { $0.number == "QA-3" }?.id
                mainWindow()?.setContentSize(NSSize(width:1000,height:600))
            },
            Scenario(id: "45d-pinned", title: "已釘選", expect: "釘選及收合") {
                UserDefaults.standard.set("overview,inspections",forKey:"workspace.pinned")
                UserDefaults.standard.set("local,projects",forKey:"workspace.collapsed")
                mainWindow()?.setContentSize(NSSize(width:1220,height:760))
            },
            Scenario(id: "46a-labels", title: "資產標籤", expect: "預覽 QR 與批次列印") {
                mainWindow()?.setContentSize(NSSize(width:1240,height:820))
                if !model.assets.ledger.links.contains(where: { $0.evidence.sourceID == "fixture-0" }) { await topologyDemo(model) }
                let devices = model.assets.ledger.assets.filter { !$0.candidate }.prefix(6).map(\.id)
                let book = model.labels
                precondition(book.change { try $0.record(.issue,devices:devices) })
                let token = book.value.code(for:devices[0])!
                let entry = LabelPDF.Entry(id:devices[0],title:"QA-01",subtitle:"Demo",payload:token)
                let data = try! LabelPDF.render([entry],sheet:LabelSheet(widthMM:62,heightMM:30,single:true)!,logo:nil)
                let png = try! LabelPDF.png(data,page:0)
                let result = try! AssetQR.read(png)
                precondition(result == token && book.value.resolve(result,in:model.assets.ledger.assets) == devices[0])
                let double = try! LabelPDF.render([entry,entry],sheet:LabelSheet(widthMM:62,heightMM:30,single:false)!,logo:nil)
                let two = try! LabelPDF.png(double,page:0)
                precondition((try? AssetQR.read(two)) == nil)
                selection.wrappedValue = .labels
                try? await Task.sleep(for:.milliseconds(350))
                NotificationCenter.default.post(name:showLabels,object:nil)
            },
            Scenario(id:"46b-lookup",title:"回查",expect:"開啟總覽") {
                let id = model.labels.value.events[0].devices[0]
                NotificationCenter.default.post(name:showLabels,object:model.labels.value.code(for:id))
                precondition(selection.wrappedValue == .overview && model.overviewID == id)
            },
            Scenario(id:"46c-narrow",title:"資產標籤",expect:"窄視窗與無效標籤") {
                selection.wrappedValue = .labels
                mainWindow()?.setContentSize(NSSize(width:1000,height:600))
                try? await Task.sleep(for:.milliseconds(350))
                NotificationCenter.default.post(name:showLabels,object:nil)
                NotificationCenter.default.post(name:showLabels,object:"invalid")
                precondition(selection.wrappedValue == .labels)
            },
            Scenario(id:"47a-simulation",title:"解碼模擬器",expect:"中斷獨立顯示") {
                mainWindow()?.setContentSize(NSSize(width:1280,height:800))
                model.policy.set(.offline)
                selection.wrappedValue = .simulator
            },
            Scenario(id:"47b-gap",title:"通訊中斷",expect:"合成資料") {
                NotificationCenter.default.post(name:changeSimulation,object:true)
            },
            Scenario(id:"47c-narrow",title:"解碼模擬器",expect:"窄視窗") {
                mainWindow()?.setContentSize(NSSize(width:1000,height:600))
                NotificationCenter.default.post(name:changeSimulation,object:true)
            },
            Scenario(id:"48a-time",title:"時間偏差",expect:"來源、門檻和歷史") {
                mainWindow()?.setContentSize(NSSize(width:1240,height:810))
                model.policy.set(.readOnly)
                model.clockHealth.log.change { $0 = (0...8).map(ClockReading.fixture) }
                selection.wrappedValue = .clockHealth
            },
            Scenario(id:"48b-unsynced",title:"來源未同步",expect:"無法判定") {
                NotificationCenter.default.post(name:clockSelection,object:model.clockHealth.log.value[5].id)
            },
            Scenario(id:"48c-narrow",title:"時間偏差",expect:"誤差跨越門檻") {
                mainWindow()?.setContentSize(NSSize(width:1000,height:600))
                NotificationCenter.default.post(name:clockSelection,object:model.clockHealth.log.value[3].id)
            },
            Scenario(id:"49a-tls",title:"TLS 憑證",expect:"名稱、信任及效期") {
                mainWindow()?.setContentSize(NSSize(width:1220,height:800))
                let items = (0...2).map(CertificateObservation.fixture)
                model.certificates.catalog.change { entries in
                    entries = items.map { item in
                        var entry = CertificateEntry(service:item.service)
                        entry.record(item)
                        _ = entry.update(at:Date())
                        return entry
                    }
                }
                selection.wrappedValue = .certificates
            },
            Scenario(id:"49b-mismatch",title:"TLS 憑證",expect:"名稱不符，信任獨立") {
                NotificationCenter.default.post(name:certificateSelection,object:model.certificates.catalog.value[1].id)
            },
            Scenario(id:"49c-narrow",title:"TLS 憑證",expect:"窄視窗與過期") {
                mainWindow()?.setContentSize(NSSize(width:1000,height:600))
                NotificationCenter.default.post(name:certificateSelection,object:model.certificates.catalog.value[2].id)
            },
            Scenario(id:"50a-http",title:"服務健康",expect:"503 應判定失敗") {
                mainWindow()?.setContentSize(NSSize(width:1240,height:820))
                model.services.log.change { samples in samples = (0...5).map { ServiceSample.fixture($0,dns:false) } }
                selection.wrappedValue = .services
            },
            Scenario(id:"50b-dns",title:"解析器",expect:"A 與 TTL") {
                model.services.log.change { samples in samples += (0...5).map { ServiceSample.fixture($0,dns:true) } }
                try? await Task.sleep(for:.milliseconds(200))
                NotificationCenter.default.post(name:showDNS,object:nil)
            },
            Scenario(id:"50c-narrow",title:"服務健康",expect:"VPN 前後對照") {
                mainWindow()?.setContentSize(NSSize(width:1000,height:600))
            },
            Scenario(id:"51a-alerts",title:"告警中心",expect:"多來源、確認與恢復") {
                mainWindow()?.setContentSize(NSSize(width:1240,height:800))
                var journal = AlertJournal()
                let t = Date().addingTimeInterval(-240)
                let names = ["Core SW","PLC-02","time.example.test","app.example.test","NAS-03","Edge SW"]
                let sources: [AlertSource] = [.ping,.modbus,.ntp,.http,.tls,.snmp]
                for i in 0..<6 {
                    var rule = AlertRule()
                    if i == 0 { rule.severity = .critical }
                    try! journal.set(rule,for:sources[i])
                    let detail = ["192.0.2.1","U1 · TCP 502","124 ms","HTTP 503","≤ 14 d","66 °C"]
                    journal.observe(AlertSignal(sources[i],key:names[i],target:names[i],at:t.addingTimeInterval(Double(10*i)),
                                                unhealthy:true,detail:detail[i],interval:1),maintenance:i==1,upstreamDown:i==5)
                }
                journal.acknowledge(journal.events[2].id,note:"OPS-42",at:t.addingTimeInterval(90))
                journal.snooze(journal.events[1].id,until:Date().addingTimeInterval(900),at:t.addingTimeInterval(100))
                precondition(journal.outstanding == 5)
                quality.alertCenter.book.change { $0 = journal }
                selection.wrappedValue = .alertCenter
            },
            Scenario(id:"51b-snooze",title:"暫緩通知",expect:"註記保留") {
                NotificationCenter.default.post(name:alertCommand,object:quality.alertCenter.book.value.events[1].id)
            },
            Scenario(id:"51c-narrow",title:"告警中心",expect:"窄視窗") {
                mainWindow()?.setContentSize(NSSize(width:1000,height:600))
                NotificationCenter.default.post(name:alertCommand,object:quality.alertCenter.book.value.events[5].id)
            },
            Scenario(id:"51d-rules",title:"告警規則",expect:"遲滯與分級") {
                NotificationCenter.default.post(name:alertCommand,object:"open")
            },
            Scenario(id:"52a-wifi",title:"Wi-Fi 品質",expect:"同網路切換與斷線") {
                mainWindow()?.setContentSize(NSSize(width:1290,height:815))
                model.wifi.demo(0)
                selection.wrappedValue = .wifi
            },
            Scenario(id:"52b-unavailable",title:"Wi-Fi 品質",expect:"定位權限不足") {
                NotificationCenter.default.post(name:wifiMode,object:1)
            },
            Scenario(id:"52c-narrow",title:"Wi-Fi 品質",expect:"窄視窗") {
                mainWindow()?.setContentSize(NSSize(width:1000,height:600))
                NotificationCenter.default.post(name:wifiMode,object:0)
            },
            Scenario(id:"52d-no-adapter",title:"Wi-Fi 品質",expect:"無網卡") {
                NotificationCenter.default.post(name:wifiMode,object:2)
            },
            Scenario(id:"53a-review",title:"故障回溯",expect:"時間對齊與缺口") {
                mainWindow()?.setContentSize(NSSize(width:1300,height:850))
                selection.wrappedValue = .incidents
                try? await Task.sleep(for:.milliseconds(350))
                let t = Date().addingTimeInterval(-360)
                let rows = [
                    IncidentPoint(.ntp,.observed,"clock.example.test",at:t.addingTimeInterval(-50),value:-3.2,unit:"ms",errorMS:1.1),
                    IncidentPoint(.snmp,.fault,"Core SW",at:t.addingTimeInterval(-3)),
                    IncidentPoint(.wifi,.gap,"en0",at:t.addingTimeInterval(-2)),
                    IncidentPoint(.modbus,.fault,"PLC-01",at:t),
                    IncidentPoint(.ping,.fault,"PLC-01",at:t,end:t.addingTimeInterval(70)),
                    IncidentPoint(.topology,.upstream,"PLC-01",at:t,parent:"Core SW"),
                    IncidentPoint(.http,.fault,"Panel",at:t.addingTimeInterval(24)),
                    IncidentPoint(.routes,.change,"en1",at:t.addingTimeInterval(26)),
                    IncidentPoint(.ping,.cleared,"PLC-01",at:t.addingTimeInterval(70))
                ]
                var file = IncidentCase(anchor:t,minutes:5,points:rows)
                file.title = "QA-042"
                file.note = "QA-PRIVATE"
                file.finding = .suspected
                precondition(file.canSave)
                model.cases.change { $0 = [file] }
                let bytes = try! ReplayArchive(incident:file).encoded()
                let reopened = try! ReplayArchive.decode(bytes).incident!
                precondition(reopened.points.count == rows.count && reopened.finding == .suspected && reopened.cursor == t)
                let document = PDFDocument(data:try! ReportPDF.incident(file))!
                let text = document.string!
                precondition(text.count > 80 && !text.contains("PRIVATE") && !text.contains("Core SW") && !text.contains("example.test"))
                NotificationCenter.default.post(name:caseDemo,object:file)
            },
            Scenario(id:"53b-case",title:"工程師判讀",expect:"人工確認需佐證") {
                var file = model.cases.value[0]
                file.finding = .confirmed
                file.note = "R1 / QA-042"
                file.cursor = file.anchor.addingTimeInterval(26)
                NotificationCenter.default.post(name:caseDemo,object:file)
            },
            Scenario(id:"53c-narrow",title:"故障回溯",expect:"窄視窗") {
                mainWindow()?.setContentSize(NSSize(width:1000,height:600))
            },
            Scenario(id:"53d-pdf",title:"故障回溯",expect:"輸出排除設備名稱與自由註記") {
                mainWindow()?.setContentSize(NSSize(width:1220,height:840))
                NotificationCenter.default.post(name:caseDemo,object:nil)
            },
            Scenario(id:"54a-routines",title:"定期巡檢",expect:"每週待辦與逾期") {
                mainWindow()?.setContentSize(NSSize(width:1280,height:810))
                let current = inspectionDemo(model.site)
                model.inspections.add(current)
                precondition(model.inspections.plan { planner in
                    var draft = planner.templates[0]
                    draft.rule.limit = 25
                    try planner.save(draft)
                    let plan = try RoutineSchedule(name:"PLC · A",template:planner.templates.last!,from:current,
                        start:Date().addingTimeInterval(-22*86400),interval:.weekly)
                    try planner.schedule(plan,siteID:model.site.id)
                    planner.catchUp(at:Date())
                })
                precondition(model.inspections.routines.tickets.count == 4)
                selection.wrappedValue = .routines
            },
            Scenario(id:"54b-template",title:"範本與排程",expect:"版本化範本") {
                NotificationCenter.default.post(name:routineMode,object:"editor")
            },
            Scenario(id:"54c-narrow",title:"定期巡檢",expect:"窄視窗") {
                mainWindow()?.setContentSize(NSSize(width:1000,height:600))
            },
            Scenario(id:"54d-compare",title:"前後比對",expect:"不複製通過結果") {
                NotificationCenter.default.post(name:routineMode,object:"compare")
            },
            Scenario(id:"55a-rack",title:"機櫃與配線",expect:"正面、配線架與設備") {
                mainWindow()?.setContentSize(NSSize(width:1260,height:825))
                rackDemo(model)
                selection.wrappedValue = .racks
            },
            Scenario(id:"55b-trace",title:"反向追線",expect:"背面與反向") {
                NotificationCenter.default.post(name:rackMode,object:1)
            },
            Scenario(id:"55c-narrow",title:"機櫃與配線",expect:"窄視窗") {
                mainWindow()?.setContentSize(NSSize(width:1000,height:600))
                NotificationCenter.default.post(name:rackMode,object:0)
            },
            Scenario(id:"55d-changes",title:"異動比對",expect:"線材前後") {
                mainWindow()?.setContentSize(NSSize(width:1250,height:800))
                NotificationCenter.default.post(name:rackMode,object:2)
            },
            Scenario(id:"56a-delivery",title:"工程報告",expect:"目錄與章節") {
                mainWindow()?.setContentSize(NSSize(width:1280,height:850))
                let plan = await deliveryDemo(model)
                selection.wrappedValue = .delivery
                try? await Task.sleep(for:.milliseconds(350))
                NotificationCenter.default.post(name:deliveryMode,object:plan)
            },
            Scenario(id:"56b-masks",title:"影像遮蔽",expect:"原圖與像素比對") {
                NotificationCenter.default.post(name:deliveryMode,object:-1)
            },
            Scenario(id:"56c-narrow",title:"工程報告",expect:"窄視窗") {
                mainWindow()?.setContentSize(NSSize(width:1000,height:600))
                NotificationCenter.default.post(name:deliveryMode,object:4)
            },
            Scenario(id:"56d-rack",title:"機櫃與配線",expect:"機櫃圖") {
                mainWindow()?.setContentSize(NSSize(width:1280,height:850))
                NotificationCenter.default.post(name:deliveryMode,object:6)
            },
            Scenario(id:"56e-photos",title:"現場照片",expect:"成對影像已遮蔽") {
                NotificationCenter.default.post(name:deliveryMode,object:5)
            },
            Scenario(id:"56f-cover",title:"品牌",expect:"封面與頁碼") {
                NotificationCenter.default.post(name:deliveryMode,object:0)
            },
            Scenario(id: "26a-sites", title: "案場工作區：多個符合",
                     expect: "工具列顯示台中一廠，兩組設定檔符合相同網段，未自動切換。") {
                model.policy.set(.normal)
                model.namingSnapshot = false
                model.capture = nil
                deviceDemo(model, selection: selection, size: NSSize(width: 1220, height: 760), editing: false)
                let catalog = SiteCatalog.shared
                var a = catalog.current
                a.name = "台中一廠"
                a.profile = "一廠有線"
                let b = Site(id: "qa-second", name: "台中二廠", profile: "二廠有線")
                try! catalog.save(a)
                try! catalog.save(b)
                let second = AppModel(site: b)
                second.range = model.range
                var meter = ScanHost(ipValue: IPv4.parse("192.168.1.21")!)
                meter.mac = "02:44:6A:7B:02:21"
                meter.name = "meter.test"
                second.favorites = [meter.favoriteKey: meter]
                var details = DeviceDetails()
                details.alias = "包裝線電表"
                try! second.devices.save(details, for: meter)
                routes.table = Routes.parseNetstat("Destination Gateway Flags Netif\ndefault 192.168.1.1 UGSc en7")
                routes.profiles = ["一廠有線", "二廠有線"].map {
                    RouteProfile(name: $0, order: [], configs: [:], routes: [:], trigger: RouteTrigger(subnet: "192.168.1.0/24"))
                }
                precondition(catalog.candidates(network: routes.network, profiles: routes.profiles).count == 2)
                precondition(catalog.current.id == a.id)
                NotificationCenter.default.post(name: openSites, object: nil)
                quality.loadDemo(demoSamples(), now: Date())
            },
            Scenario(id: "26b-sites-switched", title: "案場工作區：切換到二廠",
                     expect: "二廠的 .21 顯示包裝線電表，清空一廠的已掃描清單與監測，沒有路由指令。") {
                let catalog = SiteCatalog.shared
                guard catalog.sites.contains(where: { $0.id == "qa-second" }) else { return }
                let old = model.session(for: "qa-pending")
                old.perform { try? await Task.sleep(for: .seconds(10)) }
                catalog.activate("qa-second")
                try? await Task.sleep(for: .milliseconds(350))
                precondition(model.retired && !old.busy && quality.targets.isEmpty && routes.pending == nil)
                quality.record(IPv4.parse("192.168.1.21")!, PingSample(t: Date(), rtt: 1))
                precondition(quality.samples.isEmpty)
                print("QA sites: old sessions cancelled, stale callback discarded")
            },
            Scenario(id: "26c-sites-restored", title: "案場工作區：回到一廠",
                     expect: "原來的最愛與別名保留，沒有自動啟動掃描。") {
                SiteCatalog.shared.activate(Site.legacyID)
            },
        ]
    }

    // MARK: 截圖（只畫自己的視窗，不需要螢幕錄製權限）

    static func mainWindow() -> NSWindow? {
        NSApp.windows
            .filter { $0.isVisible && $0.sheetParent == nil && !($0 is NSPanel) }
            .max { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }
    }

    private static func render(_ w: NSWindow, hideMaterials: Bool = false) -> NSBitmapImageRep? {
        guard let v = w.contentView?.superview ?? w.contentView,
              let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return nil }
        // 毛玻璃背景畫不出來（會變全黑），截圖時暫時藏起來，背景由 capture 先畫
        let hidden = hideMaterials ? descendants(of: v).compactMap { $0 as? NSVisualEffectView }.filter { !$0.isHidden } : []
        hidden.forEach { $0.isHidden = true }
        v.cacheDisplay(in: v.bounds, to: rep)
        hidden.forEach { $0.isHidden = false }
        return rep
    }

    /// 左側邊欄目前的寬度（NavigationSplitView 底下的 NSSplitView 第一欄）
    static func sidebarWidth() -> CGFloat {
        guard let root = mainWindow()?.contentView?.superview else { return -1 }
        let splits = descendants(of: root).compactMap { $0 as? NSSplitView }.filter { $0.arrangedSubviews.count >= 2 }
        guard let nav = sidebarSplit(splits) else { return -1 }
        return nav.arrangedSubviews[0].isHidden ? 0 : nav.arrangedSubviews[0].frame.width
    }

    /// 在幾種視窗大小與左側邊欄寬度下開關設定欄，逐格量左側邊欄的寬度（開關前／過程中最小值）
    static func measureToggles(_ showInspector: Binding<Bool>) async -> [Int] {
        var mins: [Int] = []
        for (size, sidebar) in [(NSSize(width: 1100, height: 720), 250.0), (NSSize(width: 1000, height: 600), 250.0),
                        (NSSize(width: 1500, height: 900), 250.0), (NSSize(width: 1100, height: 720), 320.0),
                        (NSSize(width: 1300, height: 800), 320.0)] {
            mainWindow()?.setContentSize(size)
            try? await Task.sleep(for: .milliseconds(400))
            setSidebarWidth(sidebar)   // 使用者拉寬過左側邊欄的情況
            try? await Task.sleep(for: .milliseconds(400))
            for value in [false, true] {
                let before = sidebarWidth()
                showInspector.wrappedValue = value
                var low = before
                for _ in 0..<60 {   // 約 0.7 秒，每 12ms 量一次左側邊欄寬度
                    try? await Task.sleep(for: .milliseconds(12))
                    low = min(low, sidebarWidth())
                }
                mins.append(Int(before)); mins.append(Int(low))
            }
        }
        showInspector.wrappedValue = false
        try? await Task.sleep(for: .milliseconds(500))
        return mins
    }

    /// 左側邊欄所在的 NSSplitView：設定欄掛在視窗層時外面還有一層，取「最左邊那一欄最窄」的
    private static func sidebarSplit(_ splits: [NSSplitView]) -> NSSplitView? {
        splits.min { $0.arrangedSubviews[0].frame.width < $1.arrangedSubviews[0].frame.width }
    }

    static func setSidebarWidth(_ w: CGFloat) {
        guard let root = mainWindow()?.contentView?.superview else { return }
        let splits = descendants(of: root).compactMap { $0 as? NSSplitView }.filter { $0.arrangedSubviews.count >= 2 }
        sidebarSplit(splits)?.setPosition(w, ofDividerAt: 0)
    }

    private static func descendants(of v: NSView) -> [NSView] { v.subviews + v.subviews.flatMap(descendants) }

    /// 最上層對話框裡按 Return 會觸發的按鈕
    private static func defaultButtonTitle() -> String? {
        guard var top = mainWindow()?.attachedSheet else { return nil }
        while let next = top.attachedSheet { top = next }
        guard let root = top.contentView?.superview ?? top.contentView else { return nil }
        return descendants(of: root).compactMap { $0 as? NSButton }.first { $0.keyEquivalent == "\r" }?.title
    }

    /// 主視窗加上疊在上面的 sheet／alert（可多層）合成一張圖
    private static func capture(to url: URL) {
        guard let w = mainWindow(), let base = render(w) else { return }
        let size = w.frame.size
        let image = NSImage(size: size)
        image.lockFocus()
        base.draw(in: NSRect(origin: .zero, size: size))
        var parent = w
        while let sheet = parent.attachedSheet, let rep = render(sheet, hideMaterials: true) {
            NSColor.black.withAlphaComponent(0.12).setFill()
            NSRect(origin: .zero, size: size).fill(using: .sourceAtop)
            let f = sheet.frame
            let r = NSRect(x: f.minX - w.frame.minX, y: f.minY - w.frame.minY, width: f.width, height: f.height)
            NSColor.windowBackgroundColor.setFill()
            NSBezierPath(roundedRect: r, xRadius: 12, yRadius: 12).fill()
            rep.draw(in: r, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            parent = sheet
        }
        image.unlockFocus()
        if let tiff = image.tiffRepresentation, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
            try? png.write(to: url)
        }
    }
}
#endif
