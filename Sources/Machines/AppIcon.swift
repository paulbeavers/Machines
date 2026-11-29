import AppKit

/// The app icon: a server rack on a blue tile, drawn at build time (`--render-icon`).
@MainActor
enum AppIcon {
    static func render(to path: String) {
        let s: CGFloat = 1024
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(s), pixelsHigh: Int(s), bitsPerSample: 8,
                                   samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                   bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)

        // The tile, with a soft drop shadow (macOS icon grid: 824 pt inside 1024).
        let tile = CGRect(x: 100, y: 100, width: 824, height: 824)
        let card = NSBezierPath(roundedRect: tile, xRadius: 185, yRadius: 185)
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.3)
        shadow.shadowBlurRadius = 24
        shadow.shadowOffset = NSSize(width: 0, height: -10)
        shadow.set()
        NSColor(srgbRed: 0.10, green: 0.28, blue: 0.72, alpha: 1).setFill()
        card.fill()
        NSGraphicsContext.restoreGraphicsState()
        NSGradient(colors: [NSColor(srgbRed: 0.20, green: 0.52, blue: 0.98, alpha: 1),
                            NSColor(srgbRed: 0.10, green: 0.26, blue: 0.70, alpha: 1)])?.draw(in: card, angle: -90)

        // Three server units with status lights.
        let unitW: CGFloat = 560, unitH: CGFloat = 150, gap: CGFloat = 44
        let x0 = (s - unitW) / 2
        let y0 = (s - (unitH * 3 + gap * 2)) / 2
        for k in 0..<3 {
            let unit = CGRect(x: x0, y: y0 + CGFloat(k) * (unitH + gap), width: unitW, height: unitH)
            let body = NSBezierPath(roundedRect: unit, xRadius: 34, yRadius: 34)
            NSGradient(colors: [NSColor(white: 1, alpha: 0.98), NSColor(white: 0.88, alpha: 0.98)])?.draw(in: body, angle: -90)
            // Vent slots.
            NSColor(srgbRed: 0.10, green: 0.26, blue: 0.62, alpha: 0.35).setFill()
            for v in 0..<4 {
                let slot = CGRect(x: unit.minX + 56 + CGFloat(v) * 46, y: unit.midY - 36, width: 20, height: 72)
                NSBezierPath(roundedRect: slot, xRadius: 10, yRadius: 10).fill()
            }
            // Lights: green (running) and blue.
            let green = NSColor(srgbRed: 0.20, green: 0.80, blue: 0.40, alpha: 1)
            let blue = NSColor(srgbRed: 0.20, green: 0.52, blue: 0.98, alpha: 1)
            for (i, color) in [k == 1 ? blue : green, blue].enumerated() {
                color.setFill()
                NSBezierPath(ovalIn: CGRect(x: unit.maxX - 120 + CGFloat(i) * 52, y: unit.midY - 18, width: 36, height: 36)).fill()
            }
        }
        NSGraphicsContext.restoreGraphicsState()
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }
}
