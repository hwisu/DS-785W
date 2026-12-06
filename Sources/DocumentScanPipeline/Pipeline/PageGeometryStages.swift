import CoreGraphics
import Foundation
import ScannerDriverKit
import Vision

/// Page-level geometry options: punch-hole removal and automatic 90°-step rotation.
extension VisionProPipeline {
    // MARK: - Punch hole removal

    /// Finds punch holes near the sheet edges and fills them with the surrounding paper tone.
    ///
    /// Through a hole the scanner sees the ADF backing, so a hole is a solid, round, mid-gray disk (not black ink)
    /// of 4–10 mm diameter whose center lies within ~30 mm of an edge. Detection runs on a 75 dpi luma copy:
    /// dark-vs-paper mask → connected components → size, roundness (fill ratio ≈ π/4 of its bounding box),
    /// aspect and mean-tone tests. Rings (stamps), glyphs, rules and photos fail at least one test.
    /// Returns the cleaned image and the number of holes filled.
    public static func removePunchHoles(_ image: CGImage, dpi: Int) -> (image: CGImage, holes: Int) {
        let w = image.width, h = image.height
        let scale = min(1.0, 75.0 / Double(max(75, dpi)))
        let sw = max(16, Int((Double(w) * scale).rounded()))
        let sh = max(16, Int((Double(h) * scale).rounded()))
        var luma = [UInt8](repeating: 255, count: sw * sh)
        guard let ctx = CGContext(data: &luma, width: sw, height: sh, bitsPerComponent: 8, bytesPerRow: sw,
                                  space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else {
            return (image, 0)
        }
        ctx.interpolationQuality = .medium
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: sw, height: sh))

        // Paper level = 75th percentile (robust to text, which is a small fraction of a page)
        var hist = [Int](repeating: 0, count: 256)
        for v in luma { hist[Int(v)] += 1 }
        var acc = 0, paper = 255
        for level in 0..<256 {
            acc += hist[level]
            if acc >= luma.count * 3 / 4 { paper = level; break }
        }
        guard paper >= 150 else { return (image, 0) } // dark/photo page: don't guess

        let pxPerMm = 75.0 / 25.4
        let band = Int(30.0 * pxPerMm)
        let dMin = 4.0 * pxPerMm, dMax = 10.0 * pxPerMm
        let darkCut = paper - 40

        var visited = [Bool](repeating: false, count: sw * sh)
        var holes: [(cx: Double, cy: Double, r: Double)] = []
        var stack: [Int] = []

        @inline(__always) func inBand(_ x: Int, _ y: Int) -> Bool {
            x < band || y < band || x >= sw - band || y >= sh - band
        }

        for start in 0..<(sw * sh) where !visited[start] {
            let sx = start % sw, sy = start / sw
            guard inBand(sx, sy), Int(luma[start]) < darkCut else { continue }
            // Flood fill (4-connected)
            var minX = sx, maxX = sx, minY = sy, maxY = sy, area = 0, sum = 0
            stack.removeAll(keepingCapacity: true)
            stack.append(start)
            visited[start] = true
            var tooBig = false
            while let p = stack.popLast() {
                let x = p % sw, y = p / sw
                area += 1
                sum += Int(luma[p])
                minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
                if maxX - minX > Int(dMax * 1.6) || maxY - minY > Int(dMax * 1.6) { tooBig = true }
                for (nx, ny) in [(x - 1, y), (x + 1, y), (x, y - 1), (x, y + 1)] where nx >= 0 && ny >= 0 && nx < sw && ny < sh {
                    let q = ny * sw + nx
                    if !visited[q] && Int(luma[q]) < darkCut {
                        visited[q] = true
                        stack.append(q)
                    }
                }
            }
            guard !tooBig else { continue }
            let bw = Double(maxX - minX + 1), bh = Double(maxY - minY + 1)
            guard bw >= dMin, bh >= dMin, bw <= dMax, bh <= dMax else { continue }
            let aspect = bw / bh
            guard aspect > 0.75, aspect < 1.33 else { continue }
            let fill = Double(area) / (bw * bh)
            guard fill > 0.66, fill < 0.90 else { continue }        // disk ≈ 0.785; squares ≈ 1.0; rings ≪ 0.66
            let meanTone = Double(sum) / Double(area)
            guard meanTone > 60 else { continue }                    // backing gray, not black ink
            let cx = (Double(minX + maxX) + 1) / 2, cy = (Double(minY + maxY) + 1) / 2
            guard inBand(Int(cx), Int(cy)) else { continue }
            holes.append((cx / scale, cy / scale, (bw + bh) / 4 / scale))
        }
        guard !holes.isEmpty, var buf = rgbaBuffer(image) else { return (image, 0) }

        // Fill each hole (+ shadow rim) with the median color of a surrounding paper ring
        for hole in holes {
            let rFill = hole.r * 1.18 + 2
            var rs: [UInt8] = [], gs: [UInt8] = [], bs: [UInt8] = []
            for k in 0..<96 {
                let a = Double(k) / 96.0 * 2 * .pi
                for rr in [hole.r * 1.45, hole.r * 1.75] {
                    let x = Int(hole.cx + cos(a) * rr), y = Int(hole.cy + sin(a) * rr)
                    guard x >= 0, y >= 0, x < w, y < h else { continue }
                    let o = (y * w + x) * 4
                    rs.append(buf.pixels[o]); gs.append(buf.pixels[o + 1]); bs.append(buf.pixels[o + 2])
                }
            }
            guard rs.count >= 16 else { continue }
            rs.sort(); gs.sort(); bs.sort()
            let fr = rs[rs.count / 2], fg = gs[gs.count / 2], fb = bs[bs.count / 2]
            let y0 = max(0, Int(hole.cy - rFill)), y1 = min(h - 1, Int(hole.cy + rFill))
            let x0 = max(0, Int(hole.cx - rFill)), x1 = min(w - 1, Int(hole.cx + rFill))
            let r2 = rFill * rFill
            guard y0 <= y1, x0 <= x1 else { continue }
            for y in y0...y1 {
                let dy = Double(y) + 0.5 - hole.cy
                for x in x0...x1 {
                    let dx = Double(x) + 0.5 - hole.cx
                    if dx * dx + dy * dy <= r2 {
                        let o = (y * w + x) * 4
                        buf.pixels[o] = fr; buf.pixels[o + 1] = fg; buf.pixels[o + 2] = fb
                    }
                }
            }
        }
        return (makeRGBImage(&buf.pixels, width: w, height: h) ?? image, holes.count)
    }

    // MARK: - Automatic rotation (text orientation)

    /// Pure-CPU text-line axis detector: returns `false` for horizontal text lines (0°/180°),
    /// `true` for vertical rotated text lines (90°/270°), or `nil` when blank or ambiguous.
    public static func detectTextLineAxisIsVertical(_ image: CGImage) -> Bool? {
        let maxDim = 800.0
        let scale = min(1.0, maxDim / Double(max(1, max(image.width, image.height))))
        let sw = max(1, Int((Double(image.width) * scale).rounded()))
        let sh = max(1, Int((Double(image.height) * scale).rounded()))
        guard sw >= 32, sh >= 32 else { return nil }

        var luma = [UInt8](repeating: 255, count: sw * sh)
        guard let ctx = CGContext(
            data: &luma, width: sw, height: sh, bitsPerComponent: 8, bytesPerRow: sw,
            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
        ) else {
            return nil
        }
        ctx.interpolationQuality = .medium
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: sw, height: sh))

        // Estimate 75th-percentile paper background luma
        var hist = [Int](repeating: 0, count: 256)
        for v in luma { hist[Int(v)] += 1 }
        var acc = 0, paper = 255
        for level in 0..<256 {
            acc += hist[level]
            if acc >= luma.count * 3 / 4 { paper = level; break }
        }
        guard paper >= 140 else { return nil }

        let x0 = max(1, sw * 6 / 100)
        let x1 = min(sw - 1, sw - x0)
        let y0 = max(1, sh * 6 / 100)
        let y1 = min(sh - 1, sh - y0)
        let xSpan = x1 - x0
        let ySpan = y1 - y0
        guard xSpan >= 16, ySpan >= 16 else { return nil }

        let cut = paper - 28
        var rowInk = [Double](repeating: 0.0, count: ySpan)
        var colInk = [Double](repeating: 0.0, count: xSpan)
        let invX = 1.0 / Double(xSpan)
        let invY = 1.0 / Double(ySpan)
        var totalRowInk = 0.0

        for y in y0..<y1 {
            let rowBase = y * sw
            var rSum = 0
            for x in x0..<x1 {
                let ink = cut - Int(luma[rowBase + x])
                if ink > 0 {
                    rSum += ink
                    colInk[x - x0] += Double(ink)
                }
            }
            let rMean = Double(rSum) * invX
            rowInk[y - y0] = rMean
            totalRowInk += rMean
        }
        for i in 0..<xSpan {
            colInk[i] *= invY
        }

        // Blank or near-blank page
        guard totalRowInk / Double(ySpan) >= 0.12 else { return nil }

        var hEnergySum = 0.0
        for i in 0..<(ySpan - 1) {
            let d = rowInk[i + 1] - rowInk[i]
            hEnergySum += d * d
        }
        var vEnergySum = 0.0
        for i in 0..<(xSpan - 1) {
            let d = colInk[i + 1] - colInk[i]
            vEnergySum += d * d
        }
        let hEnergy = hEnergySum / Double(ySpan - 1)
        let vEnergy = vEnergySum / Double(xSpan - 1)

        if hEnergy >= vEnergy * 1.8 && hEnergy > 0.4 { return false }
        if vEnergy >= hEnergy * 1.8 && vEnergy > 0.4 { return true }
        return nil
    }

    /// Scores a recognized OCR text line for uprightness. Heavily weights valid Hangul/CJK syllables and clean
    /// alphabetic words while rejecting mixed alphanumeric/symbol gibberish commonly produced on upside-down text.
    public static func scoreRecognizedCandidateForRotation(_ text: String, confidence: Float) -> Double {
        guard confidence >= 0.35 else { return 0.0 }
        let trimPunct = CharacterSet(charactersIn: ".,:;!?()[]{}\"'·-")
        let tokens = text.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }
        var weightSum = 0.0

        for token in tokens {
            var cjkCount = 0
            for scalar in token.unicodeScalars {
                let v = scalar.value
                if (0xAC00...0xD7A3).contains(v)
                    || (0x3130...0x318F).contains(v)
                    || (0x3040...0x30FF).contains(v)
                    || (0x4E00...0x9FFF).contains(v) {
                    cjkCount += 1
                }
            }
            if cjkCount > 0 {
                weightSum += Double(cjkCount) * 2.5
                continue
            }

            let trimmed = token.trimmingCharacters(in: trimPunct)
            let scalars = Array(trimmed.unicodeScalars)
            guard scalars.count >= 2 else { continue }
            let allASCIILetters = scalars.allSatisfy { s in
                (0x41...0x5A).contains(s.value) || (0x61...0x7A).contains(s.value)
            }
            if allASCIILetters {
                weightSum += Double(scalars.count) * 1.0
                continue
            }
            let allASCIIDigits = scalars.allSatisfy { s in
                (0x30...0x39).contains(s.value)
            }
            if allASCIIDigits {
                weightSum += Double(scalars.count) * 0.35
            }
        }

        let c = Double(confidence)
        return weightSum * c * c
    }

    /// Clockwise rotation (0, 90, 180, 270) that makes the page's text upright, or 0 when unsure.
    /// Uses a fast CPU text-line axis pre-filter (cutting 4 candidates to 2 on most documents), then runs
    /// accurate Apple Vision OCR (`ko-KR`/`en-US`/`ja-JP`) on `rotateQuarterTurns`-oriented ~960 px thumbnails.
    public static func detectUprightRotation(_ image: CGImage, languages: [String] = ["ko-KR", "en-US", "ja-JP"]) -> Int {
        let maxDim = 960.0
        let s = min(1.0, maxDim / Double(max(1, max(image.width, image.height))))
        let small: CGImage = {
            guard s < 1.0 else { return image }
            let sw = max(32, Int((Double(image.width) * s).rounded()))
            let sh = max(32, Int((Double(image.height) * s).rounded()))
            guard let ctx = CGContext(
                data: nil, width: sw, height: sh, bitsPerComponent: 8, bytesPerRow: sw,
                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
            ) else {
                return image
            }
            ctx.interpolationQuality = .medium
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: sw, height: sh))
            return ctx.makeImage() ?? image
        }()

        if isBlankPage(small) { return 0 }

        let axisVertical = detectTextLineAxisIsVertical(small)
        let candidates: [Int]
        switch axisVertical {
        case false: candidates = [0, 180]
        case true: candidates = [90, 270]
        case nil: candidates = [0, 90, 180, 270]
        }

        let validLangs = languages.filter { supportedLanguagesCache.contains($0) }
        var scores: [(rotation: Int, score: Double)] = []
        scores.reserveCapacity(candidates.count)

        for deg in candidates {
            let oriented = (deg == 0) ? small : rotateQuarterTurns(small, clockwiseDegrees: deg)
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = true
            if !validLangs.isEmpty {
                request.recognitionLanguages = validLangs
            }
            let handler = VNImageRequestHandler(cgImage: oriented, orientation: .up, options: [:])
            do {
                try handler.perform([request])
            } catch {
                // Gracefully no-op if Vision cannot allocate CVPixelBuffer (e.g. sandboxed test environment).
                return 0
            }
            let score = (request.results ?? []).reduce(0.0) { acc, obs in
                guard let top = obs.topCandidates(1).first else { return acc }
                return acc + scoreRecognizedCandidateForRotation(top.string, confidence: top.confidence)
            }
            scores.append((deg, score))
        }

        let sorted = scores.sorted { $0.score > $1.score }
        guard let best = sorted.first, best.score >= 8.0 else { return 0 }
        let runnerUp = sorted.count > 1 ? sorted[1].score : 0.0
        guard best.score >= runnerUp * 1.5 else { return 0 }
        return best.rotation
    }

    /// Rotates by a multiple of 90° clockwise (exact, no interpolation).
    public static func rotateQuarterTurns(_ image: CGImage, clockwiseDegrees: Int) -> CGImage {
        let deg = ((clockwiseDegrees % 360) + 360) % 360
        guard deg != 0 else { return image }
        let w = image.width, h = image.height
        let (nw, nh) = (deg == 180) ? (w, h) : (h, w)
        let gray = isGrayImage(image)
        guard let ctx = CGContext(
            data: nil, width: nw, height: nh, bitsPerComponent: 8, bytesPerRow: 0,
            space: gray ? CGColorSpaceCreateDeviceGray() : (CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()),
            bitmapInfo: gray ? CGImageAlphaInfo.none.rawValue : CGImageAlphaInfo.noneSkipLast.rawValue
        ) else { return image }
        ctx.interpolationQuality = .none
        switch deg {
        case 90:
            ctx.translateBy(x: 0, y: CGFloat(w))
            ctx.rotate(by: -.pi / 2)
        case 180:
            ctx.translateBy(x: CGFloat(w), y: CGFloat(h))
            ctx.rotate(by: .pi)
        default: // 270
            ctx.translateBy(x: CGFloat(h), y: 0)
            ctx.rotate(by: .pi / 2)
        }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage() ?? image
    }
}
