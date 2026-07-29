// Renders Resources/AppIcon.icns from code, so the icon uses the exact same
// amber -> coral waveform language as the pill. Run: swift Tools/makeicon.swift
import AppKit

let sizes: [(name: String, px: Int)] = [
    ("icon_16x16", 16), ("icon_16x16@2x", 32),
    ("icon_32x32", 32), ("icon_32x32@2x", 64),
    ("icon_128x128", 128), ("icon_128x128@2x", 256),
    ("icon_256x256", 256), ("icon_256x256@2x", 512),
    ("icon_512x512", 512), ("icon_512x512@2x", 1024),
]

let warm = NSColor(srgbRed: 1.00, green: 0.74, blue: 0.26, alpha: 1)
let hot = NSColor(srgbRed: 1.00, green: 0.37, blue: 0.31, alpha: 1)

/// Relative bar heights — a spoken phrase, not a symmetric meter.
let bars: [CGFloat] = [0.30, 0.55, 0.86, 1.00, 0.72, 0.44, 0.62, 0.26]

func render(_ px: Int) -> Data? {
    let s = CGFloat(px)
    guard let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
    ), let graphics = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = graphics
    defer { NSGraphicsContext.restoreGraphicsState() }
    let ctx = graphics.cgContext
    ctx.setShouldAntialias(true)

    // Full-bleed rounded square, inset slightly the way macOS icons are.
    let inset = s * 0.055
    let rect = CGRect(x: inset, y: inset, width: s - inset * 2, height: s - inset * 2)
    let squircle = CGPath(
        roundedRect: rect, cornerWidth: rect.width * 0.235, cornerHeight: rect.height * 0.235,
        transform: nil
    )
    ctx.saveGState()
    ctx.addPath(squircle)
    ctx.clip()
    // Near-black plate with a soft top highlight, so the warm bars read as light.
    ctx.setFillColor(NSColor(srgbRed: 0.078, green: 0.075, blue: 0.086, alpha: 1).cgColor)
    ctx.fill(rect)
    if let sheen = CGGradient(
        colorsSpace: CGColorSpaceCreateDeviceRGB(),
        colors: [
            NSColor(white: 1, alpha: 0.13).cgColor,
            NSColor(white: 1, alpha: 0.0).cgColor,
        ] as CFArray,
        locations: [0, 1]
    ) {
        ctx.drawLinearGradient(
            sheen, start: CGPoint(x: 0, y: rect.maxY), end: CGPoint(x: 0, y: rect.midY),
            options: []
        )
    }
    ctx.restoreGState()

    // Waveform, masked out of a horizontal amber -> coral gradient.
    let barArea = rect.insetBy(dx: rect.width * 0.19, dy: rect.height * 0.30)
    let gap = barArea.width * 0.045
    let barWidth = (barArea.width - gap * CGFloat(bars.count - 1)) / CGFloat(bars.count)
    ctx.saveGState()
    let mask = CGMutablePath()
    for (index, level) in bars.enumerated() {
        let height = max(barWidth, barArea.height * level)
        let x = barArea.minX + (barWidth + gap) * CGFloat(index)
        let bar = CGRect(x: x, y: barArea.midY - height / 2, width: barWidth, height: height)
        mask.addRoundedRect(in: bar, cornerWidth: barWidth / 2, cornerHeight: barWidth / 2)
    }
    ctx.addPath(mask)
    ctx.clip()
    if let gradient = CGGradient(
        colorsSpace: CGColorSpaceCreateDeviceRGB(),
        colors: [warm.cgColor, hot.cgColor] as CFArray, locations: [0, 1]
    ) {
        ctx.drawLinearGradient(
            gradient, start: CGPoint(x: barArea.minX, y: 0), end: CGPoint(x: barArea.maxX, y: 0),
            options: []
        )
    }
    ctx.restoreGState()

    // Hairline edge so the plate separates from dark wallpapers.
    ctx.addPath(squircle)
    ctx.setStrokeColor(NSColor(white: 1, alpha: 0.10).cgColor)
    ctx.setLineWidth(max(1, s * 0.004))
    ctx.strokePath()

    return rep.representation(using: .png, properties: [:])
}

let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
let iconset = root.appendingPathComponent("build/AppIcon.iconset")
try? FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
for (name, px) in sizes {
    guard let data = render(px) else { continue }
    try data.write(to: iconset.appendingPathComponent("\(name).png"))
}

let resources = root.appendingPathComponent("Resources")
try? FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
let process = Process()
process.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
process.arguments = [
    "-c", "icns", iconset.path,
    "-o", resources.appendingPathComponent("AppIcon.icns").path,
]
try process.run()
process.waitUntilExit()
print(process.terminationStatus == 0 ? "wrote Resources/AppIcon.icns" : "iconutil failed")
