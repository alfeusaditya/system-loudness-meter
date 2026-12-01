// Draws the Loudness Meter icon (own design): dark tile, segmented level bars, target line.
import AppKit
let S: CGFloat = 1024
let img = NSImage(size: NSSize(width: S, height: S)); img.lockFocus()
let ctx = NSGraphicsContext.current!.cgContext
let tile = CGRect(x: 100, y: 100, width: 824, height: 824)
ctx.addPath(CGPath(roundedRect: tile, cornerWidth: 185, cornerHeight: 185, transform: nil)); ctx.clip()
let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                   colors: [CGColor(red: 0.14, green: 0.15, blue: 0.18, alpha: 1), CGColor(red: 0.05, green: 0.05, blue: 0.07, alpha: 1)] as CFArray, locations: [0, 1])!
ctx.drawLinearGradient(g, start: CGPoint(x: 0, y: 924), end: CGPoint(x: 0, y: 100), options: [])
// three meters: M, S, I heights (fraction of 14 segments)
let levels = [11, 9, 10], segs = 14
let colW: CGFloat = 150, gap: CGFloat = 70, x0 = (S - (3 * colW + 2 * gap)) / 2
let segH: CGFloat = 34, segGap: CGFloat = 10, y0: CGFloat = 220
for (c, lit) in levels.enumerated() {
    for k in 0..<segs {
        let r = CGRect(x: x0 + CGFloat(c) * (colW + gap), y: y0 + CGFloat(k) * (segH + segGap), width: colW, height: segH)
        let on = k < lit
        let col: CGColor = k >= 12 ? CGColor(red: 1, green: 0.32, blue: 0.3, alpha: on ? 1 : 0.13)
                         : k >= 10 ? CGColor(red: 1, green: 0.78, blue: 0.25, alpha: on ? 1 : 0.13)
                         : CGColor(red: 0.25, green: 0.86, blue: 0.45, alpha: on ? 1 : 0.13)
        if on { ctx.setShadow(offset: .zero, blur: 18, color: col) } else { ctx.setShadow(offset: .zero, blur: 0, color: nil) }
        ctx.addPath(CGPath(roundedRect: r, cornerWidth: 8, cornerHeight: 8, transform: nil)); ctx.setFillColor(col); ctx.fillPath()
    }
}
// target line across the meters
ctx.setShadow(offset: .zero, blur: 0, color: nil)
let ty = y0 + 9.5 * (segH + segGap) - segGap / 2
ctx.setStrokeColor(CGColor(gray: 0.95, alpha: 0.9)); ctx.setLineWidth(10); ctx.setLineDash(phase: 0, lengths: [30, 20])
ctx.move(to: CGPoint(x: x0 - 40, y: ty)); ctx.addLine(to: CGPoint(x: S - x0 + 40, y: ty)); ctx.strokePath()
img.unlockFocus()
try! NSBitmapImageRep(data: img.tiffRepresentation!)!.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
