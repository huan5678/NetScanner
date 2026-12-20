import ScannerCore
import SwiftUI
import UserNotifications

@MainActor @Observable final class CertificateWatch {
    var onObservation: ((CertificateEntry,Date) -> Void)?
    let catalog: SiteRecord<[CertificateEntry]>
    private(set) var running: String?
    private var worker: Task<Void,Never>?
    private var timer: Task<Void,Never>?
    private var generation = UUID()
    private let siteID: String
    var error = ""

    init(base: URL, site: Site) {
        siteID = site.id
        catalog = SiteRecord(base:base,siteID:site.id,name:"certificates",initial:[])
        timer = Task { [weak self] in
            while !Task.isCancelled, self != nil {
                self?.checkDates()
                do { try await Task.sleep(for:.seconds(3600)) } catch { return }
            }
        }
    }

    func stop() {
        generation = UUID()
        worker?.cancel()
        worker = nil
        running = nil
    }

    func retire() { stop(); timer?.cancel(); timer = nil }

    func measure(_ service: HTTPSService) {
        guard running == nil, !catalog.blocked else { return }
        running = service.id
        error = ""
        let token = generation
        worker = Task { [weak self] in
            let result: Result<CertificateObservation, Error>
            do { result = .success(try await CertificateProbe().inspect(service)) }
            catch { result = .failure(error) }
            guard let self, token == generation, !Task.isCancelled else { return }
            running = nil
            catalog.change { entries in
                if !entries.contains(where:{ $0.id == service.id }) {
                    entries.append(CertificateEntry(service:service))
                }
                guard let i = entries.firstIndex(where:{ $0.id == service.id }) else { return }
                switch result {
                case .success(let item): entries[i].record(item)
                case .failure(let failure): entries[i].fail(failure.localizedDescription,at:Date())
                }
            }
            checkDates()
        }
    }

    func update(_ id: String, _ edit: (inout CertificateEntry) throws -> Void) {
        catalog.change { entries in
            if let index = entries.firstIndex(where: { $0.id == id }) { try edit(&entries[index]) }
        }
        checkDates()
    }

    private func checkDates() {
        let now = Date()
        var changes = catalog.value
        var updates: [(CertificateEntry,CertificateEntry.ExpiryReminder)] = []
        for i in changes.indices {
            onObservation?(changes[i],now)
            if let event = changes[i].update(at:now) { updates.append((changes[i],event)) }
        }
        guard !updates.isEmpty, catalog.change({ $0 = changes }) else { return }
        #if !QA
        for (entry,event) in updates where entry.notices && Monitoring.shared.quality.alertCenter.permitsLegacyTLS(entry.service) {
            let message = UNMutableNotificationContent()
            message.title = String(localized:"TLS 憑證")
            message.body = entry.service.host + " · " + String(localized:"到期提醒") + " ≤ \(event.threshold) d"
            Task {
                guard self.siteID == SiteCatalog.shared.currentID else { return }
                do { try await UNUserNotificationCenter.current().add(.init(identifier:event.id.uuidString,content:message,trigger:nil)) }
                catch { self.error = error.localizedDescription }
            }
        }
        #endif
    }

    func notices(_ id: String, enabled: Bool) {
        if !enabled { update(id) { $0.notices = false }; return }
        #if !QA
        Task {
            guard await (try? UNUserNotificationCenter.current().requestAuthorization(options:[.alert,.sound])) == true else {
                error = String(localized:"請在系統設定允許通知。")
                return
            }
            if siteID == SiteCatalog.shared.currentID { update(id) { $0.notices = true } }
        }
        #endif
    }
}

struct CertificateView: View {
    let model: AppModel
    let search: String
    @State private var endpoint = ""
    @State private var selected: String?
    @State private var thresholds = ""
    @State private var removing = false
    @State private var warning = ""
    private var watch: CertificateWatch { model.certificates }
    private var records: [CertificateEntry] { watch.catalog.value }
    private var service: HTTPSService? { HTTPSService(endpoint) }

    var body: some View {
        let visible = records.filter { search.isEmpty || $0.id.localizedCaseInsensitiveContains(search) }
        let current = visible.first { $0.id == selected } ?? visible.first
        VStack(alignment:.leading,spacing:12) {
            PageHeading(command:"tls",title:String(localized:"TLS 憑證")) {
                if current != nil {
                    Button("移除…") { removing = true }.disabled(watch.running != nil)
                }
            }
            HStack {
                TextField("https://service.example:443",text:$endpoint).textFieldStyle(.roundedBorder)
                    .disabled(watch.running != nil)
                if watch.running != nil {
                    ProgressView().controlSize(.small)
                    Button("停止") { watch.stop() }
                } else {
                    Button("檢查憑證") {
                        guard let service else { return }
                        selected = service.id
                        watch.measure(service)
                    }.disabled(!model.policy.online || service == nil || watch.catalog.blocked).buttonStyle(AccentButtonStyle())
                }
            }
            if let error = [warning,watch.error,watch.catalog.error].first(where:{ !$0.isEmpty }) {
                Text(error).foregroundStyle(Theme.accent)
            }
            if !model.policy.online { Text(SiteMode.offline.detail).foregroundStyle(.secondary) }
            else if !endpoint.isEmpty && service == nil {
                Text("僅輸入 HTTPS 主機與連接埠，請移除路徑和帳密。").foregroundStyle(Theme.accent)
            } else { Text("只讀取伺服器憑證。到期提醒依最後觀測計算。").foregroundStyle(.secondary) }
            if let current {
                HStack(spacing:14) {
                    List(visible,selection:Binding(get:{ current.id as String? },set:{ id in
                        if let id { selected = id; endpoint = id }
                    })) { entry in
                        VStack(alignment:.leading,spacing:3) {
                            Text(entry.service.host).fontWeight(.semibold).lineLimit(1).help(entry.id)
                            HStack {
                                Text(":\(String(entry.service.port))").font(Theme.mono(11))
                                if entry.lastFailure != nil { Text("檢查失敗").foregroundStyle(Theme.accent) }
                                else if let item = entry.latest {
                                    Text(item.end,style:.date).font(.caption)
                                    if !item.nameMatches || !item.trusted || !item.valid(at:Date()) || !entry.reached.isEmpty {
                                        Image(systemName:"exclamationmark.triangle").foregroundStyle(Theme.accent)
                                    }
                                }
                            }
                        }.padding(.vertical,5).tag(entry.id)
                    }.frame(minWidth:174,idealWidth:228,maxWidth:268).listStyle(.plain)
                    Divider()
                    ScrollView {
                        VStack(alignment:.leading,spacing:13) {
                            Text(current.id).font(Theme.mono(16,.bold)).textSelection(.enabled)
                            if let failure = current.lastFailure {
                                Text(String(localized:"檢查失敗") + " · " + failure.formatted() + " · " + current.reason)
                                    .foregroundStyle(Theme.accent)
                            }
                            if let item = current.latest {
                                TimelineView(.periodic(from:.now,by:60)) { tick in facts(item,now:tick.date) }
                            }
                            Divider()
                            reminders(current)
                            Divider()
                            history(current)
                        }.frame(maxWidth:.infinity,alignment:.leading).padding(.trailing,6)
                    }
                }
                .onChange(of:current.id,initial:true) {
                    thresholds = current.thresholds.map(String.init).joined(separator:", ")
                    warning = ""
                    if endpoint.isEmpty { endpoint = current.id }
                }
                .confirmationDialog("移除端點及其本機觀測紀錄？",isPresented:$removing) {
                    Button("移除",role:.destructive) {
                        watch.catalog.change { $0.removeAll { $0.id == current.id } }
                        endpoint = ""
                        selected = nil
                    }
                    Button("取消",role:.cancel) {}
                }
            } else {
                ContentUnavailableView("尚無憑證紀錄",systemImage:"checkmark.seal",
                    description:Text("指定有權管理的 HTTPS 端點。"))
            }
        }.padding(18)
        #if QA
        .onReceive(NotificationCenter.default.publisher(for:QARunner.certificateSelection)) { n in
            if let id = n.object as? String { selected = id; endpoint = id }
        }
        #endif
    }

    private func facts(_ item: CertificateObservation,now: Date) -> some View {
        VStack(alignment:.leading,spacing:10) {
            Text(String(localized:"最後觀測") + " · " + item.time.formatted()).foregroundStyle(.secondary)
            HStack(alignment:.top,spacing:22) {
                indicator(String(localized:"剩餘天數"),String(item.days(at:now)),item.valid(at:now))
                indicator("SAN", item.nameMatches ? String(localized:"名稱相符") : String(localized:"名稱不符"),item.nameMatches)
                indicator("macOS",item.trusted ? String(localized:"受信任") : String(localized:"不受信任"),item.trusted)
            }
            if !item.trustReason.isEmpty { Text(item.trustReason).foregroundStyle(Theme.accent) }
            if !item.valid(at:now) {
                Text(now < item.start ? LocalizedStringKey("尚未生效") : "已到期").foregroundStyle(Theme.accent)
            }
            Text(item.start.formatted() + " – " + item.end.formatted())
            LabeledContent("簽發者",value:item.issuer.isEmpty ? "—" : item.issuer)
            LabeledContent("SAN",value:(item.dns+item.ips).joined(separator:" · "))
            DisclosureGroup("SHA-256") {
                Text(item.fingerprint).font(Theme.mono(11)).textSelection(.enabled)
            }
        }
    }

    private func indicator(_ title: String, _ value: String,_ ok: Bool) -> some View {
        VStack(alignment:.leading,spacing:5) {
            Text(value).font(Theme.mono(20,.bold)).foregroundStyle(ok ? Color.primary : Theme.accent)
                .lineLimit(1).minimumScaleFactor(0.65)
            Text(title).font(.caption).foregroundStyle(.secondary)
        }
    }

    private func reminders(_ item: CertificateEntry) -> some View {
        VStack(alignment:.leading,spacing:8) {
            Text("到期提醒").font(.headline)
            HStack {
                TextField("90, 60, 30, 14, 7",text:$thresholds).textFieldStyle(.roundedBorder)
                Text("天")
                Button("套用") {
                    let parts = thresholds.split(separator:",",omittingEmptySubsequences:false)
                    let list = parts.compactMap { Int($0.trimmingCharacters(in:.whitespaces)) }
                    guard parts.count == list.count, (1...20).contains(list.count),
                          list.allSatisfy({ (1...3650).contains($0) }) else {
                        warning = String(localized:"以逗號分隔 1–3650 天，最多 20 項。")
                        return
                    }
                    warning = ""
                    watch.update(item.id) { try $0.setThresholds(list) }
                }
            }
            Toggle("系統通知",isOn:Binding(get:{ item.notices },set:{ watch.notices(item.id,enabled:$0) }))
            ForEach(item.alerts.suffix(3).reversed()) { event in
                Text(event.date.formatted() + " · ≤ \(event.threshold) d · " + event.fingerprint.prefix(11))
                    .font(.caption).foregroundStyle(Theme.accent)
            }
        }
    }

    private func history(_ item: CertificateEntry) -> some View {
        VStack(alignment:.leading,spacing:7) {
            Text("憑證觀測紀錄").font(.headline)
            ForEach(item.history.reversed()) { record in
                HStack {
                    Text(record.time.formatted())
                    Text(record.fingerprint.prefix(17)).font(Theme.mono(11)).help(record.fingerprint)
                    Spacer()
                    Text(record.end,style:.date)
                }.font(.caption)
            }
        }
    }
}
