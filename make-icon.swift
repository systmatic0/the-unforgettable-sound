// Renders the app icon: the alien (web/alien.svg) in black on a white macOS
// rounded square. Usage: swift icon.swift <alien.svg> <out.iconset>
import AppKit

let args = CommandLine.arguments
let svgURL = URL(fileURLWithPath: args[1]), out = URL(fileURLWithPath: args[2])
guard let alien = NSImage(contentsOf: svgURL) else { fatalError("can't read svg") }
try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)

func render(_ px: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = NSSize(width: px, height: px)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let s = CGFloat(px) / 1024
    // macOS icon grid: 824×824 rounded square centred on a 1024 canvas, soft shadow below.
    let box = NSRect(x: 100 * s, y: 100 * s, width: 824 * s, height: 824 * s)
    let shape = NSBezierPath(roundedRect: box, xRadius: 185 * s, yRadius: 185 * s)
    let sh = NSShadow()
    sh.shadowColor = NSColor(white: 0, alpha: 0.28)
    sh.shadowOffset = NSSize(width: 0, height: -10 * s)
    sh.shadowBlurRadius = 24 * s
    NSGraphicsContext.saveGraphicsState()
    sh.set()
    NSColor.white.setFill()
    shape.fill()
    NSGraphicsContext.restoreGraphicsState()
    // The alien, black, about 64% of the square.
    let a = 560 * s
    alien.draw(in: NSRect(x: (1024 * s - a) / 2, y: (1024 * s - a) / 2 - 6 * s, width: a, height: a))
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

for (name, px) in [("16x16", 16), ("16x16@2x", 32), ("32x32", 32), ("32x32@2x", 64), ("128x128", 128),
                   ("128x128@2x", 256), ("256x256", 256), ("256x256@2x", 512), ("512x512", 512), ("512x512@2x", 1024)] {
    try! render(px).write(to: out.appendingPathComponent("icon_\(name).png"))
}
print("ok")
