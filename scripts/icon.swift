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
        let center = CGPoint(x: 50, y: 50)
        NSColor.white.set()
        for rotation: CGFloat in [0, 180] {
            let arc = NSBezierPath()
            arc.appendArc(withCenter: center, radius: 28, startAngle: rotation + 17, endAngle: rotation + 163)
            arc.lineCapStyle = .round
            arc.lineWidth = 5.5
            arc.stroke()
        }
        let pulse = NSBezierPath()
        pulse.move(to: CGPoint(x: 18, y: 50))
        pulse.line(to: CGPoint(x: 35, y: 50))
        pulse.line(to: CGPoint(x: 41, y: 57))
        pulse.line(to: CGPoint(x: 48, y: 35))
        pulse.line(to: CGPoint(x: 56, y: 65))
        pulse.line(to: CGPoint(x: 63, y: 50))
        pulse.line(to: CGPoint(x: 82, y: 50))
        pulse.lineJoinStyle = .round
        pulse.lineCapStyle = .round
        pulse.lineWidth = 5
        pulse.stroke()
        NSGraphicsContext.restoreGraphicsState()
        let suffix = scale == 1 ? "" : "@2x"
        let path = output.appendingPathComponent("icon_\(size)x\(size)\(suffix).png")
        try image.representation(using: .png, properties: [:])!.write(to: path)
    }
}
