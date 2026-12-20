import AppKit
import PDFKit
import ScannerCore
import UniformTypeIdentifiers
import SwiftUI

/// The exact same PDF bytes are used for the preview and atomic export.
@MainActor final class ReportPDF {
    private let ink = NSColor(calibratedRed: 0.11, green: 0.19, blue: 0.23, alpha: 1)
    private let accent = NSColor(calibratedRed: 0.68, green: 0.25, blue: 0.03, alpha: 1)
    private let green = NSColor(calibratedRed: 0.04, green: 0.39, blue: 0.31, alpha: 1)
    private let pale = NSColor(calibratedWhite: 0.93, alpha: 1)
    private let gray = NSColor(calibratedWhite: 0.34, alpha: 1)
    private let context: CGContext
    private let logo: NSImage?
    private var heading = String(localized:"網路工程驗收報告")
    private var runningFooter: String?
    private var totalPages: Int?
    private var page = 0
    private var y: CGFloat = 0
    private let bottom: CGFloat = 776
    private let width: CGFloat = 515

    private init(_ context: CGContext, logo: NSImage?) {
        self.context = context
        self.logo = logo
    }

    static func render(_ report: AcceptanceReport, logo: NSImage?) throws -> Data {
        let buffer = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 595, height: 842)
        guard let consumer = CGDataConsumer(data: buffer),
              let context = CGContext(consumer: consumer, mediaBox: &box, nil) else { throw CocoaError(.fileWriteUnknown) }
        let renderer = ReportPDF(context, logo: logo)
        renderer.draw(report)
        renderer.finishPage()
        context.closePDF()
        let data = buffer as Data
        guard let pdf = PDFDocument(data: data), pdf.pageCount == renderer.page else { throw CocoaError(.fileWriteUnknown) }
        return data
    }

    static func incident(_ investigation: IncidentCase) throws -> Data {
        let file = investigation.masked
        guard (1...5000).contains(file.points.count) else { throw ReplayArchive.Problem.tooLarge }
        let data = NSMutableData()
        var box = CGRect(x:0,y:0,width:595,height:842)
        guard let consumer = CGDataConsumer(data:data), let ctx = CGContext(consumer:consumer,mediaBox:&box,nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        let doc = ReportPDF(ctx,logo:nil)
        doc.heading = String(localized:"故障回溯")
        doc.beginPage()
        doc.paragraph(file.anchor.formatted(date:.abbreviated,time:.standard) + " ± \(file.minutes) min",size:17,bold:true)
        doc.paragraph(file.finding.title + " · " + String(localized:"受影響目標") + " \(file.affected.count)",bold:true)
        doc.paragraph(String(localized:"時間接近無法證明因果。個案名稱與註記僅留本機。"),color:doc.gray)
        doc.paragraph("NTP · " + (file.clock?.detail ?? String(localized:"時間可信度不足")))
        if !file.missing.isEmpty {
            doc.paragraph(String(localized:"缺資料") + " · " + file.missing.map(\.title).joined(separator:", "),color:doc.gray)
        }
        doc.table([String(localized:"時間"),String(localized:"來源"),String(localized:"目標"),String(localized:"觀測事實")],
            file.points.map { point in
                let date = point.time.formatted(date:.numeric,time:.standard)
                let end = point.end.map { " – " + $0.formatted(date:.omitted,time:.standard) } ?? ""
                return [date + end, point.lane.title,point.subject,point.detail]
            }, weights:[3.5,1.7,1.3,4.0])
        doc.finishPage()
        ctx.closePDF()
        guard PDFDocument(data:data as Data)?.pageCount == doc.page else { throw CocoaError(.fileWriteUnknown) }
        return data as Data
    }

    private func fill(_ rect: CGRect, _ color: NSColor) {
        context.setFillColor(color.cgColor)
        context.fill(rect)
    }

    private func text(_ s: String, x: CGFloat, y: CGFloat, size: CGFloat = 10, bold: Bool = false, color: NSColor? = nil) {
        (s as NSString).draw(at: CGPoint(x: x, y: y), withAttributes: [
            .font: NSFont.systemFont(ofSize: size, weight: bold ? .semibold : .regular), .foregroundColor: color ?? ink
        ])
    }

    static func save(_ data: Data, panel: NSSavePanel, allowed: () -> Bool) async throws -> Bool {
        guard await panel.begin() == .OK, let url = panel.url, allowed() else { return false }
        try writeApproved(data,to:url)
        return true
    }

    static func writeApproved(_ bytes: Data, to url: URL) throws {
        try bytes.write(to:url,options:.atomic)
    }

    static func rasterLogo(_ image: NSImage) -> NSImage? {
        // Repaint only pixels so the source file and its EXIF metadata never enter the PDF.
        guard image.size.width > 0, image.size.height > 0 else { return nil }
        let scale = min(1, 600 / image.size.width, 200 / image.size.height)
        let size = NSSize(width: max(1, image.size.width * scale), height: max(1, image.size.height * scale))
        let raster = NSImage(size: size)
        raster.lockFocus()
        image.draw(in: NSRect(origin: .zero, size: size))
        raster.unlockFocus()
        return raster
    }

    private func beginPage() {
        if page > 0 { finishPage() }
        page += 1
        context.beginPDFPage(nil)
        context.saveGState()
        context.translateBy(x: 0, y: 842)
        context.scaleBy(x: 1, y: -1)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        if let logo, logo.size.width > 0 && logo.size.height > 0 {
            let scale = min(126 / logo.size.width, 30 / logo.size.height)
            logo.draw(in: CGRect(x: 40,y: 26,width: logo.size.width * scale,height: logo.size.height * scale),
                      from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        } else { text("NetScanner", x: 40, y: 35, size: 13, bold: true) }
        let headingLines = lines(heading,width:300,size:10,bold:true)
        for (i,line) in headingLines.prefix(3).enumerated() {
            text(line,x:255,y:23+CGFloat(i)*12,size:10,bold:true)
        }
        fill(CGRect(x: 40, y: 64, width: width, height: 1.6), ink)
        y = 80
    }

    private func finishPage() {
        fill(CGRect(x: 40, y: 792, width: width, height: 1), pale)
        let footer = runningFooter ?? "NetScanner   /   " + heading
        for (i,line) in lines(footer,width:420,size:9).prefix(2).enumerated() {
            text(line,x:40,y:802+CGFloat(i)*11,size:9,color:gray)
        }
        let folio = totalPages.map { "\(page) / \($0)" } ?? String(page)
        text(folio,x:500,y:802,size:9,color:gray)
        NSGraphicsContext.restoreGraphicsState()
        context.restoreGState()
        context.endPDFPage()
    }

    // Wrap at extended grapheme boundaries, including long identifiers with no spaces.
    private func lines(_ s: String, width: CGFloat, size: CGFloat, bold: Bool = false) -> [String] {
        let attrs: [NSAttributedString.Key:Any] = [.font: NSFont.systemFont(ofSize: size, weight: bold ? .semibold : .regular)]
        var out: [String] = [], line = ""
        for ch in s {
            if ch.isNewline { out.append(line); line = ""; continue }
            let candidate = line + (ch == "\t" ? " " : String(ch))
            if (candidate as NSString).size(withAttributes: attrs).width > width && !line.isEmpty {
                if let split = line.lastIndex(where: { $0.isWhitespace }), split > line.startIndex {
                    out.append(String(line[..<split]))
                    line = String(line[line.index(after: split)...]) + String(ch)
                } else {
                    out.append(line)
                    line = String(ch)
                }
            } else { line = candidate }
        }
        out.append(line)
        return out
    }

    private func paragraph(_ s: String, size: CGFloat = 11, bold: Bool = false, color: NSColor? = nil) {
        guard !s.isEmpty else { return }
        let step = ceil(size * 1.6)
        for line in lines(s, width: width, size: size, bold: bold) {
            if y + step > bottom { beginPage() }
            text(line, x: 40, y: y, size: size, bold: bold, color: color)
            y += step
        }
        y += 5
    }

    private func table(_ headers: [String], _ rows: [[String]], weights: [CGFloat]) {
        let widths = weights.map { width * $0 / weights.reduce(0,+) }
        func cells(_ values: [String], header: Bool) -> [[String]] {
            zip(values, widths).map { lines($0, width: $1 - 12, size: 10, bold: header) }
        }
        func paint(_ values: [[String]], start: Int, count: Int, header: Bool) {
            let h = CGFloat(count) * 16 + 9
            if header { fill(CGRect(x: 40, y: y, width: width, height: h), pale) }
            var x: CGFloat = 40
            for (column, columnWidth) in zip(values, widths) {
                for (n, line) in column.dropFirst(start).prefix(count).enumerated() {
                    let color = line == ReportVerdict.pass.title ? green : line == ReportVerdict.fail.title ? accent : ink
                    text(line, x: x+6, y: y+4+CGFloat(n)*16, bold: header, color: color)
                }
                x += columnWidth
            }
            y += h
            fill(CGRect(x: 40, y: y-0.6, width: width, height: 0.6), pale)
        }
        let head = cells(headers, header: true)
        let height = head.map(\.count).max() ?? 1
        func heading() { paint(head, start: 0, count: height, header: true) }
        if y + CGFloat(height)*16 + 36 > bottom { beginPage() }
        heading()
        for row in rows {
            let values = cells(row, header: false)
            let total = values.map(\.count).max() ?? 1
            if y + CGFloat(total)*16 + 9 > bottom && y > 120 && total < 40 { beginPage(); heading() }
            var start = 0
            while start < total {
                let fit = Int((bottom - y - 9) / 16)
                if fit < 1 { beginPage(); heading(); continue }
                let n = min(total-start, fit)
                paint(values, start: start, count: n, header: false)
                start += n
            }
        }
        y += 12
    }

    private func draw(_ report: AcceptanceReport) {
        beginPage()
        paragraph(report.project, size: 21, bold: true)
        paragraph([report.site, report.date, report.engineer].filter { !$0.isEmpty }.joined(separator: "   /   "), color: gray)
        let totals = ReportVerdict.allCases.map { "\($0.title)  \(report.count($0))" }.joined(separator: "     ·     ")
        paragraph(report.revisionCaption, size: 11, color: gray)
        if let inspection = report.inspectionSummary {
            paragraph(inspection, size: 13, bold: true)
        }
        if report.inspectionSummary == nil || report.checks.count != report.inspectionCount {
            paragraph(totals, size: 14, bold: true)
        }
        paragraph(String(localized: "整體判定") + "　" + report.overall.title, size: 12, bold: true, color: report.overall == .pass ? green : accent)
        y += 6
        table([String(localized: "驗收項目"), String(localized: "來源與採樣時間"), String(localized: "結果"),
               String(localized: "驗收條件"), String(localized: "判定")],
              report.checks.map { [$0.title,$0.source,$0.measured,$0.condition,$0.verdict.title] }, weights: [14,30,17,25,14])
        for chart in report.timelines {
            if y + 148 > bottom { beginPage() }
            paragraph(ReportSection.quality.title, size: 14, bold: true)
            paragraph(chart.source, size: 10, color: gray)
            let r = chart.result
            for s in r.segments where s.band != .timeout {
                let pos = s.start.timeIntervalSince(r.range.start) / r.range.duration
                let fraction = s.end.timeIntervalSince(s.start) / r.range.duration
                let color: NSColor = switch s.band {
                case .timeout: accent
                case .reply: green
                case .unsampled: pale
                default: NSColor(s.band.tint)
                }
                fill(CGRect(x: 40 + width*pos, y: y, width: width*fraction, height: 15), color)
            }
            for s in r.segments where s.band == .timeout {
                let left = width * s.start.timeIntervalSince(r.range.start) / r.range.duration
                let length = width * s.end.timeIntervalSince(s.start) / r.range.duration
                fill(CGRect(x: 40 + min(width - 1, left), y: y, width: max(1, length), height: 15), accent)
            }
            y += 20
            paragraph(String(localized: "監測覆蓋率") + "  " + r.durationText + "    " +
                      String(localized: "逾時") + "  \(r.count - r.replies)", size: 10)
            var x: CGFloat = 40
            for band in QualityBand.allCases {
                let name = band.title
                let w = (name as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 10)]).width + 26
                if x + w > width + 40 { y += 16; x = 40 }
                let color: NSColor = band == .reply ? green : band == .timeout ? accent : band == .unsampled ? pale : NSColor(band.tint)
                fill(CGRect(x: x, y: y+2, width: 8, height: 8), color)
                text(name, x: x+12, y: y, size: 10, bold: false, color: gray)
                x += w
            }
            y += 23
        }
        if !report.note.isEmpty {
            if y + 55 > bottom { beginPage() }
            paragraph(String(localized: "工程備註"), size: 14, bold: true)
            paragraph(report.note)
        }
        for detail in report.tables {
            if y + 174 > bottom || detail.title == ReportSection.inventory.title { beginPage() }
            paragraph(detail.title, size: 15, bold: true)
            paragraph(detail.source, size: 10, color: gray)
            table(detail.headers, detail.rows, weights: detail.headers.count == 3 ? [23,38,39] : [25,30,25,20])
        }
        for attachment in report.attachments {
            guard let image = NSImage(data: attachment.jpeg), image.size.width > 0, image.size.height > 0 else { continue }
            let scale = min(width / image.size.width, 310 / image.size.height)
            let height = image.size.height * scale
            if y + height + 62 > bottom { beginPage() }
            paragraph(attachment.title, size: 13, bold: true)
            if y + height > bottom { beginPage() }
            image.draw(in: CGRect(x: 40, y: y, width: image.size.width * scale, height: height),
                       from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            y += height + 16
        }
    }
}

struct ReportPreview: NSViewRepresentable {
    let data: Data
    var startPage: Int? = nil
    func makeNSView(context: Context) -> PDFView {
        let view = PDFView()
        view.displayMode = .singlePageContinuous
        view.autoScales = true
        return view
    }
    func updateNSView(_ view: PDFView, context: Context) {
        guard context.coordinator.last != data else { return }
        context.coordinator.last = data
        let page = startPage ?? view.currentPage.flatMap { view.document?.index(for: $0) } ?? 0
        view.document = PDFDocument(data: data)
        if let next = view.document?.page(at: min(page, max(0,(view.document?.pageCount ?? 1) - 1))) { view.go(to: next) }
    }
    final class Coordinator { var last: Data? }
    func makeCoordinator() -> Coordinator { Coordinator() }
}

extension ReportPDF {
    /// Paginate with the actual fonts and image sizes before filling the table of contents.
    static func delivery(_ document: DeliveryDocument) throws -> Data {
        typealias Index = [DeliveryChapter:Int]
        func render(_ contents: Index, total: Int?) throws -> (Data,Index,Int) {
            let buffer = NSMutableData()
            var media = CGRect(x:0,y:0,width:595,height:842)
            guard let out = CGDataConsumer(data:buffer), let ctx = CGContext(consumer:out,mediaBox:&media,nil) else {
                throw CocoaError(.fileWriteUnknown)
            }
            let layout = document.layout
            let logo = layout.logo.flatMap { NSImage(data:$0) }.flatMap(ReportPDF.rasterLogo)
            let doc = ReportPDF(ctx,logo:logo)
            doc.totalPages = total
            let title = String(localized:"工程報告")
            doc.heading = layout.header.isEmpty ? title : layout.header
            doc.runningFooter = layout.footer.isEmpty ? "NetScanner  /  " + title : layout.footer
            doc.beginPage()
            doc.y = 214
            if !layout.brand.isEmpty { doc.paragraph(layout.brand,size:17,bold:true,color:doc.gray) }
            doc.paragraph(layout.title.isEmpty ? title : layout.title,size:26,bold:true)
            doc.y += 9
            doc.fill(CGRect(x:40,y:doc.y,width:515,height:3),doc.accent)
            doc.y += 23
            doc.paragraph(layout.audience.title,size:16,bold:true)
            doc.paragraph(document.date.formatted(date:.long,time:.omitted),size:13)
            doc.y = max(doc.y,660)
            doc.paragraph(String(localized:"設備以代號呈現。照片與品牌內容由交付人核對。"),color:doc.gray)
            doc.beginPage()
            doc.paragraph(String(localized:"目錄"),size:21,bold:true)
            doc.y += 14
            for (i,chapter) in document.chapters.enumerated() {
                doc.text(String(format:"%02d",i+1),x:40,y:doc.y,size:12,bold:true,color:doc.accent)
                doc.text(chapter.kind.title,x:95,y:doc.y,size:13,bold:true)
                doc.text(contents[chapter.kind].map(String.init) ?? "—",x:518,y:doc.y,size:12,bold:true)
                doc.y += 30
                doc.fill(CGRect(x:40,y:doc.y,width:515,height:0.8),doc.pale)
                doc.y += 15
            }
            var starts = Index()
            for (i,chapter) in document.chapters.enumerated() {
                doc.beginPage()
                starts[chapter.kind] = doc.page
                doc.paragraph(String(format:"%02d   ",i+1) + chapter.kind.title,size:19,bold:true)
                doc.y += 8
                for block in chapter.blocks {
                    switch block {
                    case .text(let line): doc.paragraph(line,size:12)
                    case .table(let head,let rows,let proportions): doc.table(head,rows,weights:proportions)
                    case .pictures(let pictures): doc.drawPictures(pictures)
                    case .elevation(let count,let items): doc.drawRack(count,items:items)
                    }
                }
            }
            doc.finishPage()
            ctx.closePDF()
            return (buffer as Data,starts,doc.page)
        }
        let (_,index,count) = try render([:],total:nil)
        let (data,actual,pages) = try render(index,total:count)
        guard actual == index, pages == count, PDFDocument(data:data)?.pageCount == count else {
            throw CocoaError(.fileWriteUnknown)
        }
        return data
    }

    private func drawPictures(_ photos: [DeliveryDocument.Picture]) {
        if y + 271 > bottom { beginPage() }
        let column: CGFloat = photos.count == 2 ? 250 : 515
        for (i,photo) in photos.enumerated() {
            let x = 40 + CGFloat(i)*(column+15)
            text(photo.label,x:x,y:y,size:11,bold:true)
            let frame = CGRect(x:x,y:y+25,width:column,height:213)
            fill(frame,pale)
            if let image = NSImage(data:photo.pixels), image.size.width > 0, image.size.height > 0 {
                let ratio = min(frame.width/image.size.width,frame.height/image.size.height)
                let w = image.size.width*ratio, h = image.size.height*ratio
                image.draw(in:CGRect(x:frame.midX-w/2,y:frame.midY-h/2,width:w,height:h),
                           from:.zero,operation:.copy,fraction:1,respectFlipped:true,hints:nil)
            }
        }
        y += 260
    }

    private func drawRack(_ count: Int,items: [DeliveryDocument.Position]) {
        let step = min(32,550/CGFloat(max(1,count)))
        let top = y
        for u in 1...count {
            let origin = top+CGFloat(count-u)*step
            text("U\(u)",x:40,y:origin,size:min(10,step*0.75),color:gray)
            fill(CGRect(x:82,y:origin,width:465,height:step-0.65),pale)
        }
        for item in items {
            let rowY = top+CGFloat(count-item.top)*step
            let height = CGFloat(item.top-item.bottom+1)*step-0.65
            fill(CGRect(x:82,y:rowY,width:465,height:height),ink)
            let size = min(11,step*0.74)
            text(item.label,x:92,y:rowY+(height-1.2*size)/2,size:size,bold:true,color:.white)
        }
        y = top+CGFloat(count)*step+14
        paragraph(String(localized:"機櫃圖依手動配置繪製，線材未經自動認證。"),color:gray)
    }
}
