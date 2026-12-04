import AppKit
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

guard CommandLine.arguments.count >= 2 else {
    fputs("Usage: swift generate_icon.swift <output_icns_path>\n", stderr)
    exit(1)
}

let outputPath = URL(fileURLWithPath: CommandLine.arguments[1])

func renderPNG(pixelSize: Int, scale: Int) -> Data? {
    let size = CGFloat(pixelSize)
    guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
          let cg = CGContext(
            data: nil,
            width: pixelSize,
            height: pixelSize,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
          ) else { return nil }

    cg.setAllowsAntialiasing(true)
    cg.setShouldAntialias(true)

    let inset = size * 0.08
    let rect = CGRect(x: inset, y: inset, width: size - inset * 2, height: size - inset * 2)
    let cornerRadius = rect.width * 0.22
    let bgPath = CGPath(roundedRect: rect, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)

    cg.saveGState()
    cg.addPath(bgPath)
    cg.clip()

    let colors = [
        CGColor(colorSpace: colorSpace, components: [0.11, 0.14, 0.22, 1.0])!,
        CGColor(colorSpace: colorSpace, components: [0.06, 0.08, 0.13, 1.0])!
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
    cg.setStrokeColor(CGColor(colorSpace: colorSpace, components: [1, 1, 1, 0.16])!)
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

    cg.setStrokeColor(CGColor(colorSpace: colorSpace, components: [1.0, 0.65, 0.2, 1.0])!)
    cg.beginPath()
    cg.move(to: CGPoint(x: upX, y: botY))
    cg.addLine(to: CGPoint(x: upX, y: topY))
    cg.move(to: CGPoint(x: upX - head, y: topY - head))
    cg.addLine(to: CGPoint(x: upX, y: topY))
    cg.addLine(to: CGPoint(x: upX + head, y: topY - head))
    cg.strokePath()

    // Draw Down Arrow (Right - Emerald Green)
    let downX = size * 0.64
    cg.setStrokeColor(CGColor(colorSpace: colorSpace, components: [0.25, 0.88, 0.45, 1.0])!)
    cg.beginPath()
    cg.move(to: CGPoint(x: downX, y: topY))
    cg.addLine(to: CGPoint(x: downX, y: botY))
    cg.move(to: CGPoint(x: downX - head, y: botY + head))
    cg.addLine(to: CGPoint(x: downX, y: botY))
    cg.addLine(to: CGPoint(x: downX + head, y: botY + head))
    cg.strokePath()

    guard let image = cg.makeImage() else { return nil }
    let data = NSMutableData()
    guard let dest = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else {
        return nil
    }
    let dpi = 72 * scale
    let props: [CFString: Any] = [
        kCGImagePropertyDPIWidth: dpi,
        kCGImagePropertyDPIHeight: dpi
    ]
    CGImageDestinationAddImage(dest, image, props as CFDictionary)
    guard CGImageDestinationFinalize(dest) else { return nil }
    return data as Data
}

func appendUInt32BE(_ value: UInt32, to data: inout Data) {
    var be = value.bigEndian
    withUnsafeBytes(of: &be) { data.append(contentsOf: $0) }
}

// Standard PNG-backed Apple ICNS chunk types with exact Apple-spec pixel sizes & scales.
let chunks: [(tag: String, pixels: Int, scale: Int)] = [
    ("icp4", 16, 1),   // 16x16
    ("icp5", 32, 1),   // 32x32
    ("ic07", 128, 1),  // 128x128
    ("ic08", 256, 1),  // 256x256
    ("ic09", 512, 1),  // 512x512
    ("ic10", 1024, 2), // 512x512@2x
    ("ic11", 32, 2),   // 16x16@2x
    ("ic12", 64, 2),   // 32x32@2x
    ("ic13", 256, 2),  // 128x128@2x
    ("ic14", 512, 2),  // 256x256@2x
]

var body = Data()
for chunk in chunks {
    guard let png = renderPNG(pixelSize: chunk.pixels, scale: chunk.scale) else {
        fputs("Failed to render \(chunk.tag) (\(chunk.pixels)px)\n", stderr)
        exit(1)
    }
    body.append(contentsOf: chunk.tag.utf8)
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
