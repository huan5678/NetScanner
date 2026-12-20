import ScannerCore
import SwiftUI

enum RackSheet: Identifiable {
    case cabinet(Cabinet), mount(RackMount), cable(RackCable), proof(CableProof), label(RackCable)
    var id: UUID {
        switch self {
        case .cabinet(let x): x.id
        case .mount(let x): x.id
        case .cable(let x),.label(let x): x.id
        case .proof(let x): x.id
        }
    }
}

struct RackEditor: View {
    let model: AppModel
    let edit: RackSheet
    let done: (RackSheet) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var cabinet = Cabinet()
    @State private var mount = RackMount(cabinet:UUID())
    @State private var cable = RackCable(RackJack(UUID()),RackJack(UUID()))
    @State private var error = ""
    private var ledger: RackLedger { model.racks.value }

    var body: some View {
        VStack(alignment:.leading,spacing:15) {
            Text("機櫃與配線").font(.title2.bold())
            switch edit {
            case .cabinet:
                TextField("機櫃名稱",text:$cabinet.name)
                Stepper(value:$cabinet.units,in:1...60) { Text(verbatim:"\(cabinet.units) U") }
            case .mount: mounting
            case .cable: cabling
            default: EmptyView()
            }
            if !error.isEmpty { Text(error).foregroundStyle(Theme.accent) }
            HStack {
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("儲存") { save() }.buttonStyle(AccentButtonStyle())
            }
        }.textFieldStyle(.roundedBorder).padding(22).frame(width:530)
        .onAppear {
            switch edit {
            case .cabinet(let item): cabinet = item
            case .mount(let item): mount = item
            case .cable(let item): cable = item
            default: break
            }
        }
    }

    private var mounting: some View {
        VStack(alignment:.leading,spacing:12) {
            Picker("機櫃",selection:$mount.cabinet) {
                ForEach(ledger.cabinets) { rack in Text(rack.name).tag(rack.id) }
            }
            Picker("",selection:$mount.panel) {
                Text("設備").tag(false)
                Text("配線架").tag(true)
            }.pickerStyle(.segmented).labelsHidden()
            if !mount.panel {
                Picker("資產身分",selection:Binding(get:{ mount.asset },set:{ id in
                    mount.asset = id
                    if let item = model.assets.ledger.assets.first(where:{ $0.id == id }) { mount.name = item.name }
                })) {
                    Text("手動輸入").tag(nil as UUID?)
                    ForEach(model.assets.ledger.assets.filter { !$0.candidate }) { item in
                        Text(item.name + " " + item.number).tag(item.id as UUID?)
                    }
                }
            }
            TextField("名稱",text:$mount.name)
            Grid(alignment:.leading) {
                GridRow { Text("起始 U 位"); TextField("U",value:$mount.start,format:.number) }
                GridRow { Text("高度"); TextField("U",value:$mount.height,format:.number); Text("U") }
                GridRow { Text("埠數"); TextField("1…192",value:$mount.ports,format:.number) }
            }
            if mount.panel {
                Picker("前後對應",selection:$mount.reversed) {
                    Text("同號").tag(false)
                    Text("反序").tag(true)
                }
            } else { face($mount.rear) }
        }
    }

    private var cabling: some View {
        VStack(alignment:.leading,spacing:11) {
            TextField("線材編號",text:$cable.number)
            Picker("",selection:Binding(get:{ cable.fiber },set:{ fiber in
                cable.fiber = fiber
                cable.cores = fiber ? 2 : 8
                cable.specification = fiber ? "OS2" : "Cat 6A"
            })) {
                Text("銅纜").tag(false)
                Text("光纖").tag(true)
            }.labelsHidden().pickerStyle(.segmented)
            Grid(alignment:.leading) {
                GridRow { Text("規格"); TextField("Cat 6A / OS2",text:$cable.specification) }
                GridRow { Text("長度"); TextField("m",value:$cable.length,format:.number); Text("m") }
                GridRow { Text("芯數"); TextField("1…3456",value:$cable.cores,format:.number.grouping(.never)) }
                GridRow { Text("顏色"); TextField("顏色",text:$cable.color) }
                GridRow { Text("用途"); TextField("用途",text:$cable.purpose) }
            }
            endpoint("A",$cable.first)
            Divider()
            endpoint("B",$cable.second)
        }
    }

    private func face(_ rear: Binding<Bool>) -> some View {
        Picker("埠面",selection:rear) { Text("正面").tag(false); Text("背面").tag(true) }
            .pickerStyle(.segmented)
    }

    private func endpoint(_ side: String, _ binding: Binding<RackJack>) -> some View {
        let selected = ledger.mounts.first { $0.id == binding.wrappedValue.mount }
        return VStack(alignment:.leading,spacing:6) {
            Picker(side,selection:Binding(get:{ binding.wrappedValue.mount },set:{ id in
                if let m = ledger.mounts.first(where:{ $0.id == id }) { binding.wrappedValue = RackJack(id,rear:m.rear) }
            })) {
                ForEach(ledger.mounts) { m in Text(ledger.summary(m)).tag(m.id) }
            }
            HStack {
                if let selected,selected.panel { face(binding.rear) }
                else { Text(binding.wrappedValue.rear ? LocalizedStringKey("背面") : "正面") }
                Spacer()
                Stepper(value:binding.port,in:1...max(1,selected?.ports ?? 1)) {
                    Text(binding.wrappedValue.label).font(Theme.mono(14,.bold))
                }
            }
        }
    }

    private func save() {
        let value: RackSheet
        switch edit {
        case .cabinet: value = .cabinet(cabinet)
        case .mount:
            if mount.panel { mount.asset = nil; mount.rear = false }
            else { mount.reversed = false }
            value = .mount(mount)
        case .cable: value = .cable(cable)
        default: return
        }
        guard model.racks.change({ state in
            switch value {
            case .cabinet(let x): try state.put(x)
            case .mount(let x): try state.put(x)
            case .cable(let x): try state.put(x)
            default: break
            }
        }) else { error = model.racks.error; return }
        done(value)
        dismiss()
    }
}
