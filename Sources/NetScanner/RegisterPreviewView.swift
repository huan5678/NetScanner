import ScannerCore
import SwiftUI

struct RegisterPreviewView: View {
    @Bindable var preview: RegisterPreview
    let labels: [Int: ModbusLabel]
    let search: String

    var body: some View {
        let rows = ModbusFormat.uint16.rows(preview.registers, start: preview.start, wordSwap: false)
        let shown = search.isEmpty ? rows : rows.filter {
            "\($0.address) \($0.raw) \($0.value) \(labels[$0.address]?.name ?? "")".localizedCaseInsensitiveContains(search)
        }
        GeometryReader { size in
            VStack(spacing: 0) {
                ScrollViewReader { proxy in
                    Table(shown, selection: Binding<Int?>(
                        get: { preview.address },
                        set: { if let address = $0 { preview.select(address) } }
                    )) {
                        TableColumn("位址") { r in Text(verbatim: String(r.address)).font(Theme.mono(13, .bold)) }.width(64)
                        TableColumn("名稱") { r in Text(verbatim: labels[r.address]?.name ?? "—") }
                        TableColumn("原始 Hex") { r in Text(verbatim: r.raw).font(Theme.mono(12)) }
                        TableColumn("UInt16") { r in Text(verbatim: r.value).font(Theme.mono(12)) }
                    }
                    .alternatingRowBackgrounds(.disabled)
                    .onChange(of: preview.address, initial: true) { proxy.scrollTo(preview.address) }
                }
                Divider()
                ScrollView {
                    panel(width: size.size.width)
                }
                .frame(height: min(302, max(110, size.size.height - 82)))
                .background(.quaternary.opacity(0.4))
            }
        }
    }

    private func panel(width: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text(verbatim: "decode").font(Theme.mono(12, .bold)).foregroundStyle(Theme.onAccent)
                    .padding(.horizontal, 7).padding(.vertical, 2).background(Theme.accent)
                Text("解碼比對").font(.headline)
                Spacer()
                Button { preview.select(preview.address - 1) } label: {
                    Label("上一個位址", systemImage: "chevron.left").labelStyle(.iconOnly)
                }.disabled(preview.address == preview.start)
                Text("位址 \(String(preview.address))").font(Theme.mono(13, .bold))
                Button { preview.select(preview.address + 1) } label: {
                    Label("下一個位址", systemImage: "chevron.right").labelStyle(.iconOnly)
                }.disabled(preview.address == preview.last)
            }
            HStack(spacing: 16) {
                VStack(alignment: .leading) {
                    Text("手冊編號").font(.caption).foregroundStyle(.secondary)
                    Text(verbatim: String(preview.manualNumber)).font(Theme.mono(16, .bold))
                }
                VStack(alignment: .leading) {
                    Text("原始 Hex").font(.caption).foregroundStyle(.secondary)
                    Text(verbatim: preview.raw).font(Theme.mono(14, .bold)).textSelection(.enabled)
                }
                Spacer(minLength: 0)
                Picker("位元數", selection: $preview.wide) {
                    Text(verbatim: "32-bit").tag(false)
                    Text(verbatim: "64-bit").tag(true)
                }.labelsHidden().pickerStyle(.segmented).fixedSize()
            }
            comparisons(available: width - 24)
            HStack {
                Text(verbatim: String(format: "Bit · 0x%04X", preview.word)).font(Theme.mono(12))
                Spacer()
                Text("最低位元在右側 ↓").font(.caption)
            }.foregroundStyle(.secondary)
            HStack(spacing: 3) {
                ForEach((0...15).reversed(), id: \.self) { bit in
                    let set = (preview.word >> bit) & 1 == 1
                    VStack(spacing: 3) {
                        Text(verbatim: String(bit)).font(Theme.mono(10)).foregroundStyle(.secondary)
                        Text(verbatim: set ? "1" : "0").font(Theme.mono(14, .bold))
                            .frame(maxWidth: .infinity).padding(.vertical, 4)
                            .foregroundStyle(set ? Color(nsColor: .windowBackgroundColor) : .secondary)
                            .background(set ? Color.primary : Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 4))
                    }.padding(.trailing, bit == 8 ? 5 : 0)
                }
            }
        }.padding(12)
    }

    private func comparisons(available: CGFloat) -> some View {
        let rows = preview.comparisons
        let width = preview.wide ? "64" : "32"
        let compact = available < 475
        let spacing: CGFloat = compact ? 5 : 12
        let column = max(0, (available - 4 * spacing) / 5)
        return ScrollView(.horizontal) {
            Grid(alignment: .trailing, horizontalSpacing: spacing, verticalSpacing: 4) {
                GridRow {
                    Text("排列").gridColumnAlignment(.leading)
                    Text("解碼用 Hex").gridColumnAlignment(.leading)
                    Text(verbatim: "Float" + width)
                    Text(verbatim: "Int" + width)
                    Text(verbatim: "UInt" + width)
                }.font(.caption).foregroundStyle(.secondary)
                ForEach(rows) { row in
                    Divider().gridCellUnsizedAxes(.horizontal)
                    GridRow {
                        Text(verbatim: row.id).frame(minWidth: column * 0.62, alignment: .leading)
                        Text(verbatim: row.hex).foregroundStyle(.secondary).frame(minWidth: column, alignment: .leading)
                        Text(verbatim: row.floating).bold().frame(minWidth: column * 1.26, alignment: .trailing)
                        Text(verbatim: row.signed).frame(minWidth: column, alignment: .trailing)
                        Text(verbatim: row.unsigned).frame(minWidth: column, alignment: .trailing)
                    }.font(Theme.mono(compact ? 10 : preview.wide ? 11 : 12))
                }
                if rows.isEmpty {
                    Text("缺值，需要 \(String(preview.required)) 個暫存器，目前剩 \(String(preview.last - preview.address + 1)) 個。")
                        .foregroundStyle(Theme.accent).gridCellColumns(5)
                }
            }.fixedSize().textSelection(.enabled)
        }.frame(height: 126, alignment: .top)
    }
}

struct RegisterPreviewInspector: View {
    @Bindable var preview: RegisterPreview
    let step: ModbusStep
    var body: some View {
        Section("讀取結果") {
            LabeledContent("Unit ID", value: String(step.lastUnit))
            LabeledContent("資料表", value: step.lastTable == .holdingRegisters ? "Holding" : "Input")
            LabeledContent("位址", value: "\(preview.start) – \(preview.last)")
        }
        Section {
            Picker("手冊編號", selection: $preview.oneBased) {
                Text("0 起算").tag(false)
                Text("1 起算").tag(true)
            }.pickerStyle(.segmented).labelsHidden()
        } header: {
            Text("手冊編號")
        } footer: {
            Text("只改變手冊編號的顯示，不會改變通訊位址。")
        }
        let named = step.labels.keys.sorted().filter { (preview.start...preview.last).contains($0) && step.labels[$0]?.name.isEmpty == false }
        if !named.isEmpty {
            Section("快速對照") {
                ForEach(named, id: \.self) { address in
                    Button { preview.select(address) } label: {
                        HStack {
                            Text(verbatim: step.labels[address]?.name ?? "").lineLimit(1)
                            Spacer()
                            Text(verbatim: String(address)).font(Theme.mono(12))
                            Image(systemName: "chevron.right").font(.caption)
                        }.contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
            }
        }
        Section("排列規則") {
            Text("每個字母代表原始資料的一個 byte。由上到下依序為原順序、字內交換、反轉字序、全部反轉。")
        }
    }
}
