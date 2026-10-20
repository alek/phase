// Renders the Phase app icon (phosphor waveform on an anodized graphite tile) into an .iconset.
import AppKit

let out = CommandLine.arguments[1]
try? FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)

func render(_ px: Int) -> Data {
    let s = CGFloat(px)
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let ctx = NSGraphicsContext.current!.cgContext

    let inset = s * 0.1
    let tile = CGRect(x: inset, y: inset, width: s - inset * 2, height: s - inset * 2)
    let path = CGPath(roundedRect: tile, cornerWidth: tile.width * 0.225, cornerHeight: tile.width * 0.225, transform: nil)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -s * 0.01), blur: s * 0.03, color: NSColor.black.withAlphaComponent(0.5).cgColor)
    ctx.addPath(path)
    ctx.setFillColor(NSColor(red: 0.106, green: 0.125, blue: 0.153, alpha: 1).cgColor)
    ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(path); ctx.clip()
    let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                          colors: [NSColor(red: 0.18, green: 0.21, blue: 0.25, alpha: 1).cgColor,
                                   NSColor(red: 0.09, green: 0.11, blue: 0.13, alpha: 1).cgColor] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(grad, start: CGPoint(x: 0, y: tile.maxY), end: CGPoint(x: 0, y: tile.minY), options: [])

    // LCD well
    let well = tile.insetBy(dx: tile.width * 0.12, dy: tile.height * 0.24)
    ctx.addPath(CGPath(roundedRect: well, cornerWidth: well.height * 0.14, cornerHeight: well.height * 0.14, transform: nil))
    ctx.setFillColor(NSColor(red: 0.07, green: 0.055, blue: 0.03, alpha: 1).cgColor)
    ctx.fillPath()

    // Two waves slightly out of phase
    let amber = NSColor(red: 1, green: 0.71, blue: 0.28, alpha: 1)
    for (phase, alpha, width) in [(0.9, 0.35, 0.018), (0.0, 1.0, 0.03)] {
        let wave = CGMutablePath()
        let steps = 200
        for i in 0...steps {
            let t = CGFloat(i) / CGFloat(steps)
            let x = well.minX + well.width * 0.08 + well.width * 0.84 * t
            let env = sin(t * .pi)
            let y = well.midY + well.height * 0.32 * env * sin(t * .pi * 4 + CGFloat(phase))
            i == 0 ? wave.move(to: CGPoint(x: x, y: y)) : wave.addLine(to: CGPoint(x: x, y: y))
        }
        ctx.saveGState()
        ctx.setShadow(offset: .zero, blur: s * 0.025, color: amber.withAlphaComponent(0.8 * alpha).cgColor)
        ctx.addPath(wave)
        ctx.setStrokeColor(amber.withAlphaComponent(alpha).cgColor)
        ctx.setLineWidth(s * CGFloat(width))
        ctx.setLineCap(.round)
        ctx.strokePath()
        ctx.restoreGState()
    }
    ctx.restoreGState()
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

for size in [16, 32, 128, 256, 512] {
    try! render(size).write(to: URL(fileURLWithPath: "\(out)/icon_\(size)x\(size).png"))
    try! render(size * 2).write(to: URL(fileURLWithPath: "\(out)/icon_\(size)x\(size)@2x.png"))
}
