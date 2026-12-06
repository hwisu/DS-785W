import Accelerate
import CoreGraphics
import Foundation
import ScannerDriverKit

/// Finishing stages for `ImageAdjustments`. Shared by the scan pipeline and the before/after preview renderer
/// so previews are pixel-for-pixel what a scan produces.
extension VisionProPipeline {
    // MARK: Buffers

    /// Draws any CGImage into an opaque RGBA8888 buffer (R,G,B,X byte order).
    static func rgbaBuffer(_ image: CGImage) -> (pixels: [UInt8], width: Int, height: Int)? {
        let w = image.width, h = image.height
        guard w > 0, h > 0 else { return nil }
        let count = w * h * 4
        var px = [UInt8](unsafeUninitializedCapacity: count) { _, n in n = count }
        guard let ctx = CGContext(
            data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        ) else { return nil }
        ctx.setBlendMode(.copy)
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return (px, w, h)
    }

    static func makeRGBImage(_ pixels: inout [UInt8], width: Int, height: Int) -> CGImage? {
        guard width > 0, height > 0, pixels.count >= width * height * 4 else { return nil }
        let data = Data(pixels)
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        return CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: width * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
        )
    }

    static func makeGrayImage(_ pixels: inout [UInt8], width: Int, height: Int) -> CGImage? {
        guard width > 0, height > 0, pixels.count >= width * height else { return nil }
        let data = Data(pixels)
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        return CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 8,
            bytesPerRow: width,
            space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
        )
    }

    static func isGrayImage(_ image: CGImage) -> Bool {
        image.colorSpace?.model == .monochrome
    }

    // MARK: Descreening

    /// Removes printed halftone screens (moiré) with a DPI-scaled tent low-pass before any sharpening.
    /// At 300 dpi a 150 lpi screen has a 2 px period, at 600 dpi 4 px; the kernel spans ~1.5 periods.
    public static func descreen(_ image: CGImage, dpi: Int) -> CGImage {
        guard var buf = rgbaBuffer(image) else { return image }
        let k = UInt32(dpi >= 500 ? 7 : (dpi >= 250 ? 5 : 3))
        var out = [UInt8](unsafeUninitializedCapacity: buf.pixels.count) { _, n in n = buf.pixels.count }
        let rowBytes = buf.width * 4
        buf.pixels.withUnsafeMutableBytes { src in
            out.withUnsafeMutableBytes { dst in
                var s = vImage_Buffer(data: src.baseAddress, height: vImagePixelCount(buf.height), width: vImagePixelCount(buf.width), rowBytes: rowBytes)
                var d = vImage_Buffer(data: dst.baseAddress, height: vImagePixelCount(buf.height), width: vImagePixelCount(buf.width), rowBytes: rowBytes)
                _ = vImageTentConvolve_ARGB8888(&s, &d, nil, 0, 0, k, k, nil, vImage_Flags(kvImageEdgeExtend))
            }
        }
        return makeRGBImage(&out, width: buf.width, height: buf.height) ?? image
    }

    // MARK: Color dropout / enhancement

    /// Color -> gray using a single channel (dropout) or the darker of the other two (enhancement).
    /// Dropout red: red ink has a high R value, so the R channel renders it white (form lines disappear).
    /// Enhance red: min(G, B) renders red ink dark (red stamps/annotations become bold).
    public static func channelMixToGray(
        _ image: CGImage,
        dropout: ImageAdjustments.ColorChannel,
        enhance: ImageAdjustments.ColorChannel
    ) -> CGImage {
        guard dropout != .none || enhance != .none, !isGrayImage(image), let buf = rgbaBuffer(image) else { return image }
        let n = buf.width * buf.height
        var gray = [UInt8](unsafeUninitializedCapacity: n) { _, c in c = n }
        buf.pixels.withUnsafeBufferPointer { src in
            gray.withUnsafeMutableBufferPointer { dst in
                guard let s = src.baseAddress, let d = dst.baseAddress else { return }
                for i in 0..<n {
                    let r = s[i * 4], g = s[i * 4 + 1], b = s[i * 4 + 2]
                    switch dropout {
                    case .red: d[i] = r
                    case .green: d[i] = g
                    case .blue: d[i] = b
                    case .none:
                        switch enhance {
                        case .red: d[i] = min(g, b)
                        case .green: d[i] = min(r, b)
                        case .blue: d[i] = min(r, g)
                        case .none: d[i] = UInt8((77 * Int(r) + 150 * Int(g) + 29 * Int(b) + 128) >> 8)
                        }
                    }
                }
            }
        }
        return makeGrayImage(&gray, width: buf.width, height: buf.height) ?? image
    }

    /// Direct 1-pass luminance conversion into a zero-copy `DeviceGray` buffer (1/5 memory vs intermediate 4-byte RGBA).
    public static func convertToGray(_ image: CGImage) -> CGImage {
        guard !isGrayImage(image) else { return image }
        let w = image.width, h = image.height
        let byteCount = w * h
        guard w > 0, h > 0, let raw = malloc(byteCount) else { return image }
        guard let ctx = CGContext(
            data: raw,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: w,
            space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGImageAlphaInfo.none.rawValue
        ) else {
            free(raw)
            return image
        }
        ctx.setBlendMode(.copy)
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let provider = CGDataProvider(
            dataInfo: nil,
            data: raw,
            size: byteCount,
            releaseData: { _, data, _ in free(UnsafeMutableRawPointer(mutating: data)) }
        ), let out = CGImage(
            width: w,
            height: h,
            bitsPerComponent: 8,
            bitsPerPixel: 8,
            bytesPerRow: w,
            space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
        ) else {
            free(raw)
            return image
        }
        return out
    }

    // MARK: Brightness / contrast / gamma

    public static func applyToneCurve(_ image: CGImage, lut: [UInt8]) -> CGImage {
        guard lut.count == 256 else { return image }
        if isGrayImage(image) {
            let w = image.width, h = image.height
            var gray = [UInt8](unsafeUninitializedCapacity: w * h) { _, c in c = w * h }
            guard let ctx = CGContext(data: &gray, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return image }
            ctx.setBlendMode(.copy)
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            for i in 0..<(w * h) { gray[i] = lut[Int(gray[i])] }
            return makeGrayImage(&gray, width: w, height: h) ?? image
        }
        guard var buf = rgbaBuffer(image) else { return image }
        let identity = (0..<256).map { UInt8($0) }
        buf.pixels.withUnsafeMutableBytes { raw in
            var src = vImage_Buffer(data: raw.baseAddress, height: vImagePixelCount(buf.height), width: vImagePixelCount(buf.width), rowBytes: buf.width * 4)
            var dst = src // in-place lookup is supported
            // Byte order R,G,B,X maps to vImage's A,R,G,B table slots
            _ = vImageTableLookUp_ARGB8888(&src, &dst, lut, lut, lut, identity, vImage_Flags(kvImageNoFlags))
        }
        return makeRGBImage(&buf.pixels, width: buf.width, height: buf.height) ?? image
    }

    // MARK: Edge fill

    /// Paints a solid border of `px` pixels (white or black), clamped to a quarter of the shorter side.
    public static func applyEdgeFill(_ image: CGImage, px: Int, black: Bool) -> CGImage {
        let w = image.width, h = image.height
        let b = max(0, min(px, min(w, h) / 4))
        guard b > 0 else { return image }
        let gray = isGrayImage(image)
        guard let ctx = CGContext(
            data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
            space: gray ? CGColorSpaceCreateDeviceGray() : (CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()),
            bitmapInfo: gray ? CGImageAlphaInfo.none.rawValue : CGImageAlphaInfo.noneSkipLast.rawValue
        ) else { return image }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        let v: CGFloat = black ? 0 : 1
        ctx.setFillColor(gray ? CGColor(gray: v, alpha: 1) : CGColor(red: v, green: v, blue: v, alpha: 1))
        ctx.fill([
            CGRect(x: 0, y: 0, width: w, height: b),
            CGRect(x: 0, y: h - b, width: w, height: b),
            CGRect(x: 0, y: 0, width: b, height: h),
            CGRect(x: w - b, y: 0, width: b, height: h)
        ])
        return ctx.makeImage() ?? image
    }

    // MARK: Combined finishing pass (after ISP, before OCR / binarization)

    /// Applies channel mixing (gray/B&W output), tone curve and user edge fill in the scan's canonical order.
    static func applyFinishingAdjustments(
        _ image: CGImage,
        adjustments adj: ImageAdjustments,
        finalColorMode: ScanColorMode,
        dpi: Int
    ) -> CGImage {
        var out = image
        let grayOutput = finalColorMode == .grayscale8 || finalColorMode == .mono1
        if grayOutput, adj.hasChannelMix {
            out = channelMixToGray(out, dropout: adj.dropout, enhance: adj.colorEnhance)
        }
        if adj.hasToneCurve {
            out = applyToneCurve(out, lut: adj.toneCurveLUT())
        }
        if adj.edgeFill != .none {
            let px = Int((adj.edgeFillMm * Double(max(50, dpi)) / 25.4).rounded())
            out = applyEdgeFill(out, px: px, black: adj.edgeFill == .black)
        }
        return out
    }
}
