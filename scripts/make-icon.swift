// Renders the Phase app icon (flat: aluminum tile, orange encoder, ink waveform) into an .iconset.
// Usage: swift scripts/make-icon.swift <out.iconset> [preview.png]
import AppKit

let out = CommandLine.arguments[1]
try? FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)

func rgb(_ hex: UInt32) -> CGColor {
    CGColor(red: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
}

let aluminum = rgb(0xE4E4E0), ink = rgb(0x1A1A1A), orange = rgb(0xFF6A13)
let blue = rgb(0x2F6BFF), green = rgb(0x1DB46A), grey = rgb(0xB9B9B4)

func render(_ px: Int) -> Data {
    let s = CGFloat(px)
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let ctx = NSGraphicsContext.current!.cgContext

    // Tile on the macOS icon grid (824/1024), no gradients or gloss.
    let inset = s * 0.0977
    let tile = CGRect(x: inset, y: inset, width: s - inset * 2, height: s - inset * 2)
    let w = tile.width
    let path = CGPath(roundedRect: tile, cornerWidth: w * 0.225, cornerHeight: w * 0.225, transform: nil)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -s * 0.008), blur: s * 0.02, color: CGColor(gray: 0, alpha: 0.28))
    ctx.addPath(path)
    ctx.setFillColor(aluminum)
    ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(path); ctx.clip()

    // Ink display strip along the bottom with a single white sine.
    let strip = CGRect(x: tile.minX, y: tile.minY, width: w, height: w * 0.36)
    ctx.setFillColor(ink)
    ctx.fill(strip)
    let wave = CGMutablePath()
    let steps = 240
    for i in 0...steps {
        let t = CGFloat(i) / CGFloat(steps)
        let x = strip.minX + w * 0.14 + w * 0.72 * t
        let y = strip.midY + strip.height * 0.26 * sin(t * .pi * 4)
        i == 0 ? wave.move(to: CGPoint(x: x, y: y)) : wave.addLine(to: CGPoint(x: x, y: y))
    }
    ctx.addPath(wave)
    ctx.setStrokeColor(CGColor(gray: 1, alpha: 1))
    ctx.setLineWidth(max(1, w * 0.035))
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)
    ctx.strokePath()

    // Big orange encoder with an ink pointer.
    let r = w * 0.2
    let c = CGPoint(x: tile.minX + w * 0.34, y: tile.minY + w * 0.66)
    ctx.setFillColor(orange)
    ctx.fillEllipse(in: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2))
    let a = CGFloat.pi * 0.25 + .pi / 2 // pointing up-left, like a dial at ~10 o'clock
    ctx.setStrokeColor(ink)
    ctx.setLineWidth(max(1, w * 0.04))
    ctx.move(to: CGPoint(x: c.x + cos(a) * r * 0.2, y: c.y + sin(a) * r * 0.2))
    ctx.addLine(to: CGPoint(x: c.x + cos(a) * r * 0.78, y: c.y + sin(a) * r * 0.78))
    ctx.strokePath()

    // Three small encoders stacked on the right: blue, green, grey.
    let sr = w * 0.062
    for (i, col) in [blue, green, grey].enumerated() {
        let p = CGPoint(x: tile.minX + w * 0.76, y: tile.minY + w * 0.84 - CGFloat(i) * w * 0.18)
        ctx.setFillColor(col)
        ctx.fillEllipse(in: CGRect(x: p.x - sr, y: p.y - sr, width: sr * 2, height: sr * 2))
    }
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
