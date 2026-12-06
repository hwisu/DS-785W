import Accelerate
import CoreGraphics
import Foundation
import ScannerDriverKit

/// SIMD Lanczos image resampler owned by `DocumentScanPipeline` (keeping `Accelerate` out of `ScannerDriverKit`).
public enum ImageResampler {
    /// High-quality SIMD Lanczos resampling (vImage `kvImageHighQualityResampling`) for 600 -> 1200 dpi output.
    /// Preserves 8-bit 1-channel `DeviceGray` via `vImageScale_Planar8` (1/4 memory & 4x faster for grayscale/B&W).
    public static func resampleLanczos(_ image: CGImage, scaleX: Double, scaleY: Double) -> CGImage {
        guard abs(scaleX - 1.0) > 0.001 || abs(scaleY - 1.0) > 0.001 else { return image }
        let dstW = max(1, Int((Double(image.width) * scaleX).rounded()))
        let dstH = max(1, Int((Double(image.height) * scaleY).rounded()))

        if image.colorSpace?.model == .monochrome {
            var grayFormat = vImage_CGImageFormat(
                bitsPerComponent: 8,
                bitsPerPixel: 8,
                colorSpace: Unmanaged.passRetained(CGColorSpaceCreateDeviceGray()),
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                version: 0,
                decode: nil,
                renderingIntent: .defaultIntent
            )
            defer { grayFormat.colorSpace.release() }

            var srcBuf = vImage_Buffer()
            guard vImageBuffer_InitWithCGImage(&srcBuf, &grayFormat, nil, image, vImage_Flags(kvImageNoFlags)) == kvImageNoError else {
                return fallbackCGContextScale(image, width: dstW, height: dstH)
            }
            defer { free(srcBuf.data) }

            var dstBuf = vImage_Buffer()
            guard vImageBuffer_Init(&dstBuf, vImagePixelCount(dstH), vImagePixelCount(dstW), 8, vImage_Flags(kvImageNoFlags)) == kvImageNoError else {
                return fallbackCGContextScale(image, width: dstW, height: dstH)
            }

            let err = vImageScale_Planar8(&srcBuf, &dstBuf, nil, vImage_Flags(kvImageHighQualityResampling))
            guard err == kvImageNoError else {
                free(dstBuf.data)
                return fallbackCGContextScale(image, width: dstW, height: dstH)
            }
            var createErr: vImage_Error = kvImageNoError
            guard let scaled = vImageCreateCGImageFromBuffer(
                &dstBuf,
                &grayFormat,
                nil,
                nil,
                vImage_Flags(kvImageNoAllocate),
                &createErr
            )?.takeRetainedValue() else {
                free(dstBuf.data)
                return fallbackCGContextScale(image, width: dstW, height: dstH)
            }
            return scaled
        }

        // Opaque XRGB (`noneSkipFirst`): scanned pages have no alpha, so JPEG/PDF writers skip alpha handling.
        var format = vImage_CGImageFormat(
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            colorSpace: Unmanaged.passRetained(CGColorSpaceCreateDeviceRGB()),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Big.rawValue),
            version: 0,
            decode: nil,
            renderingIntent: .defaultIntent
        )
        defer { format.colorSpace.release() }

        var srcBuf = vImage_Buffer()
        guard vImageBuffer_InitWithCGImage(&srcBuf, &format, nil, image, vImage_Flags(kvImageNoFlags)) == kvImageNoError else {
            return fallbackCGContextScale(image, width: dstW, height: dstH)
        }
        defer { free(srcBuf.data) }

        var dstBuf = vImage_Buffer()
        guard vImageBuffer_Init(&dstBuf, vImagePixelCount(dstH), vImagePixelCount(dstW), 32, vImage_Flags(kvImageNoFlags)) == kvImageNoError else {
            return fallbackCGContextScale(image, width: dstW, height: dstH)
        }

        let err = vImageScale_ARGB8888(&srcBuf, &dstBuf, nil, vImage_Flags(kvImageHighQualityResampling))
        guard err == kvImageNoError else {
            free(dstBuf.data)
            return fallbackCGContextScale(image, width: dstW, height: dstH)
        }
        // `kvImageNoAllocate`: the CGImage adopts `dstBuf.data` (freed with `free()` when released) instead of
        // copying it, avoiding a second ~400 MB buffer for a 1200 dpi page.
        var createErr: vImage_Error = kvImageNoError
        guard let scaled = vImageCreateCGImageFromBuffer(
            &dstBuf,
            &format,
            nil,
            nil,
            vImage_Flags(kvImageNoAllocate),
            &createErr
        )?.takeRetainedValue() else {
            free(dstBuf.data)
            return fallbackCGContextScale(image, width: dstW, height: dstH)
        }
        return scaled
    }

    private static func fallbackCGContextScale(_ image: CGImage, width: Int, height: Int) -> CGImage {
        let isGray = image.colorSpace?.model == .monochrome
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: isGray ? width : 0,
            space: isGray ? CGColorSpaceCreateDeviceGray() : CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: isGray ? CGImageAlphaInfo.none.rawValue : CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return image
        }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return ctx.makeImage() ?? image
    }
}

public extension ESCI2Session {
    /// Backward-compatible forwarding helper to `ImageResampler.resampleLanczos(_:scaleX:scaleY:)`.
    static func resampleLanczos(_ image: CGImage, scaleX: Double, scaleY: Double) -> CGImage {
        ImageResampler.resampleLanczos(image, scaleX: scaleX, scaleY: scaleY)
    }
}
