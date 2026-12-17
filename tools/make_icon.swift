// Generates the 1024x1024 app icon (run: swift tools/make_icon.swift <out.png>).
import AppKit

let size = 1024.0
let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "AppIcon.png"
let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size), pixelsHigh: Int(size),
                           bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                           colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
let ctx = NSGraphicsContext.current!.cgContext

// background: deep blue -> teal
let colors = [NSColor(calibratedRed: 0.05, green: 0.10, blue: 0.30, alpha: 1).cgColor,
              NSColor(calibratedRed: 0.00, green: 0.55, blue: 0.70, alpha: 1).cgColor] as CFArray
let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 1])!
ctx.drawLinearGradient(grad, start: CGPoint(x: 0, y: size), end: CGPoint(x: size, y: 0), options: [])

// phone (small, left) -> tablet (large, right), with "waves" between them
func rounded(_ r: CGRect, _ radius: CGFloat, fill: NSColor, stroke: NSColor? = nil, width: CGFloat = 0) {
    let p = NSBezierPath(roundedRect: r, xRadius: radius, yRadius: radius)
    fill.setFill(); p.fill()
    if let stroke { stroke.setStroke(); p.lineWidth = width; p.stroke() }
}
let white = NSColor.white
rounded(CGRect(x: 360, y: 250, width: 520, height: 600), 56, fill: NSColor.white.withAlphaComponent(0.18), stroke: white, width: 34)
rounded(CGRect(x: 150, y: 330, width: 230, height: 420), 44, fill: NSColor(calibratedRed: 0.05, green: 0.12, blue: 0.32, alpha: 1), stroke: white, width: 28)
white.setStroke()
for (i, r) in [90.0, 150.0, 210.0].enumerated() {
    let arc = NSBezierPath()
    arc.appendArc(withCenter: CGPoint(x: 360, y: 540), radius: r, startAngle: -32, endAngle: 32)
    arc.lineWidth = 26 - CGFloat(i) * 4
    arc.lineCapStyle = .round
    white.withAlphaComponent(1.0 - Double(i) * 0.25).setStroke()
    arc.stroke()
}
NSGraphicsContext.restoreGraphicsState()
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
print("wrote \(out)")
