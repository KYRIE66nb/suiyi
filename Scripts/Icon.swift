import AppKit

let folder = URL(fileURLWithPath: CommandLine.arguments[1])
for points in [16, 32, 128, 256, 512] {
    for multiplier in [1, 2] {
        let pixels = points * multiplier
        let image = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        let context = NSGraphicsContext(bitmapImageRep: image)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        let scale = CGFloat(pixels) / 1024
        context.cgContext.scaleBy(x: scale, y: scale)
        let tile = NSBezierPath(roundedRect: NSRect(x: 92, y: 92, width: 840, height: 840), xRadius: 195, yRadius: 195)
        let gradient = NSGradient(
            starting: NSColor(red: 0.06, green: 0.62, blue: 0.53, alpha: 1),
            ending: NSColor(red: 0.01, green: 0.24, blue: 0.28, alpha: 1))!
        gradient.draw(in: tile, angle: -70)
        func bubble(_ r: NSRect, color: NSColor, left: Bool, glyph: String, font: CGFloat) {
            color.setFill()
            let path = NSBezierPath(roundedRect: r, xRadius: 82, yRadius: 82)
            let x = left ? r.minX + 74 : r.maxX - 74
            path.move(to: CGPoint(x: x, y: r.minY + 9))
            path.line(to: CGPoint(x: x, y: r.minY - 56))
            path.line(to: CGPoint(x: x + (left ? 104 : -104), y: r.minY + 15))
            path.close()
            path.fill()
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: font, weight: .semibold),
                .foregroundColor: NSColor(red: 0, green: 0.32, blue: 0.32, alpha: 1),
            ]
            let size = glyph.size(withAttributes: attrs)
            glyph.draw(at: NSPoint(x: r.midX - size.width / 2, y: r.midY - size.height / 2), withAttributes: attrs)
        }
        bubble(NSRect(x: 195, y: 463, width: 383, height: 313), color: .white, left: true, glyph: "A", font: 232)
        bubble(
            NSRect(x: 449, y: 276, width: 380, height: 310),
            color: NSColor(red: 0.70, green: 0.96, blue: 0.84, alpha: 1),
            left: false, glyph: "文", font: 196)
        NSGraphicsContext.restoreGraphicsState()
        let suffix = multiplier == 1 ? "" : "@2x"
        try image.representation(using: .png, properties: [:])!.write(
            to: folder.appendingPathComponent("icon_\(points)x\(points)\(suffix).png"))
    }
}
