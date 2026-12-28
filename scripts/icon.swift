// Draws the app icon: a thread that has gone slack, and its needle. Run: swift scripts/icon.swift <folder>.iconset
import AppKit
let out = URL(fileURLWithPath: CommandLine.arguments[1])
try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
func color(_ hex: Int) -> CGColor { CGColor(red: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: 1) }
for (points, scale) in [16, 32, 128, 256, 512].flatMap({ p in [1, 2].map { (p, $0) } }) {
    let n = points * scale
    let g = CGContext(data: nil, width: n, height: n, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    g.scaleBy(x: CGFloat(n) / 1024, y: CGFloat(n) / 1024)
    g.addPath(CGPath(roundedRect: CGRect(x: 100, y: 100, width: 824, height: 824), cornerWidth: 185, cornerHeight: 185, transform: nil)); g.clip()
    g.setFillColor(color(0xEFE9DC)); g.fill(CGRect(x: 0, y: 0, width: 1024, height: 1024))
    g.setLineCap(.round)
    g.setStrokeColor(color(0xE9A02C)); g.setLineWidth(84); g.move(to: CGPoint(x: 60, y: 660)); g.addLine(to: CGPoint(x: 330, y: 660)); g.strokePath()
    g.setStrokeColor(color(0xE4572E)); g.setLineWidth(64); g.move(to: CGPoint(x: 330, y: 660)); g.addCurve(to: CGPoint(x: 730, y: 660), control1: CGPoint(x: 420, y: 230), control2: CGPoint(x: 640, y: 230)); g.strokePath()
    g.setFillColor(color(0xFFFFFF)); g.setStrokeColor(color(0x211C17)); g.setLineWidth(26)
    g.addEllipse(in: CGRect(x: 255, y: 585, width: 150, height: 150)); g.drawPath(using: .fillStroke)
    g.setFillColor(color(0x211C17)); for x in [306, 354] { g.fillEllipse(in: CGRect(x: x - 13, y: 647, width: 26, height: 26)) }
    g.translateBy(x: 730, y: 668); g.rotate(by: -1.15); g.setFillColor(color(0x211C17))
    g.move(to: CGPoint(x: -50, y: 0)); g.addQuadCurve(to: CGPoint(x: 60, y: 36), control: CGPoint(x: -30, y: 42)); g.addLine(to: CGPoint(x: 430, y: 0)); g.addLine(to: CGPoint(x: 60, y: -36)); g.addQuadCurve(to: CGPoint(x: -50, y: 0), control: CGPoint(x: -30, y: -42)); g.fillPath()
    let image = NSBitmapImageRep(cgImage: g.makeImage()!)
    try image.representation(using: .png, properties: [:])!.write(to: out.appendingPathComponent("icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"))
}
