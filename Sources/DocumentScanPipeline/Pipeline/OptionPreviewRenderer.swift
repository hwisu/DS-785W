import CoreGraphics
import CoreText
import Foundation
import ImageIO
import ScannerDriverKit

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
        if colorMode == .autoColor {
            badges.append("색상 자동 분리")
        }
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

    /// Renders `sampleDocument` rotated on a dark ADF backing to visually compare deskew modes:
    /// - `angleDegrees != 0`: tilted paper sheet (deskew off).
    /// - `angleDegrees == 0 && innerTiltDegrees != 0`: straightened paper border with slightly crooked print (`paper` mode).
    /// - both `0`: straight paper and straight text (`paperAndContent` mode).
    public static func renderSkewedSample(
        angleDegrees: Double = 2.8,
        innerTiltDegrees: Double = 0.0,
        source: CGImage = sampleDocument
    ) -> CGImage {
        let w = sampleWidth, h = sampleHeight
        let cs = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: cs,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        ) else {
            return source
        }

        // Dark charcoal ADF backing so paper edges are unmistakable
        ctx.setFillColor(CGColor(srgbRed: 0.24, green: 0.26, blue: 0.29, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))

        let sheetW = CGFloat(w) * 0.88
        let sheetH = CGFloat(h) * 0.86
        let sheetRect = CGRect(x: -sheetW / 2, y: -sheetH / 2, width: sheetW, height: sheetH)

        ctx.saveGState()
        ctx.translateBy(x: CGFloat(w) / 2, y: CGFloat(h) / 2)
        if abs(angleDegrees) > 0.01 {
            ctx.rotate(by: CGFloat(-angleDegrees * .pi / 180.0))
        }

        // Subtle sheet shadow on backing
        ctx.setShadow(offset: CGSize(width: 0, height: -2), blur: 8, color: CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.45))
        ctx.setFillColor(CGColor(srgbRed: 0.92, green: 0.915, blue: 0.90, alpha: 1))
        ctx.fill(sheetRect)
        ctx.setShadow(offset: .zero, blur: 0, color: nil)

        // Clip to sheet rectangle, optionally rotating inner content for "paper-only" comparison
        ctx.clip(to: sheetRect)
        if abs(innerTiltDegrees) > 0.01 {
            ctx.rotate(by: CGFloat(-innerTiltDegrees * .pi / 180.0))
            let innerRect = sheetRect.insetBy(dx: -16, dy: -12)
            ctx.draw(source, in: innerRect)
        } else {
            ctx.draw(source, in: sheetRect)
        }

        // Subtle crisp paper border
        ctx.setStrokeColor(CGColor(srgbRed: 0.72, green: 0.72, blue: 0.70, alpha: 0.9))
        ctx.setLineWidth(1.0)
        ctx.stroke(sheetRect)
        ctx.restoreGState()

        return ctx.makeImage() ?? source
    }

    /// Real pixel-based before/after previews for ESC/I-2 registers that alter tonal curve, compression, color, or resolution.
    public static func renderRegisterPixelPreview(
        kind: ESCI2RegisterInfo.VisualKind,
        inputValue: Int
    ) -> (before: CGImage, beforeLabel: String, after: CGImage, afterLabel: String)? {
        switch kind {
        case .gammaCurve:
            let patch = cropRect(sampleDocument, rect: CGRect(x: 18, y: 18, width: 416, height: 190))
            let linear = applyGammaCurve(patch, exponent: 1.8)
            let gamma22 = applyGammaCurve(patch, exponent: 0.82)
            if inputValue == 3 {
                return (
                    before: patch,
                    beforeLabel: "표준 4 (감마 1.8)",
                    after: linear,
                    afterLabel: "선택 3 (감마 1.0 선형 · 어두움)"
                )
            } else if inputValue == 0x22 {
                return (
                    before: linear,
                    beforeLabel: "감마 1.0 (선형)",
                    after: gamma22,
                    afterLabel: "선택 34 (감마 2.2 · 밝음)"
                )
            } else {
                return (
                    before: linear,
                    beforeLabel: "감마 1.0 (선형 · 어두움)",
                    after: patch,
                    afterLabel: "감마 1.8 (표준 · 자연스러움)"
                )
            }

        case .jpegCompression:
            // Focus on crisp text + red stamp so JPEG mosquito ringing is unmistakable
            let patch = cropRect(sampleDocument, rect: CGRect(x: 18, y: 16, width: 410, height: 146))
            let effectiveQ = (1...100).contains(inputValue) ? inputValue : 92
            let afterImg = simulateJPEG(patch, quality: effectiveQ)
            if effectiveQ >= 60 {
                let lowImg = simulateJPEG(patch, quality: 20)
                return (
                    before: lowImg,
                    beforeLabel: "낮은 품질 (20 · 글자 주변 번짐)",
                    after: afterImg,
                    afterLabel: "현재 품질 (\(effectiveQ) · 선명)"
                )
            } else {
                let highImg = simulateJPEG(patch, quality: 98)
                return (
                    before: highImg,
                    beforeLabel: "최고 품질 (98 · 원본 수준)",
                    after: afterImg,
                    afterLabel: "현재 품질 (\(effectiveQ) · 압축 노이즈)"
                )
            }

        case .colorFormat:
            // Crop showing black text, red form lines, blue handwriting, and red stamp
            let patch = cropRect(sampleDocument, rect: CGRect(x: 18, y: 20, width: 412, height: 244))
            switch inputValue {
            case 0x0808:
                return (
                    before: patch,
                    beforeLabel: "컬러 24bit (1800)",
                    after: VisionProPipeline.convertToGray(patch),
                    afterLabel: "회색조 8bit (2056)"
                )
            case 0x0801:
                let mono = isp.applyCleanBinarization(VisionProPipeline.convertToGray(patch), threshold: 0.5, dpi: sampleDPI)
                return (
                    before: patch,
                    beforeLabel: "컬러 24bit (1800)",
                    after: mono,
                    afterLabel: "흑백 1bit (2049)"
                )
            case 0x0108:
                return (
                    before: patch,
                    beforeLabel: "컬러 24bit (1800)",
                    after: extractSingleChannelGray(patch, channelIndex: 0),
                    afterLabel: "빨강 채널 (264 · 빨간선 제거)"
                )
            case 0x0208:
                return (
                    before: patch,
                    beforeLabel: "컬러 24bit (1800)",
                    after: extractSingleChannelGray(patch, channelIndex: 1),
                    afterLabel: "초록 채널 (520 · 초록선 제거)"
                )
            case 0x0408:
                return (
                    before: patch,
                    beforeLabel: "컬러 24bit (1800)",
                    after: extractSingleChannelGray(patch, channelIndex: 2),
                    afterLabel: "파랑 채널 (1032 · 파란필기 제거)"
                )
            default:
                return (
                    before: VisionProPipeline.convertToGray(patch),
                    beforeLabel: "회색조 8bit (2056)",
                    after: patch,
                    afterLabel: "컬러 24bit (1800 · 권장)"
                )
            }

        case .resolutionDPI:
            // Focus on math formula + fine print line so DPI sharpness is obvious
            let patch = cropRect(sampleDocument, rect: CGRect(x: 20, y: 58, width: 292, height: 84))
            let dpi = (50...600).contains(inputValue) ? inputValue : 300
            if dpi >= 450 {
                return (
                    before: simulateResolution(patch, dpi: 150),
                    beforeLabel: "150 dpi (작은 글씨 흐림)",
                    after: patch,
                    afterLabel: "\(dpi) dpi (작은 글씨 선명)"
                )
            } else {
                return (
                    before: patch,
                    beforeLabel: "600 dpi 기준 (최고 선명도)",
                    after: simulateResolution(patch, dpi: dpi),
                    afterLabel: "\(dpi) dpi 예상 선명도"
                )
            }

        default:
            return nil
        }
    }

    private static func cropRect(_ image: CGImage, rect: CGRect) -> CGImage {
        let clamped = rect.intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
        guard clamped.width >= 16, clamped.height >= 16 else { return image }
        return image.cropping(to: clamped) ?? image
    }

    private static func applyGammaCurve(_ image: CGImage, exponent: Double) -> CGImage {
        guard var buf = VisionProPipeline.rgbaBuffer(image) else { return image }
        var lut = [UInt8](repeating: 0, count: 256)
        for i in 0..<256 {
            let norm = Double(i) / 255.0
            let mapped = pow(norm, exponent)
            lut[i] = UInt8(max(0, min(255, Int((mapped * 255.0).rounded()))))
        }
        let count = buf.width * buf.height
        for i in 0..<count {
            let o = i * 4
            buf.pixels[o] = lut[Int(buf.pixels[o])]
            buf.pixels[o + 1] = lut[Int(buf.pixels[o + 1])]
            buf.pixels[o + 2] = lut[Int(buf.pixels[o + 2])]
        }
        return VisionProPipeline.makeRGBImage(&buf.pixels, width: buf.width, height: buf.height) ?? image
    }

    private static func simulateJPEG(_ image: CGImage, quality: Int) -> CGImage {
        let clamped = max(5, min(100, quality))
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data as CFMutableData, "public.jpeg" as CFString, 1, nil) else {
            return image
        }
        let props: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: Double(clamped) / 100.0
        ]
        CGImageDestinationAddImage(dest, image, props as CFDictionary)
        guard CGImageDestinationFinalize(dest),
              let src = CGImageSourceCreateWithData(data as CFData, nil),
              let decoded = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
            return image
        }
        return decoded
    }

    private static func extractSingleChannelGray(_ image: CGImage, channelIndex: Int) -> CGImage {
        guard var buf = VisionProPipeline.rgbaBuffer(image) else { return image }
        let idx = max(0, min(2, channelIndex))
        let count = buf.width * buf.height
        for i in 0..<count {
            let o = i * 4
            let v = buf.pixels[o + idx]
            buf.pixels[o] = v
            buf.pixels[o + 1] = v
            buf.pixels[o + 2] = v
        }
        return VisionProPipeline.makeRGBImage(&buf.pixels, width: buf.width, height: buf.height) ?? image
    }

    private static func simulateResolution(_ image: CGImage, dpi: Int) -> CGImage {
        let scale: CGFloat
        switch dpi {
        case ..<100: scale = 0.22
        case 100..<180: scale = 0.34
        case 180..<260: scale = 0.48
        case 260..<420: scale = 0.68
        default: return image
        }
        let w = image.width, h = image.height
        let dw = max(12, Int((CGFloat(w) * scale).rounded()))
        let dh = max(12, Int((CGFloat(h) * scale).rounded()))
        let cs = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let info = CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue

        guard let downCtx = CGContext(data: nil, width: dw, height: dh, bitsPerComponent: 8, bytesPerRow: dw * 4, space: cs, bitmapInfo: info) else {
            return image
        }
        downCtx.interpolationQuality = .medium
        downCtx.draw(image, in: CGRect(x: 0, y: 0, width: dw, height: dh))
        guard let small = downCtx.makeImage(),
              let upCtx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: cs, bitmapInfo: info) else {
            return image
        }
        upCtx.interpolationQuality = .low
        upCtx.draw(small, in: CGRect(x: 0, y: 0, width: w, height: h))
        return upCtx.makeImage() ?? image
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

        return OptionPreviewMetrics(
            beforePaperLuma: max(0, min(255, Int(beforePaper.rounded()))),
            afterPaperLuma: max(0, min(255, Int(afterPaper.rounded()))),
            bleedReductionPercent: max(-100, min(100, bleedReduction)),
            textContrastChangePercent: max(-90, min(300, textChange)),
            diagramBoxDelta: max(0, diagramDelta),
            halftoneReductionPercent: max(-100, min(100, halftoneReduction)),
            colorMode: colorMode,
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
        guard let ctx = CGContext(
            data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: cs,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        ) else {
            preconditionFailure("Failed to allocate sRGB bitmap context for OptionPreviewRenderer sample document")
        }
        // CoreGraphics origin is bottom-left; helpers take top-left coordinates.
        func top(_ y: CGFloat) -> CGFloat { CGFloat(h) - y }

        // 1. Realistic DS-785W raw CIS paper: subtle spine shadow on bottom-left (~211) -> natural raw white (~231)
        guard let paper = CGGradient(
            colorsSpace: cs,
            colors: [CGColor(srgbRed: 0.835, green: 0.828, blue: 0.806, alpha: 1),
                     CGColor(srgbRed: 0.912, green: 0.908, blue: 0.894, alpha: 1)] as CFArray,
            locations: [0, 1]
        ) else {
            preconditionFailure("Failed to create sRGB paper gradient for OptionPreviewRenderer sample document")
        }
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
        guard let img = ctx.makeImage() else {
            preconditionFailure("Failed to render OptionPreviewRenderer sample CGImage")
        }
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
