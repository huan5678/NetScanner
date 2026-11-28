import ScannerCore
import SwiftUI

/// Modbus TCP 工具：讀取、寫入（需勾選確認＋對話框再確認）、unit ID 掃描、裝置識別
struct ModbusView: View {
    let target: ToolTarget

    enum WriteTarget: String, CaseIterable { case coils = "Coils", holding = "Holding Registers" }
    struct UnitRow: Identifiable { let unit: UInt8; let status: String; var id: UInt8 { unit } }

    @State private var ip = ""
    @State private var port: UInt16 = 502
    @State private var unit: UInt8 = 1
    // 讀取
    @State private var table = ModbusTable.holdingRegisters
    @State private var start = 0
    @State private var count = 10
    @State private var format = ModbusFormat.uint16
    @State private var wordSwap = false
    @State private var rows: [ModbusFormat.Row] = []
    @State private var lastRegs: [UInt16] = []
    @State private var lastStart = 0
    // 寫入
    @State private var writeTarget = WriteTarget.holding
    @State private var writeStart = 0
    @State private var writeText = ""
    @State private var writeArmed = false
    @State private var pendingWrite: [UInt16]?
    // Unit ID 掃描
    @State private var unitRange = "1-247"
    @State private var units: [UnitRow] = []
    @State private var scanningUnits = false
    // 狀態
    @State private var busy: Task<Void, Never>?
    @State private var status = String(localized: "就緒")
    @State private var error: String?

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("主機")
                TextField("主機", text: $ip).frame(width: 160).labelsHidden()
                Text(verbatim: "Port")
                TextField("Port", value: $port, format: .number.grouping(.never)).frame(width: 70).labelsHidden()
                Text(verbatim: "Unit ID")
                TextField("Unit ID", value: $unit, format: .number).frame(width: 60).labelsHidden()
                    .help("0～255；直接連 Modbus TCP 裝置常用 1 或 255，閘道器後方的 RTU 裝置用它們各自的位址")
                Spacer()
                Button("裝置識別") { run(identify) }
            }
            .padding([.horizontal, .top], 10)

            HStack(alignment: .top) {
                GroupBox("讀取") {
                    Grid(alignment: .leading, verticalSpacing: 8) {
                        GridRow {
                            Text("資料表").gridColumnAlignment(.trailing)
                            Picker("資料表", selection: $table) {
                                Text(verbatim: "Coils (FC 1)").tag(ModbusTable.coils)
                                Text(verbatim: "Discrete Inputs (FC 2)").tag(ModbusTable.discreteInputs)
                                Text(verbatim: "Holding Registers (FC 3)").tag(ModbusTable.holdingRegisters)
                                Text(verbatim: "Input Registers (FC 4)").tag(ModbusTable.inputRegisters)
                            }
                            .labelsHidden()
                        }
                        GridRow {
                            Text("起始位址")
                            HStack {
                                TextField("起始位址", value: $start, format: .number.grouping(.never)).frame(width: 80).labelsHidden()
                                Text("數量")
                                TextField("數量", value: $count, format: .number.grouping(.never)).frame(width: 60).labelsHidden()
                            }
                        }
                        GridRow {
                            Text("格式")
                            HStack {
                                Picker("格式", selection: $format) {
                                    ForEach(ModbusFormat.allCases, id: \.self) { Text(verbatim: $0.rawValue) }
                                }
                                .labelsHidden().frame(width: 100).disabled(table.isBits)
                                Toggle("低位 word 在前（CDAB）", isOn: $wordSwap).disabled(table.isBits || !format.is32Bit).fixedSize()
                            }
                        }
                        GridRow {
                            Color.clear.gridCellUnsizedAxes([.horizontal, .vertical])
                            Button("讀取") { run(read) }.keyboardShortcut(.defaultAction)
                        }
                    }
                    .padding(4)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                GroupBox("寫入") {
                    Grid(alignment: .leading, verticalSpacing: 8) {
                        GridRow {
                            Text("寫入目標").gridColumnAlignment(.trailing)
                            Picker("寫入目標", selection: $writeTarget) {
                                ForEach(WriteTarget.allCases, id: \.self) { Text(verbatim: $0.rawValue) }
                            }
                            .labelsHidden()
                        }
                        GridRow {
                            Text("起始位址")
                            TextField("起始位址", value: $writeStart, format: .number.grouping(.never)).frame(width: 80).labelsHidden()
                        }
                        GridRow {
                            Text("值")
                            TextField(writeTarget == .coils ? LocalizedStringKey("值（0/1，逗號分隔）") : "值（逗號分隔，可用 0x）", text: $writeText)
                                .labelsHidden()
                        }
                        GridRow {
                            Color.clear.gridCellUnsizedAxes([.horizontal, .vertical])
                            VStack(alignment: .leading) {
                                Toggle("我了解寫入會直接改變設備狀態", isOn: $writeArmed)
                                Button("寫入…", role: .destructive) { prepareWrite() }.disabled(!writeArmed || writeText.isEmpty)
                            }
                        }
                    }
                    .padding(4)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(10)

            HSplitView {
                Table(rows) {
                    TableColumn("位址") { r in Text(String(r.address)).monospacedDigit() }.width(min: 60, ideal: 80)
                    TableColumn("原始值") { r in Text(r.raw).font(.body.monospaced()) }.width(min: 80, ideal: 110)
                    TableColumn("值") { r in Text(r.value).textSelection(.enabled) }
                }
                .frame(minWidth: 420)
                VStack(alignment: .leading) {
                    Text("Unit ID 掃描").font(.headline)
                    HStack {
                        TextField("範圍，例如 1-247", text: $unitRange)
                        Button(scanningUnits ? LocalizedStringKey("停止") : "掃描") {
                            if scanningUnits { busy?.cancel() } else { run(scanUnits) }
                        }
                        .disabled(busy != nil && !scanningUnits)
                    }
                    List(units) { u in
                        Button { unit = u.unit } label: {
                            HStack { Text(verbatim: "Unit \(u.unit)").monospacedDigit(); Spacer(); Text(u.status).foregroundStyle(.secondary) }
                        }
                        .buttonStyle(.plain)
                    }
                    Text("點選結果可設為目前的 Unit ID").font(.caption).foregroundStyle(.secondary)
                }
                .padding(8)
                .frame(minWidth: 220, idealWidth: 260)
            }

            HStack {
                if busy != nil { ProgressView().controlSize(.small) }
                Text(error ?? status).foregroundStyle(error == nil ? Color.secondary : Color.red).lineLimit(2)
                Spacer()
            }
            .font(.callout)
            .padding(8)
        }
        .frame(minWidth: 860, minHeight: 600)
        .navigationTitle(Text("Modbus — \(target.name.isEmpty ? ip : target.name)"))
        .onAppear { ip = target.ip }
        .onDisappear { busy?.cancel() }
        .onChange(of: format) { reformat() }
        .onChange(of: wordSwap) { reformat() }
        .alert("確定要寫入嗎？", isPresented: Binding(get: { pendingWrite != nil }, set: { if !$0 { pendingWrite = nil } }),
               presenting: pendingWrite) { values in
            Button("寫入", role: .destructive) { run { try await write(values) } }
            Button("取消", role: .cancel) {}
        } message: { values in
            Text("\(ip) unit \(String(unit))：\(writeTarget.rawValue) 位址 \(String(writeStart))～\(String(writeStart + values.count - 1))，共 \(values.count) 個值：\(values.prefix(20).map(String.init).joined(separator: ", "))\(values.count > 20 ? "…" : "")")
        }
    }

    // MARK: 動作

    private func client() throws -> ModbusClient {
        guard let host = IPv4.parse(ip) else { throw ModbusError.invalid(String(localized: "主機必須是 IPv4 位址")) }
        return ModbusClient(host: host, port: port)
    }

    /// 在背景執行一個動作；同時間只允許一個
    private func run(_ op: @escaping () async throws -> Void) {
        guard busy == nil else { return }
        error = nil
        status = String(localized: "處理中…")
        busy = Task {
            do { try await op() } catch { self.error = error.localizedDescription }
            busy = nil
        }
    }

    private func background<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await Task.detached { try work() }.value
    }

    private func read() async throws {
        guard (0...65535).contains(start) else { throw ModbusError.invalid(String(localized: "位址要在 0～65535")) }
        let c = try client(), table = table, unit = unit, start = start, count = count
        let regs = try await background { try c.read(table, unit: unit, start: UInt16(start), count: count) }
        lastRegs = regs
        lastStart = start
        reformat()
        status = String(localized: "讀到 \(regs.count) 個值")
    }

    private func reformat() {
        rows = (table.isBits ? ModbusFormat.uint16 : format).rows(lastRegs, start: lastStart, wordSwap: wordSwap)
    }

    private func prepareWrite() {
        do {
            guard (0...65535).contains(writeStart) else { throw ModbusError.invalid(String(localized: "位址要在 0～65535")) }
            pendingWrite = try ModbusFormat.parseValues(writeText, coils: writeTarget == .coils)
        } catch { self.error = error.localizedDescription }
    }

    private func write(_ values: [UInt16]) async throws {
        let c = try client(), unit = unit, addr = UInt16(writeStart), coils = writeTarget == .coils
        try await background {
            switch (coils, values.count) {
            case (true, 1): try c.writeCoil(unit: unit, address: addr, values[0] == 1)
            case (true, _): try c.writeCoils(unit: unit, start: addr, values.map { $0 == 1 })
            case (false, 1): try c.writeRegister(unit: unit, address: addr, values[0])
            case (false, _): try c.writeRegisters(unit: unit, start: addr, values)
            }
        }
        // 寫完讀回確認
        table = coils ? .coils : .holdingRegisters
        start = writeStart
        count = values.count
        try await read()
        status = String(localized: "已寫入 \(values.count) 個值，下方為讀回的結果")
        writeArmed = false
    }

    private func identify() async throws {
        let c = try client(), unit = unit
        let ids = try await background { try c.deviceIdentification(unit: unit) }
        let names = [0: String(localized: "廠商"), 1: String(localized: "產品代碼"), 2: String(localized: "版本")]
        status = ids.keys.sorted().map { "\(names[Int($0)] ?? "#\($0)")：\(ids[$0]!)" }.joined(separator: "　")
        if ids.isEmpty { status = String(localized: "裝置沒有提供識別資訊") }
    }

    private func scanUnits() async throws {
        let list = try ModbusFormat.parseUnits(unitRange)
        let c = try client()
        units = []
        scanningUnits = true
        defer { scanningUnits = false }
        for u in list {
            if Task.isCancelled { break }
            status = String(localized: "掃描 unit \(String(u))…")
            let s = await Task.detached { c.probeUnit(u) }.value
            switch s {
            case .responds: units.append(UnitRow(unit: u, status: String(localized: "有回應")))
            case .exception(let code): units.append(UnitRow(unit: u, status: String(localized: "例外 \(Int(code))（裝置存在）")))
            case .absent: break
            }
            try? await Task.sleep(for: .milliseconds(50))   // 間隔一下，避免壓垮老舊設備
        }
        status = String(localized: "找到 \(units.count) 個 unit")
    }
}
