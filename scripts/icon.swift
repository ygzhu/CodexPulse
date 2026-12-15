import AppKit

let output = URL(fileURLWithPath: CommandLine.arguments[1])
for size in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let pixels = size * scale
        let image = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
                                     bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                     colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: image)
        let transform = NSAffineTransform()
        transform.scale(by: CGFloat(pixels) / 100)
        transform.concat()
        let tile = NSBezierPath(roundedRect: CGRect(x: 7, y: 7, width: 86, height: 86), xRadius: 20, yRadius: 20)
        NSGradient(starting: NSColor(srgbRed: 0.22, green: 0.64, blue: 1, alpha: 1),
                   ending: NSColor(srgbRed: 0.07, green: 0.24, blue: 0.87, alpha: 1))!.draw(in: tile, angle: -75)
        let dial = NSBezierPath()
        dial.appendArc(withCenter: CGPoint(x: 50, y: 46), radius: 26, startAngle: -28, endAngle: 208)
        dial.move(to: CGPoint(x: 50, y: 46))
        dial.line(to: CGPoint(x: 63, y: 59))
        dial.lineCapStyle = .round
        dial.lineWidth = 6.5
        NSColor.white.set()
        dial.stroke()
        NSBezierPath(ovalIn: CGRect(x: 44, y: 40, width: 12, height: 12)).fill()
        NSGraphicsContext.restoreGraphicsState()
        let suffix = scale == 1 ? "" : "@2x"
        let path = output.appendingPathComponent("icon_\(size)x\(size)\(suffix).png")
        try image.representation(using: .png, properties: [:])!.write(to: path)
    }
}
