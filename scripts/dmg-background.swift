// 產生 DMG 視窗背景：左邊放 App、右邊放「應用程式」捷徑，中間畫箭頭，下方一行說明。
// 用法：swift scripts/dmg-background.swift <輸出.png> <倍率 1|2>
// 版面和 build-app.sh 裡的圖示位置一致：視窗 600×380，App 在 (150, 170)、捷徑在 (450, 170)。
import AppKit

let args = CommandLine.arguments
guard args.count == 3, let scale = Double(args[2]) else {
    FileHandle.standardError.write("用法：swift dmg-background.swift <輸出.png> <倍率>\n".data(using: .utf8)!)
    exit(1)
}
let size = NSSize(width: 600, height: 380)
let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale), pixelsHigh: Int(size.height * scale),
                           bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                           colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
rep.size = size   // 以點為單位作畫，倍率由像素數決定

NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)

// 背景：很淡的藍綠漸層（和 App 圖示同色系），深色模式的 Finder 也看得清楚
NSGradient(starting: NSColor(calibratedRed: 0.96, green: 0.98, blue: 0.99, alpha: 1),
           ending: NSColor(calibratedRed: 0.88, green: 0.94, blue: 0.97, alpha: 1))!
    .draw(in: NSRect(origin: .zero, size: size), angle: -90)

// 箭頭：從 App 右側指向捷徑左側（Finder 座標原點在左上，這裡原點在左下，所以 y = 380 - 170）
let y: CGFloat = size.height - 170
let accent = NSColor(calibratedRed: 0.13, green: 0.55, blue: 0.72, alpha: 1)
accent.setStroke()
accent.setFill()
let shaft = NSBezierPath()
shaft.move(to: NSPoint(x: 225, y: y))
shaft.line(to: NSPoint(x: 360, y: y))
shaft.lineWidth = 6
shaft.lineCapStyle = .round
let dash: [CGFloat] = [2, 14]
shaft.setLineDash(dash, count: 2, phase: 0)
shaft.stroke()
let head = NSBezierPath()
head.move(to: NSPoint(x: 382, y: y))
head.line(to: NSPoint(x: 356, y: y + 16))
head.line(to: NSPoint(x: 356, y: y - 16))
head.close()
head.fill()

// 說明文字
func draw(_ text: String, y: CGFloat, size fontSize: CGFloat, color: NSColor, weight: NSFont.Weight) {
    let style = NSMutableParagraphStyle()
    style.alignment = .center
    let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: fontSize, weight: weight),
                                                .foregroundColor: color, .paragraphStyle: style]
    NSAttributedString(string: text, attributes: attrs).draw(in: NSRect(x: 0, y: y, width: size.width, height: fontSize * 1.6))
}
draw("把 NetScanner 拖到「應用程式」即可安裝", y: 74, size: 17, color: NSColor(white: 0.2, alpha: 1), weight: .semibold)
draw("Drag NetScanner to Applications to install", y: 50, size: 12, color: NSColor(white: 0.42, alpha: 1), weight: .regular)

NSGraphicsContext.restoreGraphicsState()
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: args[1]))
