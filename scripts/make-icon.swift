// Renders the Phase app icon (warm-white case, one scaled dial, slit display, orange signal lamp) into an .iconset.
// Usage: swift scripts/make-icon.swift <out.iconset> [preview.png]
import AppKit

let out = CommandLine.arguments[1]
try? FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)

func rgb(_ hex: UInt32) -> CGColor {
    CGColor(red: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
}

let shell = rgb(0xF2F1EE), ink = rgb(0x1C1C1B), orange = rgb(0xF2550A), knob = rgb(0xFBFBF9), rule = rgb(0xCFCEC8)

func render(_ px: Int) -> Data {
    let s = CGFloat(px)
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let ctx = NSGraphicsContext.current!.cgContext

    // Tile on the macOS icon grid (824/1024).
    let inset = s * 0.0977
    let tile = CGRect(x: inset, y: inset, width: s - inset * 2, height: s - inset * 2)
    let w = tile.width
    let path = CGPath(roundedRect: tile, cornerWidth: w * 0.225, cornerHeight: w * 0.225, transform: nil)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -s * 0.008), blur: s * 0.02, color: CGColor(gray: 0, alpha: 0.3))
    ctx.addPath(path)
    ctx.setFillColor(shell)
    ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(path); ctx.clip()
    let line = max(1, w * 0.012)

    // Slit display across the lower third with a thin white sine.
    let slit = CGRect(x: tile.minX + w * 0.14, y: tile.minY + w * 0.14, width: w * 0.72, height: w * 0.2)
    ctx.addPath(CGPath(roundedRect: slit, cornerWidth: w * 0.012, cornerHeight: w * 0.012, transform: nil))
    ctx.setFillColor(ink)
    ctx.fillPath()
    let wave = CGMutablePath()
    for i in 0...240 {
        let t = CGFloat(i) / 240
        let x = slit.minX + slit.width * (0.1 + 0.8 * t)
        let y = slit.midY + slit.height * 0.26 * sin(t * .pi * 4)
        i == 0 ? wave.move(to: CGPoint(x: x, y: y)) : wave.addLine(to: CGPoint(x: x, y: y))
    }
    ctx.addPath(wave)
    ctx.setStrokeColor(CGColor(gray: 0.95, alpha: 1))
    ctx.setLineWidth(max(1, w * 0.016))
    ctx.setLineCap(.round)
    ctx.strokePath()

    // One dial with a 270° tick scale.
    let c = CGPoint(x: tile.minX + w * 0.5, y: tile.minY + w * 0.62)
    let r = w * 0.17
    if px >= 64 {
        for i in 0...10 {
            let a = (-135 + CGFloat(i) * 27) * .pi / 180
            let major = i % 5 == 0
            let r1 = r * (major ? 1.2 : 1.26), r2 = r * 1.4
            ctx.move(to: CGPoint(x: c.x + sin(a) * r1, y: c.y + cos(a) * r1))
            ctx.addLine(to: CGPoint(x: c.x + sin(a) * r2, y: c.y + cos(a) * r2))
        }
        ctx.setStrokeColor(ink)
        ctx.setLineWidth(line)
        ctx.setLineCap(.butt)
        ctx.strokePath()
    }
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -w * 0.012), blur: w * 0.02, color: CGColor(gray: 0, alpha: 0.18))
    ctx.setFillColor(knob)
    ctx.fillEllipse(in: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2))
    ctx.restoreGState()
    ctx.setStrokeColor(rule)
    ctx.setLineWidth(max(0.5, w * 0.006))
    ctx.strokeEllipse(in: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2))
    let a = -45 * CGFloat.pi / 180
    ctx.move(to: CGPoint(x: c.x + sin(a) * r * 0.25, y: c.y + cos(a) * r * 0.25))
    ctx.addLine(to: CGPoint(x: c.x + sin(a) * r * 0.85, y: c.y + cos(a) * r * 0.85))
    ctx.setStrokeColor(orange)
    ctx.setLineWidth(max(1, w * 0.022))
    ctx.strokePath()

    // Signal lamp.
    let lamp = w * 0.035
    ctx.setFillColor(orange)
    ctx.fill(CGRect(x: tile.minX + w * 0.8 - lamp / 2, y: tile.minY + w * 0.82 - lamp / 2, width: lamp, height: lamp))
    ctx.restoreGState()

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

for size in [16, 32, 128, 256, 512] {
    try! render(size).write(to: URL(fileURLWithPath: "\(out)/icon_\(size)x\(size).png"))
    try! render(size * 2).write(to: URL(fileURLWithPath: "\(out)/icon_\(size)x\(size)@2x.png"))
}
if CommandLine.arguments.count > 2 {
    try! render(1024).write(to: URL(fileURLWithPath: CommandLine.arguments[2]))
}
