import AppKit

// A storage meter with the same colors as the overview.
for base in [16, 32, 128, 256, 512] {
    for factor in [1, 2] {
        let pixels = base * factor
        let image = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
                                     bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                     isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0,
                                     bitsPerPixel: 0)!
        let context = NSGraphicsContext(bitmapImageRep: image)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        let scale = CGFloat(pixels) / 512
        context.cgContext.scaleBy(x: scale, y: scale)
        let panel = NSBezierPath(roundedRect: NSRect(x: 42, y: 42, width: 428, height: 428),
                                 xRadius: 99, yRadius: 99)
        NSGradient(starting: NSColor(srgbRed: 0.06, green: 0.16, blue: 0.30, alpha: 1),
                   ending: NSColor(srgbRed: 0.00, green: 0.45, blue: 0.48, alpha: 1))!.draw(in: panel, angle: 55)
        for (start, end, color) in [(90.0, 310.0, NSColor(srgbRed: 0.38, green: 0.99, blue: 0.8, alpha: 1)),
                                    (326, 384, NSColor.cyan), (400, 434, NSColor.white.withAlphaComponent(0.4))] {
            let ring = NSBezierPath()
            ring.appendArc(withCenter: NSPoint(x: 256, y: 256), radius: 140,
                           startAngle: start, endAngle: end)
            ring.lineWidth = 46
            color.setStroke()
            ring.stroke()
        }
        NSColor.white.setFill()
        for (x, height) in [(191, 62), (240, 98), (289, 134)] {
            NSBezierPath(roundedRect: NSRect(x: x, y: 199, width: 32, height: height),
                         xRadius: 9, yRadius: 9).fill()
        }
        NSGraphicsContext.restoreGraphicsState()
        let name = "icon_\(base)x\(base)" + (factor == 2 ? "@2x" : "") + ".png"
        try image.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "dist/AppIcon.iconset/" + name))
    }
}
