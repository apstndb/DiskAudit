// Build-time only. Produce the icon at each native resolution.
import AppKit

let output = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
for points in [16, 32, 128, 256, 512] {
    for density in 1...2 {
        let pixels = points * density
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        let ctx = NSGraphicsContext(bitmapImageRep: bitmap)!
        NSGraphicsContext.current = ctx
        let scale = CGFloat(pixels) / 1024
        ctx.cgContext.scaleBy(x: scale, y: scale)
        let frame = NSRect(x: 93, y: 93, width: 838, height: 838)
        let plate = NSBezierPath(roundedRect: frame, xRadius: 192, yRadius: 192)
        let deep = NSColor(srgbRed: 0.025, green: 0.095, blue: 0.20, alpha: 1)
        let top = NSColor(srgbRed: 0.055, green: 0.33, blue: 0.46, alpha: 1)
        NSGradient(starting: deep, ending: top)!.draw(in: plate, angle: 75)
        let center = NSPoint(x: 512, y: 512)
        func arc(_ start: CGFloat, _ end: CGFloat, _ color: NSColor) {
            let path = NSBezierPath()
            path.lineWidth = 112
            path.appendArc(withCenter: center, radius: 258, startAngle: start, endAngle: end)
            color.setStroke()
            path.stroke()
        }
        arc(94, 295, NSColor(srgbRed: 0.23, green: 0.91, blue: 0.79, alpha: 1))
        arc(303, 370, NSColor(srgbRed: 0.45, green: 0.76, blue: 1, alpha: 1))
        arc(18, 86, NSColor.white.withAlphaComponent(0.33))
        let hub = NSBezierPath(ovalIn: NSRect(x: 431, y: 431, width: 162, height: 162))
        NSColor.white.setStroke()
        hub.lineWidth = 47
        hub.stroke()
        NSGraphicsContext.restoreGraphicsState()
        let name = "icon_\(points)x\(points)" + (density == 2 ? "@2x" : "") + ".png"
        try bitmap.representation(using: .png, properties: [:])!.write(to: output.appendingPathComponent(name))
    }
}
