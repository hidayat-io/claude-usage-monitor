import Cocoa
// Render ikon 1024x1024: kotak rounded gelap + gauge cincin hijau (75%).
let S: CGFloat = 1024
let img = NSImage(size: NSSize(width: S, height: S))
img.lockFocus()
let rect = NSRect(x: 40, y: 40, width: S - 80, height: S - 80)
let bg = NSBezierPath(roundedRect: rect, xRadius: 220, yRadius: 220)
NSGradient(starting: NSColor(red: 0.16, green: 0.17, blue: 0.24, alpha: 1),
           ending: NSColor(red: 0.07, green: 0.07, blue: 0.11, alpha: 1))!.draw(in: bg, angle: -90)
let c = NSPoint(x: S / 2, y: S / 2), r: CGFloat = 270
func arc(_ from: CGFloat, _ to: CGFloat, _ color: NSColor) {
    let p = NSBezierPath()
    p.appendArc(withCenter: c, radius: r, startAngle: from, endAngle: to, clockwise: true)
    p.lineWidth = 96; p.lineCapStyle = .round; color.setStroke(); p.stroke()
}
arc(90, 90 - 359, NSColor(white: 1, alpha: 0.14))                       // track
arc(90, 90 - 270, NSColor(red: 0.30, green: 0.82, blue: 0.50, alpha: 1)) // 75%
img.unlockFocus()
let rep = NSBitmapImageRep(data: img.tiffRepresentation!)!
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
