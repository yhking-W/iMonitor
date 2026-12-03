import AppKit
import CoreGraphics
import Foundation

guard CommandLine.arguments.count >= 2 else {
    fputs("Usage: swift generate_icon.swift <output_icns_path>\n", stderr)
    exit(1)
}

let outputPath = URL(fileURLWithPath: CommandLine.arguments[1])

func renderPNG(pixelSize: Int) -> Data? {
    let size = CGFloat(pixelSize)
    guard let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: pixelSize,
        pixelsHigh: pixelSize,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .calibratedRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    ) else { return nil }

    NSGraphicsContext.saveGraphicsState()
    defer { NSGraphicsContext.restoreGraphicsState() }

    guard let context = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
    NSGraphicsContext.current = context
    let cg = context.cgContext

    cg.setAllowsAntialiasing(true)
    cg.setShouldAntialias(true)

    let inset = size * 0.08
    let rect = CGRect(x: inset, y: inset, width: size - inset * 2, height: size - inset * 2)
    let cornerRadius = rect.width * 0.22
    let bgPath = CGPath(roundedRect: rect, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)

    cg.saveGState()
    cg.addPath(bgPath)
    cg.clip()

    let colorSpace = CGColorSpaceCreateDeviceRGB()
    let colors = [
        CGColor(red: 0.11, green: 0.14, blue: 0.22, alpha: 1.0),
        CGColor(red: 0.06, green: 0.08, blue: 0.13, alpha: 1.0)
    ] as CFArray
    if let gradient = CGGradient(colorsSpace: colorSpace, colors: colors, locations: [0.0, 1.0]) {
        cg.drawLinearGradient(
            gradient,
            start: CGPoint(x: rect.minX, y: rect.maxY),
            end: CGPoint(x: rect.maxX, y: rect.minY),
            options: []
        )
    }
    cg.restoreGState()

    // Subtle border
    cg.addPath(bgPath)
    cg.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.16))
    cg.setLineWidth(max(1.0, size * 0.018))
    cg.strokePath()

    // Draw Up Arrow (Left - Warm Amber)
    let strokeW = max(1.5, size * 0.072)
    cg.setLineCap(.round)
    cg.setLineJoin(.round)
    cg.setLineWidth(strokeW)

    let upX = size * 0.36
    let topY = size * 0.68
    let botY = size * 0.32
    let head = size * 0.11

    cg.setStrokeColor(CGColor(red: 1.0, green: 0.65, blue: 0.2, alpha: 1.0))
    cg.beginPath()
    cg.move(to: CGPoint(x: upX, y: botY))
    cg.addLine(to: CGPoint(x: upX, y: topY))
    cg.move(to: CGPoint(x: upX - head, y: topY - head))
    cg.addLine(to: CGPoint(x: upX, y: topY))
    cg.addLine(to: CGPoint(x: upX + head, y: topY - head))
    cg.strokePath()

    // Draw Down Arrow (Right - Emerald Green)
    let downX = size * 0.64
    cg.setStrokeColor(CGColor(red: 0.25, green: 0.88, blue: 0.45, alpha: 1.0))
    cg.beginPath()
    cg.move(to: CGPoint(x: downX, y: topY))
    cg.addLine(to: CGPoint(x: downX, y: botY))
    cg.move(to: CGPoint(x: downX - head, y: botY + head))
    cg.addLine(to: CGPoint(x: downX, y: botY))
    cg.addLine(to: CGPoint(x: downX + head, y: botY + head))
    cg.strokePath()

    return rep.representation(using: .png, properties: [:])
}

func appendUInt32BE(_ value: UInt32, to data: inout Data) {
    var be = value.bigEndian
    withUnsafeBytes(of: &be) { data.append(contentsOf: $0) }
}

// Standard PNG-backed Apple ICNS chunk types
let chunks: [(String, Int)] = [
    ("icp4", 16),   // 16x16
    ("icp5", 32),   // 32x32
    ("icp6", 64),   // 64x64
    ("ic07", 128),  // 128x128
    ("ic08", 256),  // 256x256
    ("ic09", 512),  // 512x512
    ("ic10", 1024), // 512x512@2x
    ("ic11", 32),   // 16x16@2x
    ("ic12", 64),   // 32x32@2x
    ("ic13", 256),  // 128x128@2x
    ("ic14", 512),  // 256x256@2x
]

var pngCache: [Int: Data] = [:]
var body = Data()

for (tag, px) in chunks {
    let png: Data
    if let cached = pngCache[px] {
        png = cached
    } else if let rendered = renderPNG(pixelSize: px) {
        pngCache[px] = rendered
        png = rendered
    } else {
        continue
    }

    body.append(contentsOf: tag.utf8)
    appendUInt32BE(UInt32(8 + png.count), to: &body)
    body.append(png)
}

var icns = Data()
icns.append(contentsOf: "icns".utf8)
appendUInt32BE(UInt32(8 + body.count), to: &icns)
icns.append(body)

try FileManager.default.createDirectory(
    at: outputPath.deletingLastPathComponent(),
    withIntermediateDirectories: true
)
try icns.write(to: outputPath)
