#!/usr/bin/env swift
import AppKit
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Procedurally renders a 100% original macOS app icon (`AppIcon.iconset` -> `AppIcon.icns`)
/// using CoreGraphics vector geometry so zero third-party graphic assets are ever copied or bundled.
func drawStudioIcon(size: Int) -> CGImage? {
    let s = CGFloat(size)
    let cs = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
    guard let ctx = CGContext(
        data: nil,
        width: size,
        height: size,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: cs,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else {
        return nil
    }

    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)

    // 1. macOS squircle background gradient (deep studio slate -> optical cobalt)
    let pad = s * 0.08
    let bgRect = CGRect(x: pad, y: pad, width: s - 2 * pad, height: s - 2 * pad)
    let corner = bgRect.width * 0.225
    let bgPath = CGPath(roundedRect: bgRect, cornerWidth: corner, cornerHeight: corner, transform: nil)

    ctx.saveGState()
    ctx.addPath(bgPath)
    ctx.clip()
    let bgColors = [
        CGColor(srgbRed: 0.10, green: 0.16, blue: 0.28, alpha: 1.0),
        CGColor(srgbRed: 0.15, green: 0.36, blue: 0.68, alpha: 1.0)
    ] as CFArray
    if let grad = CGGradient(colorsSpace: cs, colors: bgColors, locations: [0.0, 1.0]) {
        ctx.drawLinearGradient(
            grad,
            start: CGPoint(x: s * 0.5, y: pad),
            end: CGPoint(x: s * 0.5, y: s - pad),
            options: []
        )
    }
    ctx.restoreGState()

    // 2. Clean white document sheet emerging through optical scan beam
    let docRect = CGRect(x: s * 0.27, y: s * 0.22, width: s * 0.46, height: s * 0.58)
    let docPath = CGPath(roundedRect: docRect, cornerWidth: s * 0.04, cornerHeight: s * 0.04, transform: nil)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -s * 0.02), blur: s * 0.05, color: CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.35))
    ctx.setFillColor(CGColor(srgbRed: 0.98, green: 0.99, blue: 1.0, alpha: 1.0))
    ctx.addPath(docPath)
    ctx.fillPath()
    ctx.restoreGState()

    // Document text lines
    ctx.setFillColor(CGColor(srgbRed: 0.22, green: 0.35, blue: 0.58, alpha: 0.85))
    for i in 0..<4 {
        let lineY = docRect.maxY - s * (0.12 + CGFloat(i) * 0.095)
        let lineW = (i == 3) ? docRect.width * 0.48 : docRect.width * 0.68
        let lineRect = CGRect(x: docRect.minX + docRect.width * 0.16, y: lineY, width: lineW, height: max(1.5, s * 0.032))
        ctx.addPath(CGPath(roundedRect: lineRect, cornerWidth: s * 0.015, cornerHeight: s * 0.015, transform: nil))
        ctx.fillPath()
    }

    // 3. Cyan CIS optical laser scan bar across the center
    let barRect = CGRect(x: s * 0.17, y: s * 0.46, width: s * 0.66, height: max(2.0, s * 0.048))
    let barPath = CGPath(roundedRect: barRect, cornerWidth: barRect.height * 0.5, cornerHeight: barRect.height * 0.5, transform: nil)
    ctx.saveGState()
    ctx.setShadow(offset: .zero, blur: s * 0.045, color: CGColor(srgbRed: 0.20, green: 0.88, blue: 1.0, alpha: 0.90))
    ctx.setFillColor(CGColor(srgbRed: 0.32, green: 0.92, blue: 1.0, alpha: 1.0))
    ctx.addPath(barPath)
    ctx.fillPath()
    ctx.restoreGState()

    return ctx.makeImage()
}

guard CommandLine.arguments.count > 1 else {
    fputs("Usage: generate_icon.swift <output.iconset> [output.icns]\n", stderr)
    exit(1)
}

let iconsetURL = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
try FileManager.default.createDirectory(at: iconsetURL, withIntermediateDirectories: true)

// (iconset filename, pixel size, ICNS PNG chunk OSType, include in ICNS)
// `ic11` (32px), `ic13` (256px) and `ic14` (512px) are pixel-identical to `icp5`, `ic08` and `ic09`; macOS selects
// icon representations by pixel size, so the duplicates are omitted from the ICNS container (~25% smaller).
let specs: [(String, Int, String, Bool)] = [
    ("icon_16x16.png", 16, "icp4", true),
    ("icon_16x16@2x.png", 32, "ic11", false),
    ("icon_32x32.png", 32, "icp5", true),
    ("icon_32x32@2x.png", 64, "ic12", true),
    ("icon_128x128.png", 128, "ic07", true),
    ("icon_128x128@2x.png", 256, "ic13", false),
    ("icon_256x256.png", 256, "ic08", true),
    ("icon_256x256@2x.png", 512, "ic14", false),
    ("icon_512x512.png", 512, "ic09", true),
    ("icon_512x512@2x.png", 1024, "ic10", true)
]

func pngData(_ image: CGImage) -> Data? {
    let data = NSMutableData()
    guard let dest = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return nil }
    // Adaptive per-row PNG filtering (NONE|SUB|UP|AVG|PAETH = 0xF8; the C macro isn't importable into Swift)
    let props: [CFString: Any] = [
        kCGImagePropertyPNGDictionary: [kCGImagePropertyPNGCompressionFilter: 0xF8]
    ]
    CGImageDestinationAddImage(dest, image, props as CFDictionary)
    guard CGImageDestinationFinalize(dest) else { return nil }
    return data as Data
}

func appendBigEndian(_ value: UInt32, to data: inout Data) {
    var be = value.bigEndian
    withUnsafeBytes(of: &be) { data.append(contentsOf: $0) }
}

var icnsChunks = Data()
for (filename, px, osType, inICNS) in specs {
    guard let cg = drawStudioIcon(size: px), let png = pngData(cg) else { continue }
    try png.write(to: iconsetURL.appendingPathComponent(filename))
    guard inICNS else { continue }
    icnsChunks.append(contentsOf: Array(osType.utf8))
    appendBigEndian(UInt32(png.count + 8), to: &icnsChunks)
    icnsChunks.append(png)
}

// Write a standard Apple ICNS container directly (PNG-compressed chunks), independent of `iconutil`.
if CommandLine.arguments.count > 2 {
    var icns = Data(Array("icns".utf8))
    appendBigEndian(UInt32(icnsChunks.count + 8), to: &icns)
    icns.append(icnsChunks)
    try icns.write(to: URL(fileURLWithPath: CommandLine.arguments[2]))
}
