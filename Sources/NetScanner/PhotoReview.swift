import ScannerCore
import SwiftUI

struct PhotoReview: View {
    let source: DeliveryPhoto
    let previous: ReviewedPhoto?
    let save: (ReviewedPhoto) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var masks: [PhotoMask] = []
    @State private var sketch: CGRect?
    @State private var preview: ReviewedPhoto?
    @State private var working = false
    @State private var detection: Task<Void,Never>?
    @State private var error = ""
    @State private var selected: UUID?

    var body: some View {
        VStack(alignment:.leading,spacing:12) {
            PageHeading(command:"OCR",title:String(localized:"影像遮蔽")) {
                if working { ProgressView().controlSize(.small) }
                Button("加入文字建議框") { detect() }.disabled(working)
                Button("移除選取框") {
                    masks.removeAll { $0.id == selected }
                    selected = masks.last?.id
                }.disabled(selected == nil || working)
            }
            Text(source.label).font(.headline)
            Text("在原圖拖曳加框，點框選取。OCR 可能漏掉文字、臉孔或條碼，請人工檢查輸出影像。")
                .foregroundStyle(Theme.accent)
            if !error.isEmpty { Text(error).foregroundStyle(Theme.accent) }
            HStack(spacing:18) {
                VStack {
                    Text("原圖").bold()
                    if let original = NSImage(data:source.bytes) {
                        Surface(image:original,masks:$masks,selected:$selected,sketch:$sketch)
                            .allowsHitTesting(!working)
                    }
                }
                VStack {
                    Text("輸出影像").bold()
                    if let preview, preview.masks == masks, let output = NSImage(data:preview.pixels) {
                        Image(nsImage:output).resizable().scaledToFit()
                            .frame(maxWidth:.infinity,maxHeight:.infinity)
                            .background(Color.secondary.opacity(0.08))
                    } else { ProgressView().frame(maxWidth:.infinity,maxHeight:.infinity) }
                }
            }
            HStack {
                Text("遮蔽區域")
                Text(verbatim:String(masks.count)).font(Theme.mono(14,.bold))
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("已人工核對") {
                    guard let preview, preview.masks == masks else { return }
                    save(preview)
                    dismiss()
                }.buttonStyle(AccentButtonStyle()).disabled(working || preview?.masks != masks || sketch != nil)
            }
        }
        .padding(20).frame(width:870,height:520)
        .onAppear { masks = previous?.masks ?? []; selected = masks.last?.id }
        .onDisappear { detection?.cancel() }
        .task(id:masks) {
            let regions = masks
            let image = source
            do {
                let next = try await Task.detached(priority:.userInitiated) { try ReviewedPhoto(image,masks:regions) }.value
                guard !Task.isCancelled, regions == masks else { return }
                preview = next
            } catch { self.error = error.localizedDescription }
        }
    }

    private func detect() {
        working = true
        error = ""
        detection = Task {
            defer { working = false }
            let data = source.bytes
            do {
                let boxes = try await Task.detached(priority:.userInitiated) { try PhotoRedaction.suggestions(data) }.value
                guard !Task.isCancelled else { return }
                let extra = boxes.filter { box in !masks.contains { $0.rect == box.rect } }
                masks += extra
                selected = masks.last?.id
                if extra.isEmpty { error = String(localized:"沒有新增建議框，請繼續人工核對。") }
            } catch { self.error = error.localizedDescription }
        }
    }

    private struct Surface: View {
        let image: NSImage
        @Binding var masks: [PhotoMask]
        @Binding var selected: UUID?
        @Binding var sketch: CGRect?

        var body: some View {
            GeometryReader { proxy in
                let ratio = min(proxy.size.width/image.size.width,proxy.size.height/image.size.height)
                let w = image.size.width*ratio, h = image.size.height*ratio
                ZStack(alignment:.topLeading) {
                    Image(nsImage:image).resizable().frame(width:w,height:h)
                    ForEach(masks) { mask in
                        let rect = mask.rect
                        Rectangle().strokeBorder(mask.id == selected ? Theme.accent : Color.white,lineWidth:2)
                            .background(Color.black.opacity(0.22)).frame(width:rect.width*w,height:rect.height*h)
                            .offset(x:rect.minX*w,y:rect.minY*h)
                    }
                    if let sketch {
                        Rectangle().strokeBorder(Theme.accent,lineWidth:2).frame(width:sketch.width,height:sketch.height)
                            .offset(x:sketch.minX,y:sketch.minY)
                    }
                }
                .frame(width:w,height:h,alignment:.topLeading).clipped().contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance:0).onChanged { value in
                    sketch = CGRect(x:value.startLocation.x,y:value.startLocation.y,
                                    width:value.translation.width,height:value.translation.height).standardized
                }.onEnded { value in
                    defer { sketch = nil }
                    guard w > 0 && h > 0 else { return }
                    if abs(value.translation.width) < 3 || abs(value.translation.height) < 3 {
                        let point = CGPoint(x:value.location.x/w,y:value.location.y/h)
                        selected = masks.last { $0.rect.contains(point) }?.id
                    } else if let mask = PhotoMask(CGRect(x:value.startLocation.x/w,y:value.startLocation.y/h,
                                     width:value.translation.width/w,height:value.translation.height/h)) {
                        masks.append(mask)
                        selected = mask.id
                    }
                })
                .position(x:proxy.size.width/2,y:proxy.size.height/2)
            }.background(Color.secondary.opacity(0.08))
        }
    }
}
