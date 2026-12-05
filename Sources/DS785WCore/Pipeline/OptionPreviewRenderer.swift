import CoreGraphics
import CoreText
import Foundation

/// Focus crop regions for inspecting fine scan option effects at 1:1 pixel scale.
public enum PreviewFocusRegion: String, CaseIterable, Identifiable, Sendable {
    case fullPage
    case textAndBleed
    case diagramAndHalftone

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .fullPage: return "전체 원고"
        case .textAndBleed: return "글자·비침 1:1"
        case .diagramAndHalftone: return "도표·망점 1:1"
        }
    }

    /// Crop rect in canonical `560 x 380` top-left pixel coordinates (`nil` = full image).
    public var canonicalRect: CGRect? {
        switch self {
        case .fullPage:
            return nil
        case .textAndBleed:
            return CGRect(x: 18, y: 66, width: 318, height: 112)
        case .diagramAndHalftone:
            return CGRect(x: 96, y: 190, width: 436, height: 178)
        }
    }
}

/// Real pixel measurements comparing the unprocessed sample against the rendered output.
public struct OptionPreviewMetrics: Sendable, Equatable {
    public let beforePaperLuma: Int
    public let afterPaperLuma: Int
    public let bleedReductionPercent: Int
    public let textContrastChangePercent: Int
    public let diagramBoxDelta: Int
    public let halftoneReductionPercent: Int
    public let colorMode: ScanColorMode
    public let descreeningEnabled: Bool

    public var paperToneStatus: String {
        if colorMode == .mono1 {
            return "1비트 흑백 (0 / 255)"
        }
        if afterPaperLuma >= 252 {
            return "순백 (#FFFFFF, \(afterPaperLuma))"
        }
        if afterPaperLuma >= 245 {
            return "자연백 (\(afterPaperLuma)/255)"
        }
        return "회색기 있음 (\(afterPaperLuma)/255)"
    }

    public var paperToneShort: String {
        if colorMode == .mono1 { return "흑백" }
        if afterPaperLuma >= 252 { return "순백" }
        if afterPaperLuma >= 245 { return "자연백" }
        return "회색"
    }

    public var summaryBadges: [String] {
        var badges: [String] = []
        badges.append("종이 \(beforePaperLuma)→\(afterPaperLuma) (\(paperToneShort))")
        if bleedReductionPercent >= 5 {
            badges.append("뒷면 비침 -\(bleedReductionPercent)%")
        } else {
            badges.append("뒷면 비침 유지")
        }
        let sign = textContrastChangePercent >= 0 ? "+" : ""
        badges.append("글자 선명도 \(sign)\(textContrastChangePercent)%")
        if colorMode != .mono1 {
            if diagramBoxDelta >= 8 {
                badges.append("회색 도표 유지 (명암차 \(diagramBoxDelta))")
            } else {
                badges.append("회색 도표 밝게 정리")
            }
        }
        if descreeningEnabled || halftoneReductionPercent >= 25 {
            badges.append("망점 거칠기 -\(max(0, halftoneReductionPercent))%")
        }
        return badges
    }
}

/// Before/after previews for image options. Renders a built-in sample "raw scan" through the *same* stages the scan
/// pipeline uses (punch holes -> descreen -> ISP -> dropout/tone/edge fill -> B&W), so a preview shows exactly what an option does.
public enum OptionPreviewRenderer {
    public static let sampleDPI = 300
    public static let sampleWidth = 560
    public static let sampleHeight = 380

    /// Synthetic raw scan that exercises every option: realistic CIS paper with spine shadow and grain,
    /// reverse-side bleed-through, black body text and fine print, a red ruled form with blue handwriting,
    /// a light-gray textbook diagram box, a red stamp, a halftone figure, and a left-edge punch hole.
    public static let sampleDocument: CGImage = makeSampleDocument()

    private static let isp = VisionProPipeline()

    /// Renders the sample with the given options and mode. `pipelineMode == .macDirectISP` always runs the ISP
    /// (as the 1200 dpi mode does); the fast mode only runs it when background removal / text enhancement is on.
    public static func render(
        _ adj: ImageAdjustments,
        colorMode: ScanColorMode,
        pipelineMode: ProcessingPipelineMode,
        source: CGImage = sampleDocument
    ) -> CGImage {
        let finalMode: ScanColorMode = (colorMode == .autoColor) ? .color24 : colorMode
        let grayOutput = finalMode == .grayscale8 || finalMode == .mono1
        let ispColorMode: ScanColorMode = (adj.hasChannelMix && grayOutput) || finalMode == .mono1 ? .color24 : finalMode

        var img = source
        if adj.punchHoleRemoval {
            img = VisionProPipeline.removePunchHoles(img, dpi: sampleDPI).image
        }
        if adj.descreening {
            img = VisionProPipeline.descreen(img, dpi: sampleDPI)
        }
        if pipelineMode == .macDirectISP || adj.backgroundRemoval != .off || adj.textEnhancement != .off {
            img = isp.developSensorRAWOnMac(
                img,
                dpi: sampleDPI,
                toneProfile: adj.macToneProfile,
                colorMode: ispColorMode,
                unsharpIntensity: adj.unsharpIntensity,
                extraBleedSuppression: adj.bleedThroughStrength
            )
        }
        img = VisionProPipeline.applyFinishingAdjustments(img, adjustments: adj, finalColorMode: finalMode, dpi: sampleDPI)
        if grayOutput, !VisionProPipeline.isGrayImage(img) {
            img = VisionProPipeline.convertToGray(img)
        }
        if finalMode == .mono1 {
            img = isp.applyCleanBinarization(img, threshold: Double(adj.bwThreshold) / 255.0, dpi: sampleDPI)
        }
        return img
    }

    /// Unprocessed sample as the scanner delivers it (in the requested color mode) — the "before" image.
    public static func renderOriginal(colorMode: ScanColorMode, source: CGImage = sampleDocument) -> CGImage {
        switch colorMode {
        case .grayscale8, .mono1: return VisionProPipeline.convertToGray(source)
        default: return source
        }
    }

    /// Crops `image` to a `PreviewFocusRegion`, scaling proportionally if `image` differs from `560 x 380`.
    public static func crop(_ image: CGImage, focus: PreviewFocusRegion) -> CGImage {
        guard let canonical = focus.canonicalRect else { return image }
        let sx = CGFloat(image.width) / CGFloat(sampleWidth)
        let sy = CGFloat(image.height) / CGFloat(sampleHeight)
        let scaled = CGRect(
            x: (canonical.origin.x * sx).rounded(.down),
            y: (canonical.origin.y * sy).rounded(.down),
            width: (canonical.width * sx).rounded(.down),
            height: (canonical.height * sy).rounded(.down)
        ).intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
        guard scaled.width >= 16, scaled.height >= 16 else { return image }
        return image.cropping(to: scaled) ?? image
    }

    /// Computes live quantitative before/after pixel metrics directly on the rendered images.
    public static func measureMetrics(
        before: CGImage,
        after: CGImage,
        adjustments: ImageAdjustments,
        colorMode: ScanColorMode,
        pipelineMode: ProcessingPipelineMode
    ) -> OptionPreviewMetrics {
        let paperRect = CGRect(x: 460, y: 8, width: 80, height: 16)
        let bleedRect = CGRect(x: 230, y: 98, width: 120, height: 20)
        let textRect = CGRect(x: 24, y: 68, width: 200, height: 64)
        let diagramFillRect = CGRect(x: 108, y: 310, width: 52, height: 14)
        let halftoneRect = CGRect(x: 360, y: 190, width: 150, height: 60)

        let beforePaper = patchStats(before, rect: paperRect).mean
        let afterPaper = patchStats(after, rect: paperRect).mean

        let beforeBleed = patchStats(before, rect: bleedRect).mean
        let afterBleed = patchStats(after, rect: bleedRect).mean
        let beforeBleedGap = max(1.0, beforePaper - beforeBleed)
        let afterBleedGap = max(0.0, afterPaper - afterBleed)
        let bleedReduction = Int((((beforeBleedGap - afterBleedGap) / beforeBleedGap) * 100.0).rounded())

        let beforeGrad = edgeGradientMean(before, rect: textRect)
        let afterGrad = edgeGradientMean(after, rect: textRect)
        let textChange: Int = beforeGrad > 0.5
            ? Int((((afterGrad - beforeGrad) / beforeGrad) * 100.0).rounded())
            : 0

        let afterDiagramFill = patchStats(after, rect: diagramFillRect).mean
        let diagramDelta = Int((afterPaper - afterDiagramFill).rounded())

        let beforeHalftoneSD = patchStats(before, rect: halftoneRect).stdDev
        let afterHalftoneSD = patchStats(after, rect: halftoneRect).stdDev
        let halftoneReduction: Int = beforeHalftoneSD > 0.5
            ? Int((((beforeHalftoneSD - afterHalftoneSD) / beforeHalftoneSD) * 100.0).rounded())
            : 0

        let finalMode: ScanColorMode = (colorMode == .autoColor) ? .color24 : colorMode
        return OptionPreviewMetrics(
            beforePaperLuma: max(0, min(255, Int(beforePaper.rounded()))),
            afterPaperLuma: max(0, min(255, Int(afterPaper.rounded()))),
            bleedReductionPercent: max(-100, min(100, bleedReduction)),
            textContrastChangePercent: max(-90, min(300, textChange)),
            diagramBoxDelta: max(0, diagramDelta),
            halftoneReductionPercent: max(-100, min(100, halftoneReduction)),
            colorMode: finalMode,
            descreeningEnabled: adjustments.descreening
        )
    }

    private static func grayPatch(_ image: CGImage, rect: CGRect) -> (pixels: [UInt8], width: Int, height: Int)? {
        let sx = CGFloat(image.width) / CGFloat(sampleWidth)
        let sy = CGFloat(image.height) / CGFloat(sampleHeight)
        let scaled = CGRect(
            x: (rect.origin.x * sx).rounded(.down),
            y: (rect.origin.y * sy).rounded(.down),
            width: max(2, (rect.width * sx).rounded(.down)),
            height: max(2, (rect.height * sy).rounded(.down))
        ).intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
        guard let cropped = image.cropping(to: scaled) else { return nil }
        let w = cropped.width, h = cropped.height
        guard w > 0, h > 0 else { return nil }
        var gray = [UInt8](repeating: 0, count: w * h)
        guard let ctx = CGContext(
            data: &gray,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: w,
            space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGImageAlphaInfo.none.rawValue
        ) else { return nil }
        ctx.setBlendMode(.copy)
        ctx.draw(cropped, in: CGRect(x: 0, y: 0, width: w, height: h))
        return (gray, w, h)
    }

    private static func patchStats(_ image: CGImage, rect: CGRect) -> (mean: Double, stdDev: Double) {
        guard let patch = grayPatch(image, rect: rect), !patch.pixels.isEmpty else { return (255, 0) }
        let n = Double(patch.pixels.count)
        let mean = patch.pixels.reduce(0.0) { $0 + Double($1) } / n
        let variance = patch.pixels.reduce(0.0) { acc, v in
            let d = Double(v) - mean
            return acc + d * d
        } / n
        return (mean, sqrt(variance))
    }

    private static func edgeGradientMean(_ image: CGImage, rect: CGRect) -> Double {
        guard let patch = grayPatch(image, rect: rect), patch.width >= 3, patch.height >= 3 else { return 0 }
        let w = patch.width, h = patch.height
        let px = patch.pixels
        var sum = 0.0
        var count = 0
        for y in 0..<(h - 1) {
            let row = y * w
            let nextRow = (y + 1) * w
            for x in 0..<(w - 1) {
                let c = Int(px[row + x])
                let gx = abs(Int(px[row + x + 1]) - c)
                let gy = abs(Int(px[nextRow + x]) - c)
                let g = gx + gy
                if g >= 12 {
                    sum += Double(g)
                    count += 1
                }
            }
        }
        return count > 0 ? sum / Double(count) : 0
    }

    // MARK: - Sample document

    private static func makeSampleDocument() -> CGImage {
        let w = sampleWidth, h = sampleHeight
        let cs = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let ctx = CGContext(
            data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: cs,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        )!
        // CoreGraphics origin is bottom-left; helpers take top-left coordinates.
        func top(_ y: CGFloat) -> CGFloat { CGFloat(h) - y }

        // 1. Realistic DS-785W raw CIS paper: subtle spine shadow on bottom-left (~211) -> natural raw white (~231)
        let paper = CGGradient(
            colorsSpace: cs,
            colors: [CGColor(srgbRed: 0.835, green: 0.828, blue: 0.806, alpha: 1),
                     CGColor(srgbRed: 0.912, green: 0.908, blue: 0.894, alpha: 1)] as CFArray,
            locations: [0, 1]
        )!
        ctx.drawLinearGradient(paper, start: CGPoint(x: 0, y: 0), end: CGPoint(x: CGFloat(w) * 0.55, y: CGFloat(h) * 0.7),
                               options: [.drawsAfterEndLocation])

        func text(_ s: String, x: CGFloat, y: CGFloat, size: CGFloat, color: CGColor, bold: Bool = false, mirrored: Bool = false) {
            let font = CTFontCreateWithName((bold ? "AppleSDGothicNeo-Bold" : "AppleSDGothicNeo-Regular") as CFString, size, nil)
            let attr = NSAttributedString(string: s, attributes: [
                NSAttributedString.Key(kCTFontAttributeName as String): font,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): color
            ])
            let line = CTLineCreateWithAttributedString(attr)
            ctx.saveGState()
            if mirrored {
                ctx.translateBy(x: x, y: top(y))
                ctx.scaleBy(x: -1, y: 1)
                ctx.textPosition = .zero
            } else {
                ctx.textPosition = CGPoint(x: x, y: top(y))
            }
            CTLineDraw(line, ctx)
            ctx.restoreGState()
        }

        // 2. Reverse-side bleed-through (mirrored, authentic faint book show-through)
        let bleed = CGColor(srgbRed: 0.68, green: 0.67, blue: 0.65, alpha: 0.52)
        text("뒷면 비침 BLEED 2026", x: 520, y: 120, size: 30, color: bleed, bold: true, mirrored: true)
        text("이면 인쇄 내용이 비칩니다", x: 470, y: 160, size: 22, color: bleed, mirrored: true)

        // 3. Black title, body text and fine print
        let ink = CGColor(srgbRed: 0.12, green: 0.11, blue: 0.11, alpha: 1)
        let softInk = CGColor(srgbRed: 0.30, green: 0.29, blue: 0.28, alpha: 1)
        text("견적서 · INVOICE", x: 24, y: 46, size: 30, color: ink, bold: true)
        text("이항계수 C(n,k) = n! / k!(n−k)!", x: 24, y: 82, size: 19, color: ink)
        text("Epson DS-785W 스캔 옵션 미리보기 샘플", x: 24, y: 108, size: 17, color: softInk)
        text("작은 글씨: 획이 얇은 각주와 일련번호 No. 0042-7781", x: 24, y: 130, size: 11.5, color: softInk)

        // 4. Red ruled form with blue handwriting (dropout target)
        let red = CGColor(srgbRed: 0.84, green: 0.22, blue: 0.20, alpha: 1)
        ctx.setStrokeColor(red)
        ctx.setLineWidth(2)
        let gx: CGFloat = 24, gy: CGFloat = 158, cw: CGFloat = 96, rh: CGFloat = 34
        for r in 0...4 {
            ctx.move(to: CGPoint(x: gx, y: top(gy + CGFloat(r) * rh)))
            ctx.addLine(to: CGPoint(x: gx + cw * 3, y: top(gy + CGFloat(r) * rh)))
        }
        for c in 0...3 {
            ctx.move(to: CGPoint(x: gx + CGFloat(c) * cw, y: top(gy)))
            ctx.addLine(to: CGPoint(x: gx + CGFloat(c) * cw, y: top(gy + rh * 4)))
        }
        ctx.strokePath()
        text("품목", x: gx + 8, y: gy + 24, size: 15, color: red, bold: true)
        text("수량", x: gx + cw + 8, y: gy + 24, size: 15, color: red, bold: true)
        text("금액", x: gx + cw * 2 + 8, y: gy + 24, size: 15, color: red, bold: true)
        let pen = CGColor(srgbRed: 0.12, green: 0.22, blue: 0.62, alpha: 1)
        text("스캐너", x: gx + 10, y: gy + rh + 25, size: 18, color: pen)
        text("2", x: gx + cw + 36, y: gy + rh + 25, size: 18, color: pen)
        text("12,500", x: gx + cw * 2 + 12, y: gy + rh + 25, size: 18, color: pen)
        text("롤러", x: gx + 10, y: gy + rh * 2 + 25, size: 18, color: ink)
        text("1", x: gx + cw + 36, y: gy + rh * 2 + 25, size: 18, color: ink)
        text("8,900", x: gx + cw * 2 + 12, y: gy + rh * 2 + 25, size: 18, color: ink)

        // 4b. Light-gray textbook diagram box (tests whether gray shading survives standard background removal)
        let boxRect = CGRect(x: 102, y: top(364), width: 222, height: 58)
        let boxPath = CGPath(roundedRect: boxRect, cornerWidth: 6, cornerHeight: 6, transform: nil)
        ctx.setFillColor(CGColor(srgbRed: 0.73, green: 0.75, blue: 0.79, alpha: 1))
        ctx.addPath(boxPath)
        ctx.fillPath()
        ctx.setStrokeColor(CGColor(srgbRed: 0.56, green: 0.58, blue: 0.63, alpha: 1))
        ctx.setLineWidth(1.5)
        ctx.addPath(boxPath)
        ctx.strokePath()
        text("도표 음영: CPU → 준비 큐", x: 114, y: 348, size: 13.5, color: ink, bold: true)

        // 5. Red stamp
        ctx.setStrokeColor(red)
        ctx.setLineWidth(3)
        ctx.strokeEllipse(in: CGRect(x: 360, y: top(98), width: 64, height: 64))
        text("검인", x: 373, y: 74, size: 19, color: red, bold: true)

        // 6. Halftone photo (visible screen pattern -> descreening target)
        let px0 = 340, py0 = 170, pw = 196, ph = 168
        let cell = 4
        ctx.setFillColor(CGColor(srgbRed: 0.93, green: 0.92, blue: 0.90, alpha: 1))
        ctx.fill(CGRect(x: px0, y: h - py0 - ph, width: pw, height: ph))
        for cy in stride(from: 0, to: ph, by: cell) {
            for cx in stride(from: 0, to: pw, by: cell) {
                let u = Double(cx) / Double(pw), v = Double(cy) / Double(ph)
                // "Sky over hills": darker toward the bottom and in a hill curve
                let hill = v > 0.55 + 0.15 * sin(u * .pi * 2.2) ? 0.75 : 0.0
                let dark = min(1.0, 0.18 + 0.45 * v + hill * 0.5)
                let r = CGFloat(sqrt(dark)) * CGFloat(cell) * 0.62
                let color = hill > 0
                    ? CGColor(srgbRed: 0.10, green: 0.38, blue: 0.16, alpha: 1)
                    : CGColor(srgbRed: 0.12, green: 0.30, blue: 0.70, alpha: 1)
                ctx.setFillColor(color)
                let center = CGPoint(x: CGFloat(px0 + cx) + CGFloat(cell) / 2, y: top(CGFloat(py0 + cy) + CGFloat(cell) / 2))
                ctx.fillEllipse(in: CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2))
            }
        }

        // 7. Punch hole near the left edge: the gray ADF backing shows through, with a soft shadow rim
        let holeCenter = CGPoint(x: 44, y: top(338))
        ctx.setFillColor(CGColor(srgbRed: 0.30, green: 0.30, blue: 0.31, alpha: 0.55))
        ctx.fillEllipse(in: CGRect(x: holeCenter.x - 33, y: holeCenter.y - 34, width: 66, height: 66))
        ctx.setFillColor(CGColor(srgbRed: 0.42, green: 0.43, blue: 0.44, alpha: 1))
        ctx.fillEllipse(in: CGRect(x: holeCenter.x - 31, y: holeCenter.y - 31, width: 62, height: 62))

        // 8. Sensor grain + dust specks (deterministic)
        let img = ctx.makeImage()!
        guard var buf = VisionProPipeline.rgbaBuffer(img) else { return img }
        var seed: UInt64 = 0x2545_F491_4F6C_DD1D
        func rnd() -> UInt32 {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return UInt32(truncatingIfNeeded: seed >> 33)
        }
        for i in 0..<(w * h) {
            let r = rnd()
            let jitter = Int(r % 13) - 6
            let speck = (r >> 8) % 1800 == 0 ? -70 : 0
            for c in 0..<3 {
                let o = i * 4 + c
                buf.pixels[o] = UInt8(max(0, min(255, Int(buf.pixels[o]) + jitter + speck)))
            }
        }
        return VisionProPipeline.makeRGBImage(&buf.pixels, width: w, height: h) ?? img
    }
}
