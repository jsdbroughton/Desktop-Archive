import AppKit
import Foundation

let iconset = URL(fileURLWithPath: "build/AppIcon.iconset", isDirectory: true)
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)

let sizes: [(String, Int)] = [
    ("icon_16x16.png", 16), ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32), ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128), ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256), ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512), ("icon_512x512@2x.png", 1024)
]

for (name, pixels) in sizes {
    guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels,
                                       pixelsHigh: pixels, bitsPerSample: 8,
                                       samplesPerPixel: 4, hasAlpha: true,
                                       isPlanar: false, colorSpaceName: .deviceRGB,
                                       bytesPerRow: 0, bitsPerPixel: 0),
          let context = NSGraphicsContext(bitmapImageRep: bitmap) else {
        fatalError("Could not draw app icon")
    }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = context
    let side = CGFloat(pixels)
    let square = NSBezierPath(roundedRect: NSRect(x: side * 0.055, y: side * 0.055,
                                                 width: side * 0.89, height: side * 0.89),
                              xRadius: side * 0.22, yRadius: side * 0.22)
    let gradient = NSGradient(starting: NSColor(calibratedRed: 0.20, green: 0.48, blue: 0.91, alpha: 1),
                              ending: NSColor(calibratedRed: 0.11, green: 0.29, blue: 0.66, alpha: 1))!
    gradient.draw(in: square, angle: 90)

    NSColor.white.setFill()
    NSBezierPath(roundedRect: NSRect(x: side * 0.22, y: side * 0.57,
                                   width: side * 0.56, height: side * 0.085),
                 xRadius: side * 0.025, yRadius: side * 0.025).fill()
    NSBezierPath(roundedRect: NSRect(x: side * 0.27, y: side * 0.30,
                                   width: side * 0.46, height: side * 0.27),
                 xRadius: side * 0.045, yRadius: side * 0.045).fill()
    NSColor(calibratedRed: 0.15, green: 0.36, blue: 0.76, alpha: 1).setFill()
    NSBezierPath(roundedRect: NSRect(x: side * 0.42, y: side * 0.45,
                                   width: side * 0.16, height: side * 0.034),
                 xRadius: side * 0.016, yRadius: side * 0.016).fill()
    context.flushGraphics()
    NSGraphicsContext.restoreGraphicsState()
    guard let png = bitmap.representation(using: .png, properties: [:]) else {
        fatalError("Could not encode app icon")
    }
    try png.write(to: iconset.appendingPathComponent(name))
}

// ICNS stores PNG representations in tagged chunks. Construct it directly so
// the local build does not depend on iconutil's temporary-file permissions.
let representations: [(String, String)] = [
    ("icp4", "icon_16x16.png"), ("ic11", "icon_16x16@2x.png"),
    ("icp5", "icon_32x32.png"), ("ic12", "icon_32x32@2x.png"),
    ("ic07", "icon_128x128.png"), ("ic13", "icon_128x128@2x.png"),
    ("ic08", "icon_256x256.png"), ("ic14", "icon_256x256@2x.png"),
    ("ic09", "icon_512x512.png"), ("ic10", "icon_512x512@2x.png")
]
var chunks = Data()
for (type, filename) in representations {
    let png = try Data(contentsOf: iconset.appendingPathComponent(filename))
    chunks.append(contentsOf: type.utf8)
    var length = UInt32(png.count + 8).bigEndian
    withUnsafeBytes(of: &length) { chunks.append(contentsOf: $0) }
    chunks.append(png)
}
var icns = Data("icns".utf8)
var totalLength = UInt32(chunks.count + 8).bigEndian
withUnsafeBytes(of: &totalLength) { icns.append(contentsOf: $0) }
icns.append(chunks)
try icns.write(to: URL(fileURLWithPath: "build/AppIcon.icns"))
