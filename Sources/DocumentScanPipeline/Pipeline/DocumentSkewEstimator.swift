import CoreGraphics
import Foundation
import ScannerDriverKit

/// Result of paper-and-content skew estimation. Positive radians = sheet rotated counter-clockwise on screen.
public struct DocumentSkewEstimate: Sendable, Equatable {
    public enum Source: String, Sendable {
        /// Two or more physical sheet edges agree (paper skew).
        case paperEdges
        /// A single reliable sheet edge, refined by text-line projection (paper + content skew).
        case paperEdgeRefinedByText
        /// No usable sheet edge; text-line projection profile only (content skew).
        case textLines
    }

    public let radians: Double
    public let source: Source

    public var degrees: Double { radians * 180.0 / .pi }
}

/// Clean-room document deskew estimators.
///
/// Behavior mirrors the "paper skew / paper and content skew" correction modes found in commercial ADF scanner
/// drivers, implemented independently from public literature:
/// - Sub-pixel boundary localization + Theil-Sen robust line regression (*Theil 1950; Sen, JASA 1968*) on each of the
///   four backing-to-sheet transitions, followed by inlier least-squares refinement.
/// - Projection-profile text-line alignment (*Postl, ICPR 1986; Bloomberg, Kopec & Dasari, SPIE 1995*) that maximizes the
///   energy of adjacent-row differences of the rotated ink histogram.
extension VisionProPipeline {
    struct PaperEdgeSkewFit {
        let radians: Double
        let agreeingEdges: Int
        let totalEdges: Int
    }

    /// Combined estimator: physical paper edges first; text lines refine or substitute when edges are insufficient.
    public static func estimateDocumentSkew(
        rawImage: CGImage,
        croppedImage: CGImage,
        platenBG: PlatenBGLevel?
    ) -> DocumentSkewEstimate? {
        let deg = Double.pi / 180.0
        if let fit = paperEdgeSkewFit(rawImage, platenBG: platenBG) {
            if fit.agreeingEdges >= 2 {
                if let content = estimateContentSkewProjection(
                    croppedImage,
                    centerRadians: fit.radians,
                    halfRangeRadians: 0.5 * deg
                ), content.confidence >= 1.6 {
                    return DocumentSkewEstimate(radians: content.radians, source: .paperEdgeRefinedByText)
                }
                return DocumentSkewEstimate(radians: fit.radians, source: .paperEdges)
            }
            if let content = estimateContentSkewProjection(
                croppedImage,
                centerRadians: fit.radians,
                halfRangeRadians: 0.8 * deg
            ), content.confidence >= 1.35 {
                return DocumentSkewEstimate(radians: content.radians, source: .paperEdgeRefinedByText)
            }
            return DocumentSkewEstimate(radians: fit.radians, source: .paperEdges)
        }
        if let content = estimateContentSkewProjection(croppedImage, centerRadians: 0, halfRangeRadians: 5.0 * deg),
           content.confidence >= 1.5 {
            return DocumentSkewEstimate(radians: content.radians, source: .textLines)
        }
        return nil
    }

    /// Paper-edge skew only (radians, positive = counter-clockwise). `nil` when no sheet edge can be fitted.
    public static func estimatePlatenPaperEdgeSkew(_ image: CGImage, platenBG: PlatenBGLevel? = nil) -> Double? {
        paperEdgeSkewFit(image, platenBG: platenBG)?.radians
    }

    // MARK: - Paper edge fitting

    static func paperEdgeSkewFit(_ image: CGImage, platenBG: PlatenBGLevel?) -> PaperEdgeSkewFit? {
        let sw = min(1200, image.width)
        let sh = max(64, min(3200, Int((Double(image.height) * Double(sw) / Double(max(1, image.width))).rounded())))
        guard sw >= 100, sh >= 100 else { return nil }

        var luma = [UInt8](repeating: 0, count: sw * sh)
        guard let ctx = CGContext(
            data: &luma,
            width: sw,
            height: sh,
            bitsPerComponent: 8,
            bytesPerRow: sw,
            space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGImageAlphaInfo.none.rawValue
        ) else {
            return nil
        }
        // Area-averaging downsample: cheaper than `.high` and preserves sub-pixel edge position (box filtering is linear)
        ctx.interpolationQuality = .medium
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: sw, height: sh))

        // Digital 0xFF length-padding rows appended after the trailing edge carry no geometric information.
        var rowIsPad = [Bool](repeating: false, count: sh)
        let padStep = max(1, sw / 96)
        for y in 0..<sh {
            var lo: UInt8 = 255
            var hi: UInt8 = 0
            var x = 0
            while x < sw {
                let v = luma[y * sw + x]
                lo = min(lo, v)
                hi = max(hi, v)
                x += padStep
            }
            rowIsPad[y] = lo >= 250 && hi - lo <= 3
        }

        // Backing (ADF platen) reflectance: measure perimeter first so gamma-1.8 (`UG18`) platen levels
        // override linear (`UG10`) hardware hints whenever the perimeter shows a clean uniform backing band.
        var perim: [UInt8] = []
        for x in stride(from: 0, to: sw, by: 2) {
            for y in [0, 1, sh - 2, sh - 1] where !rowIsPad[y] {
                perim.append(luma[y * sw + x])
            }
        }
        for y in stride(from: 0, to: sh, by: 2) where !rowIsPad[y] {
            for x in [0, 1, sw - 2, sw - 1] {
                perim.append(luma[y * sw + x])
            }
        }
        let bgLevel: Double
        if perim.count >= 32 {
            perim.sort()
            let perimMed = Int(perim[perim.count / 2])
            let perimIQR = Int(perim[(perim.count * 3) / 4]) - Int(perim[perim.count / 4])
            if let bg = platenBG {
                if perimIQR <= 24 && perimMed <= 190 && abs(perimMed - Int(bg.lumaCenter)) > 24 {
                    bgLevel = Double(perimMed)
                } else {
                    bgLevel = Double(bg.lumaCenter)
                }
            } else {
                bgLevel = Double(perimMed)
            }
        } else if let bg = platenBG {
            bgLevel = Double(bg.lumaCenter)
        } else {
            return nil
        }

        // Paper reflectance: median of all pixels clearly brighter than the backing. Works for any sheet size/position
        // (a 55 mm card at the top of a 15" window covers only ~6% of the frame, so a fixed center window would miss it).
        var brighter: [UInt8] = []
        var sampled = 0
        let bgCut = Int(bgLevel.rounded()) + 40
        for y in stride(from: 0, to: sh, by: 3) where !rowIsPad[y] {
            for x in stride(from: 0, to: sw, by: 3) {
                sampled += 1
                let v = luma[y * sw + x]
                if Int(v) >= bgCut { brighter.append(v) }
            }
        }
        guard sampled > 0, brighter.count >= max(32, sampled / 200) else { return nil }
        brighter.sort()
        let paperLevel = Double(brighter[brighter.count / 2])
        guard paperLevel - bgLevel >= 35 else { return nil }

        let thresholdD = (bgLevel + paperLevel) * 0.5
        let t = UInt8(clamping: Int(thresholdD.rounded()))

        // Rough sheet extent
        var firstY = -1, lastY = -1
        let minRowHits = max(4, sw / 40)
        for y in 0..<sh where !rowIsPad[y] {
            var hits = 0
            var x = 0
            while x < sw {
                if luma[y * sw + x] >= t { hits += 1 }
                x += 2
            }
            if hits * 2 >= minRowHits {
                if firstY < 0 { firstY = y }
                lastY = y
            }
        }
        guard firstY >= 0, lastY - firstY >= 24 else { return nil }

        var firstX = -1, lastX = -1
        let minColHits = max(4, (lastY - firstY) / 40)
        for x in 0..<sw {
            var hits = 0
            var y = firstY
            while y <= lastY {
                if !rowIsPad[y], luma[y * sw + x] >= t { hits += 1 }
                y += 2
            }
            if hits * 2 >= minColHits {
                if firstX < 0 { firstX = x }
                lastX = x
            }
        }
        guard firstX >= 0, lastX - firstX >= 24 else { return nil }

        @inline(__always) func L(_ x: Int, _ y: Int) -> UInt8 { luma[y * sw + x] }
        @inline(__always) func subpixel(_ outside: UInt8, _ inside: UInt8) -> Double {
            let d = Double(inside) - Double(outside)
            guard d > 0.5 else { return 0.5 }
            return max(0.0, min(1.0, (thresholdD - Double(outside)) / d))
        }

        // Sample the central 76% of each edge (excludes rounded / dog-eared corners and corner cast shadows)
        let ySpan = lastY - firstY
        let yA = firstY + ySpan * 12 / 100
        let yB = lastY - ySpan * 12 / 100
        let yStep = max(1, (yB - yA) / 320)
        let xSpan = lastX - firstX
        let xA = firstX + xSpan * 12 / 100
        let xB = lastX - xSpan * 12 / 100
        let xStep = max(1, (xB - xA) / 320)

        var left: [(u: Double, v: Double)] = []
        var right: [(u: Double, v: Double)] = []
        var top: [(u: Double, v: Double)] = []
        var bottom: [(u: Double, v: Double)] = []

        var y = yA
        while y <= yB {
            if !rowIsPad[y] {
                if L(0, y) < t, L(1, y) < t {
                    var x = 2
                    while x < sw - 3 {
                        if L(x, y) >= t, L(x + 1, y) >= t, L(x + 2, y) >= t {
                            left.append((Double(y), Double(x - 1) + subpixel(L(x - 1, y), L(x, y))))
                            break
                        }
                        x += 1
                    }
                }
                if L(sw - 1, y) < t, L(sw - 2, y) < t {
                    var x = sw - 3
                    while x > 2 {
                        if L(x, y) >= t, L(x - 1, y) >= t, L(x - 2, y) >= t {
                            right.append((Double(y), Double(x + 1) - subpixel(L(x + 1, y), L(x, y))))
                            break
                        }
                        x -= 1
                    }
                }
            }
            y += yStep
        }

        // Bottom scanning starts at the last real (non-padding) row
        var yBottomStart = sh - 1
        while yBottomStart > lastY, rowIsPad[yBottomStart] { yBottomStart -= 1 }

        var x = xA
        while x <= xB {
            if !rowIsPad[0], !rowIsPad[1], L(x, 0) < t, L(x, 1) < t {
                var yy = 2
                while yy < sh - 3 {
                    if !rowIsPad[yy], L(x, yy) >= t, L(x, yy + 1) >= t, L(x, yy + 2) >= t {
                        top.append((Double(x), Double(yy - 1) + subpixel(L(x, yy - 1), L(x, yy))))
                        break
                    }
                    yy += 1
                }
            }
            if yBottomStart >= 4, L(x, yBottomStart) < t, L(x, yBottomStart - 1) < t {
                var yy = yBottomStart - 2
                while yy > 2 {
                    if L(x, yy) >= t, L(x, yy - 1) >= t, L(x, yy - 2) >= t {
                        bottom.append((Double(x), Double(yy + 1) - subpixel(L(x, yy + 1), L(x, yy))))
                        break
                    }
                    yy -= 1
                }
            }
            x += xStep
        }

        let scaleX = Double(image.width) / Double(sw)
        let scaleY = Double(image.height) / Double(sh)
        var candidates: [(angle: Double, weight: Double)] = []

        // Vertical edges: x = a + b*y  -> angle = atan(dx/dy)
        for pts in [left, right] {
            if let fit = robustLineFit(pts) {
                candidates.append((atan(fit.slope * scaleX / scaleY), Double(fit.inliers) * fit.span * scaleY))
            }
        }
        // Horizontal edges: y = a + b*x (y grows downward) -> CCW rotation gives negative slope
        for pts in [top, bottom] {
            if let fit = robustLineFit(pts) {
                candidates.append((-atan(fit.slope * scaleY / scaleX), Double(fit.inliers) * fit.span * scaleX))
            }
        }
        let maxRad = 0.22
        candidates = candidates.filter { abs($0.angle) < maxRad }
        guard !candidates.isEmpty else { return nil }

        // Weighted median across edges, then weighted mean of edges agreeing within 0.3 degrees
        let sorted = candidates.sorted { $0.angle < $1.angle }
        let totalW = sorted.reduce(0.0) { $0 + $1.weight }
        var acc = 0.0
        var median = sorted[0].angle
        for c in sorted {
            acc += c.weight
            if acc >= totalW * 0.5 {
                median = c.angle
                break
            }
        }
        let agreeTol = 0.3 * .pi / 180.0
        let agreeing = sorted.filter { abs($0.angle - median) <= agreeTol }
        let wSum = agreeing.reduce(0.0) { $0 + $1.weight }
        guard wSum > 0 else { return nil }
        let angle = agreeing.reduce(0.0) { $0 + $1.angle * $1.weight } / wSum
        return PaperEdgeSkewFit(radians: angle, agreeingEdges: agreeing.count, totalEdges: candidates.count)
    }

    /// Theil-Sen median slope with inlier least-squares refinement. Points must be ordered by `u`.
    static func robustLineFit(_ pts: [(u: Double, v: Double)]) -> (slope: Double, inliers: Int, span: Double)? {
        let n = pts.count
        guard n >= 16, let uMin = pts.first?.u, let uMax = pts.last?.u else { return nil }
        let span = uMax - uMin
        guard span >= 20 else { return nil }

        var slopes: [Double] = []
        slopes.reserveCapacity(min(n * n / 2, 16_000))
        let minDu = span * 0.2
        let step = max(1, n / 140)
        var i = 0
        while i < n {
            var j = i + 1
            while j < n {
                let du = pts[j].u - pts[i].u
                if du >= minDu {
                    slopes.append((pts[j].v - pts[i].v) / du)
                }
                j += step
            }
            i += step
        }
        guard slopes.count >= 8 else { return nil }
        slopes.sort()
        let b0 = slopes[slopes.count / 2]
        var intercepts = pts.map { $0.v - b0 * $0.u }
        intercepts.sort()
        let a0 = intercepts[n / 2]

        var m = 0.0, su = 0.0, sv = 0.0, suu = 0.0, suv = 0.0
        for p in pts where abs(p.v - (a0 + b0 * p.u)) <= 1.25 {
            m += 1
            su += p.u
            sv += p.v
            suu += p.u * p.u
            suv += p.u * p.v
        }
        guard m >= max(12.0, Double(n) * 0.45) else { return nil }
        let denom = m * suu - su * su
        guard abs(denom) > 1e-9 else { return nil }
        let b = (m * suv - su * sv) / denom
        return (b, Int(m), span)
    }

    // MARK: - Text-line projection profile

    /// Projection-profile content skew (radians, positive = counter-clockwise) with a peak-sharpness confidence
    /// (`best / median` profile energy; ~1.0 for photos or blank pages, >1.5 for regular text blocks).
    public static func estimateContentSkewProjection(
        _ image: CGImage,
        centerRadians: Double = 0,
        halfRangeRadians: Double = 5.0 * .pi / 180.0
    ) -> (radians: Double, confidence: Double)? {
        let maxDim = 1600.0
        let s = min(1.0, maxDim / Double(max(image.width, image.height)))
        let w = max(32, Int((Double(image.width) * s).rounded()))
        let h = max(32, Int((Double(image.height) * s).rounded()))
        var gray = [UInt8](repeating: 255, count: w * h)
        guard let ctx = CGContext(
            data: &gray,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: w,
            space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGImageAlphaInfo.none.rawValue
        ) else {
            return nil
        }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))

        var hist = [Int](repeating: 0, count: 256)
        for v in gray { hist[Int(v)] += 1 }
        var cum = 0
        var paperLevel = 255
        for level in 0..<256 {
            cum += hist[level]
            if cum >= gray.count * 8 / 10 {
                paperLevel = level
                break
            }
        }
        let darkCut = min(150, paperLevel - 70)
        guard darkCut > 30 else { return nil }

        let x0 = w * 6 / 100, x1 = w - w * 6 / 100
        let y0 = h * 6 / 100, y1 = h - h * 6 / 100
        var xs: [Float] = []
        var ys: [Float] = []
        var inspected = 0
        let hx = Float(w) * 0.5, hy = Float(h) * 0.5
        for y in y0..<y1 {
            let row = y * w
            for x in x0..<x1 {
                inspected += 1
                if Int(gray[row + x]) < darkCut {
                    xs.append(Float(x) - hx)
                    ys.append(Float(y) - hy)
                }
            }
        }
        guard xs.count >= 1200, inspected > 0, xs.count * 100 < inspected * 30 else { return nil }
        if xs.count > 160_000 {
            let k = xs.count / 160_000 + 1
            xs = stride(from: 0, to: xs.count, by: k).map { xs[$0] }
            ys = stride(from: 0, to: ys.count, by: k).map { ys[$0] }
        }

        let binCount = w + h + 4
        let offset = Float(binCount / 2)
        var bins = [Float](repeating: 0, count: binCount)
        func energy(_ theta: Double) -> Double {
            for i in 0..<binCount { bins[i] = 0 }
            let sn = Float(sin(theta)), cs = Float(cos(theta))
            for i in 0..<xs.count {
                let idx = Int(xs[i] * sn + ys[i] * cs + offset)
                if idx >= 0 && idx < binCount { bins[idx] += 1 }
            }
            var e: Double = 0
            for i in 1..<binCount {
                let d = Double(bins[i] - bins[i - 1])
                e += d * d
            }
            return e
        }

        let deg = Double.pi / 180.0
        let coarseStep = 0.1 * deg
        var coarse: [(Double, Double)] = []
        var theta = centerRadians - halfRangeRadians
        while theta <= centerRadians + halfRangeRadians + 1e-9 {
            coarse.append((theta, energy(theta)))
            theta += coarseStep
        }
        guard coarse.count >= 3, let bestCoarse = coarse.max(by: { $0.1 < $1.1 }) else { return nil }

        var best = bestCoarse
        var f = bestCoarse.0 - 0.12 * deg
        while f <= bestCoarse.0 + 0.12 * deg + 1e-9 {
            let e = energy(f)
            if e > best.1 { best = (f, e) }
            f += 0.02 * deg
        }

        let energies = coarse.map(\.1).sorted()
        let medianEnergy = max(1e-9, energies[energies.count / 2])
        return (best.0, best.1 / medianEnergy)
    }
}
