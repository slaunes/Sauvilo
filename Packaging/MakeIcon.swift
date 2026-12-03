import AppKit

let iconset = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
for size in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let pixels = size * scale
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
                                      bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                      colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        let full = CGFloat(pixels)
        let frame = NSRect(x: full * 0.10, y: full * 0.10, width: full * 0.80, height: full * 0.80)
        let shape = NSBezierPath(roundedRect: frame, xRadius: full * 0.18, yRadius: full * 0.18)
        let light = NSColor(srgbRed: 0.94, green: 0.97, blue: 1, alpha: 1)
        let base = NSColor(srgbRed: 0.76, green: 0.85, blue: 0.95, alpha: 1)
        NSGradient(starting: light, ending: base)?.draw(in: shape, angle: -55)
        NSColor.white.withAlphaComponent(0.68).setStroke()
        shape.lineWidth = max(1, full / 144)
        shape.stroke()
        let tint = NSColor(srgbRed: 0.12, green: 0.34, blue: 0.62, alpha: 1)
        if let symbol = NSImage(systemSymbolName: "externaldrive.badge.timemachine",
                                accessibilityDescription: nil)?.withSymbolConfiguration(
            NSImage.SymbolConfiguration(pointSize: full * 0.48, weight: .medium)
                .applying(NSImage.SymbolConfiguration(paletteColors: [tint]))) {
            let size = symbol.size
            symbol.draw(in: NSRect(x: (full - size.width) / 2, y: (full - size.height) / 2,
                                   width: size.width, height: size.height))
        }
        NSGraphicsContext.restoreGraphicsState()
        let suffix = scale == 1 ? "" : "@2x"
        let output = iconset.appendingPathComponent("icon_\(size)x\(size)\(suffix).png")
        try bitmap.representation(using: .png, properties: [:])!.write(to: output)
    }
}
