import ScannerCore
import SwiftUI

struct AlertCenterView: View {
    let center: AlertCenter
    let search: String
    let investigate: (Date) -> Void
    @State private var filter = 0
    @State private var selected: UUID?
    @State private var note = ""
    @State private var rules = false
    @State private var source = AlertSource.ping
    @State private var rule = AlertRule()
    private var book: SiteRecord<AlertJournal> { center.book }

    private func matches(_ item: AlertEvent) -> Bool {
        let state = filter == 0 ? item.state.unresolved : filter == 1 ? item.needsAttention :
            filter == 2 ? item.state == .recovered : true
        guard state else { return false }
        return search.isEmpty || [item.target,item.source.rawValue,item.state.title,item.rule.severity.title,
                                   item.ip.map(IPv4.string) ?? ""].contains { $0.localizedCaseInsensitiveContains(search) }
            || item.history.contains { $0.detail.localizedCaseInsensitiveContains(search) }
    }

    var body: some View {
        let all = book.value.events
        let visible = all.filter(matches)
        let current = visible.first { $0.id == selected } ?? visible.first
        VStack(alignment:.leading,spacing:12) {
            PageHeading(command:"alerts",title:String(localized:"告警中心")) {
                Button("告警規則…") { source = current?.source ?? .ping; rules = true }
            }
            if !book.error.isEmpty || !center.error.isEmpty {
                Text(book.error.isEmpty ? center.error : book.error).foregroundStyle(Theme.accent)
            }
            HStack(spacing:24) {
                counter(0,String(localized:"未解決"),all.filter(\.state.unresolved).count)
                counter(1,String(localized:"待處理"),book.value.outstanding)
                counter(2,String(localized:"已恢復"),all.filter { $0.state == .recovered }.count)
                counter(3,String(localized:"全部"),all.count)
                Spacer()
            }
            Divider()
            if let current {
                HStack(alignment:.top,spacing:14) {
                    List(visible,selection:Binding(get:{ current.id as UUID? },set:{ selected = $0 })) { item in
                        HStack {
                            VStack(alignment:.leading,spacing:4) {
                                Text(item.target).fontWeight(.semibold).lineLimit(1).truncationMode(.middle)
                                Text(item.source.rawValue + " · " + item.started.formatted(date:.numeric,time:.shortened))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            VStack(alignment:.trailing,spacing:4) {
                                Text(item.state.title).foregroundStyle(item.needsAttention ? Theme.accent : Color.primary)
                                Text(item.silence == .none ? item.rule.severity.title : item.silence.title).font(.caption)
                            }
                        }.padding(.vertical,5).tag(item.id)
                    }.frame(minWidth:285).listStyle(.plain)
                    Divider()
                    ScrollView {
                        detail(current).padding(.trailing,6)
                    }.frame(minWidth:295,idealWidth:375,maxWidth:440)
                }.onChange(of:current.id) { note = "" }
            } else {
                ContentUnavailableView("沒有符合的告警",systemImage:"bell",
                    description:Text("量測出現異常時會在這裡保留歷程。"))
            }
        }
        .padding(18)
        .sheet(isPresented:$rules) { editor }
        .onAppear {
            if let requested = center.requested {
                filter = 3
                selected = requested
                center.requested = nil
            }
        }
        #if QA
        .onReceive(NotificationCenter.default.publisher(for:QARunner.alertCommand)) { msg in
            if let id = msg.object as? UUID { selected = id }
            else { rules.toggle() }
        }
        #endif
    }

    private func counter(_ index: Int,_ label: String,_ count: Int) -> some View {
        Button { filter = index; selected = nil; note = "" } label: {
            VStack(alignment:.leading,spacing:3) {
                Text(verbatim:String(count)).font(Theme.mono(29,.bold))
                Text(label).font(.caption)
            }
        }.buttonStyle(.plain).foregroundStyle(filter == index ? Theme.accent : Color.primary)
    }

    private func detail(_ item: AlertEvent) -> some View {
        VStack(alignment:.leading,spacing:12) {
            Text(item.target).font(Theme.mono(16,.bold)).textSelection(.enabled)
            Text(item.source.rawValue + " · " + item.rule.severity.title + " · " + item.state.title)
            if let ip = item.ip, IPv4.string(ip) != item.target { Text(IPv4.string(ip)).font(Theme.mono(12)) }
            Text(item.history.first?.detail ?? "—").foregroundStyle(.secondary).textSelection(.enabled)
            if item.needsAttention || item.state == .recovered {
                TextField("處理註記",text:$note,axis:.vertical).lineLimit(1...4).textFieldStyle(.roundedBorder)
            }
            HStack {
                if item.needsAttention {
                    Button("確認並處理") {
                        book.change { $0.acknowledge(item.id,note:note,at:Date()) }
                        note = ""
                    }.disabled(note.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty).buttonStyle(AccentButtonStyle())
                }
                if item.state.unresolved {
                    Menu("暫緩通知") {
                        ForEach([15,60,240],id:\.self) { minutes in
                            Button(verbatimMinutes(minutes)) {
                                let now = Date()
                                book.change { $0.snooze(item.id,until:now.addingTimeInterval(Double(minutes*60)),at:now) }
                            }
                        }
                        if item.snoozedUntil != nil {
                            Button("恢復通知") { book.change { $0.snooze(item.id,until:nil,at:Date()) } }
                        }
                    }.fixedSize()
                } else if item.state == .recovered {
                    Button("結案") {
                        book.change { $0.close(item.id,note:note,at:Date()) }
                        note = ""
                    }.buttonStyle(AccentButtonStyle())
                }
            }
            if let end = item.snoozedUntil, item.state.unresolved, end > Date() {
                Label(end.formatted(),systemImage:"bell.slash").foregroundStyle(Theme.accent)
            }
            Divider()
            HStack {
                Text("事件歷程").font(.headline)
                Spacer()
                Button("故障回溯") { investigate(item.started) }
            }
            ForEach(item.history.reversed()) { step in
                VStack(alignment:.leading,spacing:4) {
                    Text(step.date.formatted(date:.numeric,time:.standard)).font(.caption).foregroundStyle(.secondary)
                    Text([step.state.title,step.silence.title].filter { !$0.isEmpty }.joined(separator:" · ")).bold()
                    if !step.detail.isEmpty { Text(step.detail).textSelection(.enabled) }
                }
            }
        }.frame(maxWidth:.infinity,alignment:.leading)
    }

    private func verbatimMinutes(_ minutes: Int) -> String {
        Duration.seconds(minutes*60).formatted(.units(allowed:[.minutes],width:.abbreviated))
    }

    private var editor: some View {
        VStack(alignment:.leading,spacing:14) {
            Text("告警規則").font(.title2.bold())
            Picker("來源",selection:$source) {
                ForEach(AlertSource.allCases,id:\.self) { Text($0.rawValue).tag($0) }
            }
            Picker("嚴重度",selection:$rule.severity) {
                ForEach(AlertSeverity.allCases,id:\.self) { Text($0.title).tag($0) }
            }
            HStack {
                Text("觸發延遲（秒）")
                TextField("0–3600",value:$rule.delay,format:.number.grouping(.never)).frame(width:90)
            }
            Stepper(value:$rule.recovery,in:1...20) {
                HStack { Text("連續正常次數"); Text(verbatim:String(rule.recovery)) }
            }
            Toggle("此來源的系統通知",isOn:$rule.notifications)
            Text("觸發與恢復條件套用於新事件。各設備原有通知設定仍有效。")
                .font(.caption).foregroundStyle(.secondary)
            Text("重大告警不因上游異常而靜音。維護時段與手動暫緩仍有效。")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Button("取消") { rules = false }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("套用") { center.apply(rule,to:source); rules = false }
                    .buttonStyle(AccentButtonStyle()).disabled(!rule.valid)
            }
        }.padding(24).frame(width:425)
        .onChange(of:source,initial:true) { rule = book.value.rule(for:source) }
    }
}
