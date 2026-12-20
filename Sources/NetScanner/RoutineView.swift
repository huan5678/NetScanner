import ScannerCore
import SwiftUI

struct RoutineView: View {
    let model: AppModel
    @Bindable var book: InspectionBook
    let search: String
    @Binding var selection: SidebarItem?
    @State private var day = Date()
    @State private var selected: String?
    @State private var showAll = true
    @State private var editor = false
    @State private var compare = false
    @State private var carry = true
    @State private var stopping: RoutineSchedule?
    private var board: RoutinePlanner { book.routines }
    private var projects: [InspectionProject] { book.state.projects }
    private var calendar: Calendar {
        var calendar = Calendar(identifier:.gregorian)
        calendar.locale = ReportLanguage.locale
        return calendar
    }

    var body: some View {
        let plans = Dictionary(uniqueKeysWithValues:board.schedules.map { ($0.id,$0) })
        let tasks = board.tickets.filter { ticket in
            guard let plan = plans[ticket.schedule] else { return false }
            return search.isEmpty || plan.name.localizedCaseInsensitiveContains(search) || plan.template.title.localizedCaseInsensitiveContains(search)
        }.sorted { $0.due > $1.due }
        let filtered = tasks.filter { showAll || calendar.isDate($0.due,inSameDayAs:day) }
        let current = filtered.first { $0.id == selected } ?? filtered.first
        VStack(alignment:.leading,spacing:12) {
            PageHeading(command:"plan",title:String(localized:"定期巡檢")) {
                Button("巡檢專案") { selection = .inspections }
                Button("範本與排程…") { editor = true }.buttonStyle(AccentButtonStyle())
            }
            if !book.message.isEmpty { Text(book.message).foregroundStyle(Theme.accent) }
            Text("到期只建立待辦。量測前仍須確認設備與範圍。").foregroundStyle(.secondary)
            HStack(alignment:.top,spacing:16) {
                ScrollView {
                    month(tasks)
                    Divider()
                    HStack {
                        Text("排程").font(.headline)
                        Spacer()
                        Text(verbatim:String(board.schedules.filter(\.active).count))
                    }
                    ForEach(board.schedules.filter(\.active)) { plan in
                        HStack {
                            VStack(alignment:.leading) {
                                Text(plan.name).fontWeight(.semibold)
                                Text(plan.template.title + " · " + plan.interval.title).font(.caption)
                                if let next = plan.due(plan.next) { Text(next.formatted()).font(.caption).foregroundStyle(.secondary) }
                            }
                            Spacer()
                            Button("停止…") { stopping = plan }
                        }.padding(.vertical,4)
                    }
                }.frame(minWidth:310,idealWidth:390,maxWidth:465)
                Divider()
                VStack(alignment:.leading,spacing:8) {
                    HStack {
                        Text(showAll ? String(localized:"全部") : day.formatted(date:.numeric,time:.omitted)).font(.headline)
                        Text(verbatim:String(filtered.count)).font(Theme.mono(16,.bold))
                        Spacer()
                        Button("全部") { showAll = true }
                    }
                    if let current, let plan = plans[current.schedule] {
                        List(filtered,selection:Binding(get:{ current.id as String? },set:{ selected = $0 })) { ticket in
                            if let p = plans[ticket.schedule] {
                                HStack {
                                    VStack(alignment:.leading) {
                                        Text(p.name).lineLimit(1).bold()
                                        Text(ticket.due.formatted()+" · "+p.template.title).font(.caption).foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    if ticket.completed(projects) { Text("完成").foregroundStyle(.green) }
                                    else if ticket.due < Date() { Text("逾期").foregroundStyle(Theme.accent) }
                                    else { Text("待處理") }
                                }.padding(.vertical,5).tag(ticket.id)
                            }
                        }.listStyle(.plain).frame(minHeight:105)
                        Divider()
                        ticketDetail(current,plan:plan)
                            .sheet(isPresented:$compare) { comparison(current) }
                    } else {
                        ContentUnavailableView("沒有待辦",systemImage:"calendar")
                    }
                }.frame(minWidth:305,maxWidth:.infinity)
            }
        }.padding(18)
        .onAppear { book.catchUp() }
        .sheet(isPresented:$editor) { RoutineEditor(book:book) }
        .confirmationDialog("停止後不再新增待辦，保留既有工作包。",isPresented:Binding(get:{ stopping != nil },set:{ if !$0 { stopping = nil } }),presenting:stopping) { plan in
            Button("停止",role:.destructive) { book.plan { $0.stop(plan.id) } }
            Button("取消",role:.cancel) {}
        }
        #if QA
        .onReceive(NotificationCenter.default.publisher(for:QARunner.routineMode)) { action in
            if action.object as? String == "editor" { editor.toggle() }
            else { compare.toggle() }
        }
        #endif
    }

    private func month(_ tickets: [RoutineTicket]) -> some View {
        let cal = calendar
        let start = cal.date(from:cal.dateComponents([.year,.month],from:day)) ?? day
        let pad = (cal.component(.weekday,from:start) + 7 - cal.firstWeekday) % 7
        let count = cal.range(of:.day,in:.month,for:day)?.count ?? 31
        let projected = board.forecasts(in:DateInterval(start:start,end:cal.date(byAdding:.month,value:1,to:start) ?? start))
        let future = Dictionary(grouping:projected,by:{ cal.startOfDay(for:$0.1) })
        let days = Dictionary(grouping:tickets,by:{ cal.startOfDay(for:$0.due) })
        return VStack(spacing:7) {
            HStack {
                Button { day = cal.date(byAdding:.month,value:-1,to:day) ?? day; showAll = false }
                    label: { Image(systemName:"chevron.left") }
                Text(day,format:.dateTime.year().month(.wide)).font(.headline)
                Button { day = cal.date(byAdding:.month,value:1,to:day) ?? day; showAll = false }
                    label: { Image(systemName:"chevron.right") }
                Spacer()
                Button("今天") { day = Date(); showAll = false }
            }
            LazyVGrid(columns:Array(repeating:GridItem(.flexible(),spacing:3),count:7),spacing:4) {
                ForEach(0..<7,id:\.self) { i in
                    Text(cal.veryShortWeekdaySymbols[(cal.firstWeekday-1+i)%7]).font(.caption).foregroundStyle(.secondary)
                }
                ForEach(0..<(pad+count),id:\.self) { i in
                    if i < pad { Color.clear.frame(height:39) }
                    else if let date = cal.date(byAdding:.day,value:i-pad,to:start) {
                        let due = days[date] ?? []
                        let overdue = due.contains { !$0.completed(projects) && $0.due < Date() }
                        let focused = !showAll && cal.isDate(date,inSameDayAs:day)
                        Button { day = date; showAll = false; selected = nil } label: {
                            VStack(spacing:2) {
                                Text(verbatim:String(i-pad+1)).font(Theme.mono(13,.medium))
                                Text(due.isEmpty ? (future[date] == nil ? " " : "◦") : String(due.count)).font(Theme.mono(10,.bold))
                                    .foregroundStyle(overdue ? Theme.accent : Color.secondary)
                            }.frame(maxWidth:.infinity,minHeight:39)
                                .background(focused ? Color.secondary.opacity(0.22) : Color.secondary.opacity(0.05),
                                            in:RoundedRectangle(cornerRadius:5))
                                .contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }
                }
            }
            if !showAll {
                ForEach(future[cal.startOfDay(for:day)] ?? [],id:\.0.id) { plan,time in
                    Text("◦ " + plan.name + " · " + time.formatted()).font(.caption)
                }
            }
            HStack {
                Image(systemName:"calendar.badge.exclamationmark").foregroundStyle(Theme.accent)
                Text("橙色日期數字代表有逾期待辦。").font(.caption).foregroundStyle(.secondary)
                Spacer()
            }
        }.padding(.trailing,5)
    }

    private func ticketDetail(_ item: RoutineTicket,plan: RoutineSchedule) -> some View {
        let previous = board.prior(item,projects:projects)
        let pending = previous?.tasks.filter { $0.status != .pass }.count ?? 0
        return VStack(alignment:.leading,spacing:8) {
            Text(plan.template.title + " · " + plan.name).font(.headline)
            Text(plan.template.checks.sorted(by:{ $0.rawValue < $1.rawValue }).map { plan.template.rule.text($0) }.joined(separator:" · "))
                .font(.caption).lineLimit(3)
            if item.project == nil && previous != nil {
                Toggle(String(localized:"帶入前次未完成項目")+" (\(pending))",isOn:$carry).disabled(pending == 0)
            }
            HStack {
                Button("前後比對") { compare = true }.disabled(previous == nil)
                Spacer()
                Button(item.project == nil ? LocalizedStringKey("建立工作包") : "開啟工作包") {
                    if book.openTicket(item.id,carry:carry) { selection = .inspections }
                }.disabled(book.running).buttonStyle(AccentButtonStyle())
            }
        }
    }

    private func comparison(_ item: RoutineTicket) -> some View {
        let previous = board.prior(item,projects:projects)
        let current = projects.first { $0.id == item.project } ?? board.work(item,projects:projects,carry:carry)
        return VStack(alignment:.leading,spacing:10) {
            HStack {
                Text("前後比對").font(.title2.bold())
                Spacer()
                Button("完成") { compare = false }.keyboardShortcut(.cancelAction)
            }
            Text((previous?.name ?? "—") + "  →  " + (current?.name ?? "—")).foregroundStyle(.secondary)
            List(current?.devices ?? []) { d in
                let original = previous?.devices.first { $0.name == d.name && $0.ip == d.ip }
                Text(d.name + " · " + d.ip).bold()
                ForEach(d.tasks) { task in
                    let before = original?.tasks.first { $0.kind == task.kind }
                    HStack {
                        Text(task.kind.title)
                        Spacer()
                        Text(before?.status.title ?? "—").frame(width:100)
                        Image(systemName:"arrow.right")
                        Text(task.status.title).frame(width:100)
                    }
                    Text((before?.rule.text(task.kind) ?? "—") + " → " + task.rule.text(task.kind))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }.listStyle(.plain)
        }.padding(20).frame(width:620,height:470)
    }
}

private struct RoutineEditor: View {
    @Bindable var book: InspectionBook
    @Environment(\.dismiss) private var dismiss
    @State private var draft = RoutineTemplate(.plc)
    @State private var projectID: UUID?
    @State private var name = ""
    @State private var first = Date()
    @State private var frequency = RoutineInterval.weekly
    @State private var message = ""
    private var templates: [RoutineTemplate] { book.routines.templates }
    private var latestProjects: [InspectionProject] { book.state.projects.filter { !$0.devices.isEmpty } }
    private var current: InspectionProject? { latestProjects.first { $0.id == projectID } }
    private var original: RoutineTemplate? { templates.first { $0.id == draft.id && $0.version == draft.version } }

    var body: some View {
        VStack(alignment:.leading,spacing:13) {
            Text("範本與排程").font(.title2.bold())
            HStack(alignment:.top,spacing:20) {
                VStack(alignment:.leading,spacing:10) {
                    Menu(draft.title) {
                        ForEach(templates.indices.reversed(),id:\.self) { n in
                            Button(templates[n].title) { draft = templates[n] }
                        }
                    }
                    TextField("範本名稱",text:$draft.name)
                    ForEach(InspectionKind.allCases,id:\.self) { kind in
                        Toggle(kind.title,isOn:Binding(get:{ draft.checks.contains(kind) },set:{ yes in
                            if yes { draft.checks.insert(kind) } else { draft.checks.remove(kind) }
                        }))
                    }
                    if draft.checks.contains(.latency) {
                        HStack { Text("延遲上限 (ms)"); TextField("30",value:$draft.rule.limit,format:.number.grouping(.never)) }
                    }
                    if draft.checks.contains(.service) {
                        HStack { Text("TCP"); TextField("443",value:$draft.rule.port,format:.number.grouping(.never)) }
                    }
                    if draft.checks.contains(.wiring) { Text(draft.preset.instruction).font(.caption).foregroundStyle(.secondary) }
                    Button("另存新版") {
                        if book.plan({ try $0.save(draft) }), let latest = book.routines.templates.last { draft = latest }
                    }.disabled(!draft.valid || draft == original)
                }.frame(width:240)
                Divider()
                VStack(alignment:.leading,spacing:10) {
                    TextField("排程名稱",text:$name)
                    Picker("設備來源",selection:$projectID) {
                        ForEach(latestProjects) { p in Text(p.name).tag(p.id as UUID?) }
                    }
                    if let current {
                        List(current.devices) { device in
                            HStack { Text(device.name); Spacer(); Text(device.ip).font(Theme.mono(11)) }
                        }.frame(height:104).listStyle(.plain)
                    } else { Text("請先在巡檢專案建立設備清單。").foregroundStyle(.secondary) }
                    Picker("週期",selection:$frequency) {
                        ForEach(RoutineInterval.allCases,id:\.self) { item in Text(item.title).tag(item) }
                    }.pickerStyle(.segmented)
                    DatePicker("首次到期",selection:$first,in:(Calendar.current.date(byAdding:.year,value:-1,to:Date()) ?? Date())...)
                    Text(TimeZone.current.identifier).font(.caption).foregroundStyle(.secondary)
                    Text("固定使用所選版本，僅複製名稱與位址。").font(.caption).foregroundStyle(.secondary)
                }.frame(width:320)
            }.textFieldStyle(.roundedBorder)
            if !message.isEmpty || !book.message.isEmpty { Text(message.isEmpty ? book.message : message).foregroundStyle(Theme.accent) }
            HStack {
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                if draft != original { Text("請先另存新版。").foregroundStyle(Theme.accent) }
                Button("建立排程") {
                    guard let current else { return }
                    do {
                        let plan = try RoutineSchedule(name:name,template:draft,from:current,start:first,interval:frequency)
                        if book.plan({ try $0.schedule(plan,siteID:book.site.id); $0.catchUp(at:Date()) }) { dismiss() }
                    } catch { message = error.localizedDescription }
                }.disabled(draft != original || current == nil || !draft.valid ||
                            name.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty || name.count > 120)
                    .buttonStyle(AccentButtonStyle())
            }
        }.padding(20).frame(width:660,height:468)
        .onAppear {
            if let first = templates.first { draft = first }
            projectID = latestProjects.first { $0.id == book.current?.id }?.id ?? latestProjects.first?.id
        }
    }
}
