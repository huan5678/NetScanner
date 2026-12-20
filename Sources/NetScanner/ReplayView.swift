import AppKit
import ScannerCore
import SwiftUI
import UniformTypeIdentifiers

struct ReplayView: View {
    let model: AppModel
    let search: String
    @State private var input: ReplayInput?
    @State private var archive: ReplayArchive?
    @State private var preparing = false
    @State private var error = ""
    @State private var busy = false
    @State private var identity = UUID()

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            PageHeading(command: "replay", title: String(localized: "離線重播")) {
                Button("開啟封存…") { open() }
                Button("建立封存…") {
                    Task {
                        busy = true
                        defer { busy = false }
                        do {
                            input = try await model.replayInput()
                            preparing = true
                            error = ""
                        } catch { self.error = error.localizedDescription }
                    }
                }.buttonStyle(AccentButtonStyle())
            }.disabled(busy)
            if !error.isEmpty { Text(error).foregroundStyle(Theme.accent) }
            if busy { ProgressView() }
            if let archive {
                OfflinePlayer(archive: archive, search: search).id(identity)
            } else {
                ContentUnavailableView("唯讀重播", systemImage: "archivebox",
                                       description: Text("開啟本機封存，不會連線至設備或還原案場。"))
            }
        }
        .padding(20)
        .sheet(isPresented: $preparing) {
            if let input {
                ExportArchive(input: input) { result in
                    archive = result
                    identity = UUID()
                    preparing = false
                }
            }
        }
        #if QA
        .onReceive(NotificationCenter.default.publisher(for: QARunner.previewReplay)) { _ in
            if let source = QARunner.replayFixture {
                input = source
                let t = source.history.latestEnd ?? Date()
                let selection = ReplaySelection(input: source, window: DateInterval(start: t.addingTimeInterval(-3600), end: t))
                archive = try! ReplayArchive.decode(ReplayArchive(input: source, selection: selection).encoded())
                identity = UUID()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: QARunner.previewManifest)) { _ in preparing.toggle() }
        #endif
    }

    private func open() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.data]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        busy = true
        Task {
            defer { busy = false }
            do {
                let loaded = try await Task.detached { try ReplayArchive.load(from: url) }.value
                guard !model.retired else { return }
                archive = loaded
                identity = UUID()
                error = ""
            } catch { self.error = error.localizedDescription }
        }
    }
}

private struct ExportArchive: View {
    let input: ReplayInput
    let done: (ReplayArchive) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var options: ReplaySelection
    @State private var start: Date
    @State private var end: Date
    @State private var document: ReplayArchive?
    @State private var error = ""
    @State private var worker: Task<ReplayArchive, Error>?
    @State private var generation = UUID()

    init(input: ReplayInput, done: @escaping (ReplayArchive) -> Void) {
        self.input = input
        self.done = done
        let t = Date()
        _end = State(initialValue: t)
        _start = State(initialValue: t.addingTimeInterval(-3600))
        _options = State(initialValue: ReplaySelection(input: input, window: DateInterval(start: t.addingTimeInterval(-3600), end: t)))
    }

    private func toggle<T: Hashable>(_ path: WritableKeyPath<ReplaySelection,Set<T>>, _ key: T) -> Binding<Bool> {
        Binding(get: { options[keyPath: path].contains(key) }, set: {
            if $0 { options[keyPath: path].insert(key) } else { options[keyPath: path].remove(key) }
        })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            PageHeading(command: "export", title: String(localized: "封存清單")) {
                Button("取消") { worker?.cancel(); generation = UUID(); dismiss() }
                if document != nil { Button("返回") { document = nil } }
                Button(document == nil ? LocalizedStringKey("預覽") : "儲存封存…") {
                    if let document { save(document) } else { prepare() }
                }.disabled(worker != nil || start >= end || options.kinds.isEmpty).buttonStyle(AccentButtonStyle())
            }
            if !error.isEmpty { Text(error).foregroundStyle(Theme.accent) }
            if let document {
                OfflinePlayer(archive: document, search: "")
            } else {
                if worker != nil { ProgressView() }
                HStack(alignment: .top, spacing: 20) {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 10) {
                            ForEach(ReplayKind.allCases.filter { $0 != .incident }, id: \.self) { kind in
                                Toggle(kind.title, isOn: toggle(\.kinds, kind))
                            }
                            Divider()
                            Text("設備").font(.headline)
                            ForEach(input.targets.sorted(), id: \.self) { ip in
                                Toggle(IPv4.string(ip), isOn: toggle(\.targets, ip))
                            }
                            if options.kinds.contains(.snapshot) {
                                Divider()
                                ForEach(input.snapshots) { snap in
                                    Toggle(snap.name, isOn: toggle(\.snapshotIDs, snap.id))
                                }
                            }
                            if options.kinds.contains(.inspection) {
                                ForEach(input.project?.revisions ?? []) { rev in
                                    Toggle(rev.title, isOn: toggle(\.versions, rev.id))
                                }
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }.frame(width: 206)
                    Divider()
                    ScrollView {
                        VStack(alignment: .leading, spacing: 12) {
                            Picker("封存類型", selection: $options.masked) {
                                Text("完整工程版").tag(false)
                                Text("客戶遮蔽版").tag(true)
                            }.pickerStyle(.segmented)
                            Text(options.masked ? LocalizedStringKey("設備以序號表示，排除 IP、MAC、名稱及路由文字。") :
                                    "保留所選設備的位址、名稱與路由紀錄，請妥善保管。")
                            if !options.masked && options.kinds.contains(.modbus) && !input.trends.isEmpty {
                                Toggle("保留原始暫存器供離線模擬（v2）",isOn:$options.includeRegisters)
                                Text("原始值可能含機敏資料，僅限完整工程版。").font(.caption).foregroundStyle(Theme.accent)
                            }
                            Text("不含帳密、授權、管理網址、原始封包或自由備註。").foregroundStyle(.secondary)
                            Divider()
                            Text("量測時段").font(.headline)
                            DatePicker("開始時間", selection: $start)
                            DatePicker("結束時間", selection: $end)
                            Text("快照、驗收版本與照片依勾選項目納入。").font(.caption)
                            if options.kinds.contains(.photo) {
                                Text("請人工核對照片內的文字與人像。").foregroundStyle(Theme.accent)
                                ForEach(input.project?.photos ?? []) { photo in
                                    HStack {
                                        if let image = NSImage(data: photo.jpeg) {
                                            Image(nsImage: image).resizable().scaledToFit().frame(height: 85)
                                        }
                                        Toggle(photo.role.title, isOn: toggle(\.photos, photo.id))
                                            .disabled(options.masked && !photo.include)
                                    }
                                }
                            }
                        }
                    }
                }.disabled(worker != nil)
            }
        }.padding(20).frame(width: 780, height: 570)
    }

    private func prepare() {
        var request = options
        request.window = DateInterval(start: start, end: end)
        let ticket = UUID()
        generation = ticket
        let source = input, selection = request
        let task = Task.detached(priority: .userInitiated) { try ReplayArchive(input: source, selection: selection) }
        worker = task
        Task {
            let outcome = await task.result
            guard generation == ticket else { return }
            worker = nil
            do { document = try outcome.get(); error = "" }
            catch { self.error = error.localizedDescription }
        }
    }

    private func save(_ doc: ReplayArchive) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = doc.masked ? "client.nscan" : "engineering.nscan"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try doc.write(to: url); done(doc) }
        catch { self.error = error.localizedDescription }
    }
}

/// Deliberately accepts an immutable document only. No model, monitor or transport dependencies.
private struct OfflinePlayer: View {
    let archive: ReplayArchive
    let search: String
    let tracks: [ReplayTrack]
    @State private var device = 0
    @State private var cursor: Date
    @State private var start: Date
    @State private var end: Date
    @State private var selected: String?
    @State private var playing = false

    init(archive: ReplayArchive, search: String) {
        self.archive = archive
        self.search = search
        tracks = archive.tracks
        let start = min(archive.window.start, archive.entries.first?.time ?? archive.window.start)
        let end = max(archive.window.end, archive.entries.last?.time ?? archive.window.end)
        _start = State(initialValue: start)
        _end = State(initialValue: end)
        _cursor = State(initialValue: archive.caseCursor ?? archive.window.start.addingTimeInterval(archive.window.duration/2))
    }

    var body: some View {
        let filtered = tracks.filter { ($0.device == 0 || device == 0 || device == $0.device) &&
            (search.isEmpty || $0.id.localizedCaseInsensitiveContains(search) || archive.addresses[$0.device]?.contains(search) == true) }
        let current = filtered.first { $0.id == selected } ?? filtered.first
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label(archive.masked ? LocalizedStringKey("客戶遮蔽版") : "完整工程版", systemImage: "lock.fill").bold()
                Text("唯讀重播").foregroundStyle(.secondary)
                Text(verbatim: "v\(archive.version) · \(archive.entries.count)").font(Theme.mono(12))
                Spacer()
                Picker("設備", selection: $device) {
                    Text("全部").tag(0)
                    ForEach(Set(tracks.map(\.device)).filter { $0 != 0 }.sorted(), id: \.self) { n in
                        Text(verbatim: "#\(n) " + (archive.addresses[n] ?? "")).tag(n)
                    }
                }.frame(width: 190)
            }
            ScrollView(.horizontal) {
                HStack {
                    ForEach(ReplayKind.allCases.filter { archive.version == 3 ? $0 == .incident : $0 != .incident }, id: \.self) { kind in
                        Text(kind.title + " \(archive.manifest[kind] ?? 0)").font(.caption)
                            .foregroundStyle(archive.manifest[kind] == nil ? Color.secondary : .primary)
                    }
                }
            }
            HStack {
                DatePicker("開始時間", selection: $start)
                DatePicker("結束時間", selection: $end)
                Spacer()
                Button("重設") { start = archive.window.start; end = archive.window.end; cursor = start }
            }
            if start < end {
                HStack {
                    Button(playing ? LocalizedStringKey("暫停") : "重播") {
                        if cursor >= end { cursor = start }
                        playing.toggle()
                    }
                    Slider(value: Binding(get: { min(1, max(0, cursor.timeIntervalSince(start)/end.timeIntervalSince(start))) },
                                          set: { cursor = start.addingTimeInterval($0 * end.timeIntervalSince(start)) }))
                    Text(cursor, format: .dateTime.month().day().hour().minute().second().secondFraction(.fractional(3)))
                        .font(Theme.mono(11))
                }
                Divider()
                HStack(alignment: .top) {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 8) {
                            ForEach(filtered) { track in
                                Button { selected = track.id } label: {
                                    VStack(alignment: .leading, spacing: 5) {
                                        Text(track.id).lineLimit(2).font(.callout)
                                        HStack {
                                            band(track)
                                            Text(track.sample(at: cursor)?.text ?? "—").frame(width: 105, alignment: .trailing)
                                        }
                                    }.padding(8).background(current?.id == track.id ? Color.secondary.opacity(0.2) : Color.clear, in: RoundedRectangle(cornerRadius: 6))
                                }.buttonStyle(.plain)
                            }
                        }
                    }.frame(maxWidth: .infinity)
                    Divider()
                    if let current { inspector(current).frame(width: 215) }
                }
            } else { Text("請檢查起訖時間。").foregroundStyle(Theme.accent) }
        }
        .onChange(of: start) { playing = false; cursor = start }
        .onChange(of: end) { playing = false; cursor = min(cursor,end) }
        .task(id: playing) {
            while playing && !Task.isCancelled && start < end {
                do { try await Task.sleep(for: .milliseconds(160)) } catch { return }
                cursor = min(end, cursor.addingTimeInterval(max(0.16, end.timeIntervalSince(start)/300)))
                if cursor == end { playing = false }
            }
        }
    }

    private func band(_ track: ReplayTrack) -> some View {
        Canvas { context, size in
            let scale = size.width / max(0.001,end.timeIntervalSince(start))
            let visible = track.indices(in: DateInterval(start: start, end: max(start,end)))
            for i in max(0,visible.lowerBound-1)..<visible.upperBound {
                let entry = track.items[i]
                let left = entry.time.timeIntervalSince(start) * scale
                let duration = entry.kind == .inspection ? 0 : entry.end?.timeIntervalSince(entry.time) ?? entry.interval ?? 0
                let width = max(2,duration*scale)
                guard left + width >= 0 else { continue }
                let color = entry.band?.tint ?? (entry.communication?.failed == true || entry.status == .fail ? Theme.accent :
                    entry.value != nil || entry.status == .pass ? Color.green : Color.secondary)
                context.fill(Path(CGRect(x: left, y: 3, width: width, height: size.height-6)), with: .color(color))
            }
            context.fill(Path(CGRect(x: cursor.timeIntervalSince(start)*scale, y: 0, width: 2, height: size.height)), with: .color(.primary))
        }.frame(height: 20).clipped()
    }

    private func inspector(_ track: ReplayTrack) -> some View {
        VStack(alignment: .leading) {
            Text(track.id).bold()
            if let address = archive.addresses[track.device] { Text(address).font(Theme.mono(11)) }
            ScrollView {
                LazyVStack(alignment: .leading) {
                    ForEach(track.indices(in: DateInterval(start: start, end: max(start,end))), id: \.self) { i in
                        let item = track.items[i]
                        if item.time >= start && item.time <= end {
                            Button { playing = false; cursor = item.time } label: {
                                VStack(alignment: .leading) {
                                    Text(item.time, format: .dateTime.month().day().hour().minute().second().secondFraction(.fractional(3)))
                                        .font(.caption).monospacedDigit()
                                    Text(item.text)
                                    if let iv = item.interval { Text(verbatim: "Δ \(iv) s").font(.caption) }
                                    if let event = item.communication { Text(event.title).font(.caption) }
                                    if let bytes = item.photo, let image = NSImage(data: bytes) {
                                        Image(nsImage: image).resizable().scaledToFit().frame(maxHeight: 120)
                                    }
                                }.frame(maxWidth: .infinity, alignment: .leading)
                                    .foregroundStyle(cursor == item.time ? Theme.accent : .primary)
                            }.buttonStyle(.plain)
                            Divider()
                        }
                    }
                }
            }
        }
    }
}
