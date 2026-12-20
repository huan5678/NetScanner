import AppKit
import PDFKit
import ScannerCore

@MainActor enum LabelPDF {
    struct Entry: Identifiable, Equatable {
        let id: UUID
        let title: String
        let subtitle: String
        let payload: String
    }

    static func render(_ entries: [Entry], sheet: LabelSheet, logo: NSImage?) throws -> Data {
        let data = NSMutableData()
        var box = CGRect(origin:.zero,size:sheet.paper)
        guard !entries.isEmpty, let consumer = CGDataConsumer(data:data),
              let pdf = CGContext(consumer: consumer,mediaBox:&box,nil) else { throw CocoaError(.fileWriteUnknown) }
        for (i,entry) in entries.enumerated() {
            if i % sheet.capacity == 0 { pdf.beginPDFPage(nil) }
            let frame = sheet.rect(i)
            let code = try AssetQR.image(entry.payload)
            draw(entry, image:code, frame:frame, on:pdf, paperHeight:box.height, logo:logo)
            if i % sheet.capacity == sheet.capacity-1 || i == entries.count-1 { pdf.endPDFPage() }
        }
        pdf.closePDF()
        return data as Data
    }

    private static func draw(_ entry: Entry, image: CGImage, frame: CGRect, on pdf: CGContext,
                             paperHeight: CGFloat, logo: NSImage?) {
        pdf.saveGState()
        pdf.translateBy(x: frame.minX, y: paperHeight-frame.minY)
        pdf.scaleBy(x:1,y:-1)
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState(); pdf.restoreGState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext:pdf,flipped:true)
        let size = frame.size
        pdf.setLineWidth(0.3)
        pdf.setStrokeColor(NSColor.lightGray.cgColor)
        pdf.stroke(CGRect(origin:.zero,size:size).insetBy(dx:0.25,dy:0.25))
        let side = min(size.height-6,size.width * 0.58)
        pdf.interpolationQuality = .none
        NSImage(cgImage:image,size:.zero).draw(in: CGRect(x:3,y:(size.height-side)/2,width:side,height:side),
                                              from:.zero,operation:.copy,fraction:1,respectFlipped:true,hints:nil)
        let x = side+5, width = size.width-x-5
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        func line(_ text: String, _ y: CGFloat, _ bold: Bool) {
            (text as NSString).draw(in: CGRect(x:x,y:y,width:width,height:14), withAttributes:[
                .font:NSFont.systemFont(ofSize:bold ? 10 : 8,weight:bold ? .semibold : .regular),
                .paragraphStyle:style, .foregroundColor:NSColor.black
            ])
        }
        if let logo {
            let scale = min(width / logo.size.width, min(18,size.height/4) / logo.size.height)
            logo.draw(in:CGRect(x:x,y:4,width:scale*logo.size.width,height:scale*logo.size.height),
                      from:.zero,operation:.sourceOver,fraction:1,respectFlipped:true,hints:nil)
        }
        let y = size.height/2 - (logo == nil ? 13 : 6)
        line(entry.title, y, true)
        line(entry.subtitle,y+14,false)
    }

    static func png(_ pdf: Data, page: Int) throws -> Data {
        guard let p = PDFDocument(data:pdf)?.page(at:page) else { throw CocoaError(.fileReadCorruptFile) }
        let box = p.bounds(for:.mediaBox)
        let scale: CGFloat = 4
        guard let bitmap = CGContext(data:nil,width:Int(ceil(box.width*scale)),height:Int(ceil(box.height*scale)),
                                     bitsPerComponent:8,bytesPerRow:0,space:CGColorSpaceCreateDeviceRGB(),
                                     bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue) else { throw CocoaError(.fileWriteUnknown) }
        bitmap.scaleBy(x:scale,y:scale)
        bitmap.setFillColor(NSColor.white.cgColor)
        bitmap.fill(box)
        bitmap.interpolationQuality = .none
        p.draw(with:.mediaBox,to:bitmap)
        guard let image = bitmap.makeImage(),
              let data = NSBitmapImageRep(cgImage:image).representation(using:.png,properties:[:]) else { throw CocoaError(.fileWriteUnknown) }
        return data
    }
}
