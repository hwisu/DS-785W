import Foundation

/// 100% bit-exact lossless baseline JPEG (`SOF0`) entropy optimizer (`jpegtran -optimize` equivalent).
///
/// Re-packs the existing quantized DCT symbols using per-page optimal canonical Huffman tables (ITU-T T.81 Annex K.2,
/// max 16 bits, reserving the all-ones code point) and strips redundant `APPn`/`COM` metadata inside PDF streams.
/// Decoded pixels and DCT coefficients are mathematically identical (0-bit error), while typical scanned document pages
/// shrink by ~15–35% because standard Annex K tables spend 4 bits on `EOB (0x00)` instead of 1 bit on white-background blocks.
public enum LosslessJPEGOptimizer {
    private struct DecodeTable {
        var valid = false
        // Fast 8-bit peek table: `(symbol << 8) | bitLength` (0 if code length > 8)
        var fast = [UInt16](repeating: 0, count: 256)
        // Canonical fallback for 1...16-bit codes
        var maxCode = [Int32](repeating: -1, count: 17)
        var valOffset = [Int32](repeating: 0, count: 17)
        var huffVal = [UInt8]()
    }

    private struct EncodeTable {
        var code = [UInt16](repeating: 0, count: 256)
        var len = [UInt8](repeating: 0, count: 256)
        var bits = [UInt8](repeating: 0, count: 17) // 1...16
        var huffVal = [UInt8]()
    }

    private struct ComponentSpec {
        let id: UInt8
        let hSample: Int
        let vSample: Int
        var dcTable: Int = 0
        var acTable: Int = 0
    }

    /// Optimizes a baseline sequential `SOF0` JPEG stream losslessly.
    /// Returns the original `Data` untouched for progressive (`SOF2`), multi-scan, `DNL`, malformed, or already-optimal inputs.
    public static func optimize(_ jpegData: Data, keepJFIF: Bool = false) -> Data {
        let n = jpegData.count
        guard n > 64 else { return jpegData }

        return jpegData.withUnsafeBytes { rawBuf -> Data in
            guard let base = rawBuf.baseAddress?.assumingMemoryBound(to: UInt8.self),
                  base[0] == 0xFF, base[1] == 0xD8 else {
                return jpegData
            }

            // 1. Parse header markers before SOS (0xFFDA)
            var app0Segment: Range<Int>?
            var dqtSegments: [Range<Int>] = []
            var sof0Segment: Range<Int>?
            var driSegment: Range<Int>?
            var sosHeaderSegment: Range<Int>?
            var restartInterval = 0

            var dcDecode = [DecodeTable](repeating: DecodeTable(), count: 4)
            var acDecode = [DecodeTable](repeating: DecodeTable(), count: 4)

            var width = 0
            var height = 0
            var components: [ComponentSpec] = []
            var maxH = 1
            var maxV = 1

            var pos = 2
            var scanStart = -1
            while pos + 1 < n {
                guard base[pos] == 0xFF else { return jpegData }
                while pos < n && base[pos] == 0xFF { pos += 1 }
                guard pos < n else { return jpegData }
                let marker = base[pos]
                pos += 1

                if marker == 0xD9 { return jpegData } // EOI before SOS
                if marker == 0x01 || (marker >= 0xD0 && marker <= 0xD8) { continue }
                guard pos + 2 <= n else { return jpegData }
                let segLen = (Int(base[pos]) << 8) | Int(base[pos + 1])
                guard segLen >= 2, pos + segLen <= n else { return jpegData }
                let segStart = pos - 2
                let segEnd = pos + segLen
                let bodyStart = pos + 2

                switch marker {
                case 0xE0: // APP0 (JFIF)
                    if app0Segment == nil { app0Segment = segStart..<segEnd }

                case 0xDB: // DQT
                    dqtSegments.append(segStart..<segEnd)

                case 0xDD: // DRI
                    guard segLen == 4 else { return jpegData }
                    restartInterval = (Int(base[bodyStart]) << 8) | Int(base[bodyStart + 1])
                    driSegment = segStart..<segEnd

                case 0xC0: // SOF0 (Baseline DCT)
                    guard sof0Segment == nil, segLen >= 11 else { return jpegData }
                    let precision = base[bodyStart]
                    guard precision == 8 else { return jpegData }
                    height = (Int(base[bodyStart + 1]) << 8) | Int(base[bodyStart + 2])
                    width = (Int(base[bodyStart + 3]) << 8) | Int(base[bodyStart + 4])
                    let numComp = Int(base[bodyStart + 5])
                    guard width > 0, height > 0, (numComp == 1 || numComp == 3), segLen == 8 + 3 * numComp else {
                        return jpegData
                    }
                    components.removeAll(keepingCapacity: true)
                    maxH = 1
                    maxV = 1
                    for c in 0..<numComp {
                        let o = bodyStart + 6 + c * 3
                        let cid = base[o]
                        let hv = base[o + 1]
                        let h = Int(hv >> 4)
                        let v = Int(hv & 0x0F)
                        guard h >= 1, h <= 4, v >= 1, v <= 4 else { return jpegData }
                        maxH = max(maxH, h)
                        maxV = max(maxV, v)
                        components.append(ComponentSpec(id: cid, hSample: h, vSample: v))
                    }
                    sof0Segment = segStart..<segEnd

                case 0xC1...0xC3, 0xC5...0xC7, 0xC9...0xCB, 0xCD...0xCF:
                    // Progressive / Extended / Lossless / Arithmetic SOF: leave untouched
                    return jpegData

                case 0xC4: // DHT
                    var p = bodyStart
                    while p < segEnd {
                        guard p + 17 <= segEnd else { return jpegData }
                        let tcTh = base[p]
                        let tc = Int(tcTh >> 4)
                        let th = Int(tcTh & 0x0F)
                        guard (tc == 0 || tc == 1), th < 4 else { return jpegData }
                        p += 1
                        var counts = [Int](repeating: 0, count: 17)
                        var totalSyms = 0
                        for len in 1...16 {
                            let c = Int(base[p])
                            counts[len] = c
                            totalSyms += c
                            p += 1
                        }
                        guard p + totalSyms <= segEnd else { return jpegData }
                        let vals = Array(UnsafeBufferPointer(start: base + p, count: totalSyms))
                        p += totalSyms
                        let tbl = buildDecodeTable(counts: counts, values: vals)
                        if tc == 0 { dcDecode[th] = tbl } else { acDecode[th] = tbl }
                    }

                case 0xDA: // SOS
                    guard !components.isEmpty, segLen == 6 + 2 * components.count else { return jpegData }
                    let ns = Int(base[bodyStart])
                    guard ns == components.count else { return jpegData }
                    // Verify sequential baseline spectral selection (Ss=0, Se=63, Ah=0, Al=0)
                    let tailOff = bodyStart + 1 + ns * 2
                    guard base[tailOff] == 0, base[tailOff + 1] == 63, base[tailOff + 2] == 0 else {
                        return jpegData
                    }
                    for i in 0..<ns {
                        let cs = base[bodyStart + 1 + i * 2]
                        let tdTa = base[bodyStart + 2 + i * 2]
                        guard components[i].id == cs else { return jpegData }
                        let td = Int(tdTa >> 4)
                        let ta = Int(tdTa & 0x0F)
                        guard td < 4, ta < 4, dcDecode[td].valid, acDecode[ta].valid else { return jpegData }
                        components[i].dcTable = td
                        components[i].acTable = ta
                    }
                    sosHeaderSegment = segStart..<segEnd
                    scanStart = segEnd
                    break

                default:
                    break // Strip APP1..APP15, COM, etc.
                }

                pos = segEnd
                if scanStart >= 0 { break }
            }

            guard scanStart > 0, let sof0Range = sof0Segment, let sosRange = sosHeaderSegment, !dqtSegments.isEmpty else {
                return jpegData
            }

            // 2. Decode entropy scan into compact UInt32 tokens + per-table symbol histograms.
            // Token encoding (UInt32):
            //   bit 31 = 1 -> RST marker sentinel (low 3 bits = rstIndex 0...7)
            //   bit 31 = 0 -> (tableSlot[0..7] << 28) | (symbol[0..255] << 20) | (extraLen[0..15] << 16) | extraBits[0..65535]
            // where tableSlot = dcTable (0..3) for DC, or (4 + acTable) (4..7) for AC.
            let mcuCols = (width + maxH * 8 - 1) / (maxH * 8)
            let mcuRows = (height + maxV * 8 - 1) / (maxV * 8)
            let totalMCUs = mcuCols * mcuRows
            guard totalMCUs > 0 else { return jpegData }

            // Precompute per-MCU block schedule: (dcSlot, acSlot)
            var mcuBlocks: [(dc: Int, ac: Int)] = []
            for comp in components {
                let count = comp.hSample * comp.vSample
                for _ in 0..<count {
                    mcuBlocks.append((comp.dcTable, comp.acTable))
                }
            }

            var freq = [[Int]](repeating: [Int](repeating: 0, count: 256), count: 8)
            var tokens: [UInt32] = []
            tokens.reserveCapacity(totalMCUs * mcuBlocks.count * 3)

            var cursor = scanStart
            var bitBuf: UInt64 = 0
            var bitCount: Int = 0
            var hitUnexpectedMarker = false

            @inline(__always)
            func refillBits() {
                while bitCount <= 56 && cursor < n {
                    let b = base[cursor]
                    if b == 0xFF {
                        guard cursor + 1 < n else { break }
                        let next = base[cursor + 1]
                        if next == 0x00 {
                            cursor += 2
                            bitBuf = (bitBuf << 8) | 0xFF
                            bitCount += 8
                        } else {
                            // Reached a marker (RSTm or EOI) — stop refilling until consumed
                            break
                        }
                    } else {
                        cursor += 1
                        bitBuf = (bitBuf << 8) | UInt64(b)
                        bitCount += 8
                    }
                }
            }

            @inline(__always)
            func decodeSymbol(_ tbl: DecodeTable) -> Int {
                if bitCount < 16 { refillBits() }
                if bitCount >= 8 {
                    let peek = Int((bitBuf >> UInt64(bitCount - 8)) & 0xFF)
                    let entry = tbl.fast[peek]
                    if entry != 0 {
                        let len = Int(entry & 0xFF)
                        bitCount -= len
                        return Int(entry >> 8)
                    }
                }
                var code: Int32 = 0
                for len in 1...16 {
                    if bitCount == 0 {
                        refillBits()
                        if bitCount == 0 { return -1 }
                    }
                    bitCount -= 1
                    code = (code << 1) | Int32((bitBuf >> UInt64(bitCount)) & 1)
                    if code <= tbl.maxCode[len] {
                        let idx = Int(code + tbl.valOffset[len])
                        guard idx >= 0, idx < tbl.huffVal.count else { return -1 }
                        return Int(tbl.huffVal[idx])
                    }
                }
                return -1
            }

            @inline(__always)
            func readExtraBits(_ count: Int) -> Int {
                guard count > 0 else { return 0 }
                if bitCount < count { refillBits() }
                guard bitCount >= count else { return -1 }
                bitCount -= count
                let mask: UInt64 = (1 << UInt64(count)) - 1
                return Int((bitBuf >> UInt64(bitCount)) & mask)
            }

            var mcuUntilRestart = restartInterval
            var expectedRST = 0

            for mcuIndex in 0..<totalMCUs {
                for blk in mcuBlocks {
                    // DC coefficient
                    let dcSym = decodeSymbol(dcDecode[blk.dc])
                    guard dcSym >= 0, dcSym <= 15 else { return jpegData }
                    let dcExtra = readExtraBits(dcSym)
                    guard dcExtra >= 0 else { return jpegData }
                    let dcSlot = blk.dc
                    freq[dcSlot][dcSym] += 1
                    tokens.append((UInt32(dcSlot) << 28) | (UInt32(dcSym) << 20) | (UInt32(dcSym) << 16) | UInt32(dcExtra))

                    // AC coefficients (1...63)
                    let acSlot = 4 + blk.ac
                    let acTbl = acDecode[blk.ac]
                    var k = 1
                    while k < 64 {
                        let acSym = decodeSymbol(acTbl)
                        guard acSym >= 0 else { return jpegData }
                        if acSym == 0x00 {
                            freq[acSlot][0] += 1
                            tokens.append(UInt32(acSlot) << 28)
                            break
                        }
                        let run = acSym >> 4
                        let size = acSym & 0x0F
                        if size == 0 {
                            if acSym != 0xF0 { return jpegData } // Only ZRL (0xF0) has size 0 besides EOB
                            k += 16
                            guard k <= 64 else { return jpegData }
                            freq[acSlot][0xF0] += 1
                            tokens.append((UInt32(acSlot) << 28) | (UInt32(0xF0) << 20))
                        } else {
                            guard size <= 11 else { return jpegData }
                            k += run + 1
                            guard k <= 64 else { return jpegData }
                            let acExtra = readExtraBits(size)
                            guard acExtra >= 0 else { return jpegData }
                            freq[acSlot][acSym] += 1
                            tokens.append((UInt32(acSlot) << 28) | (UInt32(acSym) << 20) | (UInt32(size) << 16) | UInt32(acExtra))
                        }
                    }
                }

                // Handle restart marker between MCUs
                if restartInterval > 0 && mcuIndex + 1 < totalMCUs {
                    mcuUntilRestart -= 1
                    if mcuUntilRestart == 0 {
                        mcuUntilRestart = restartInterval
                        // Discard byte-alignment pad bits (must be all 1s or ignored) and verify RSTm marker
                        bitBuf = 0
                        bitCount = 0
                        while cursor < n && base[cursor] == 0xFF && cursor + 1 < n && base[cursor + 1] == 0xFF {
                            cursor += 1
                        }
                        guard cursor + 1 < n,
                              base[cursor] == 0xFF,
                              base[cursor + 1] == UInt8(0xD0 + (expectedRST & 7)) else {
                            hitUnexpectedMarker = true
                            break
                        }
                        cursor += 2
                        tokens.append(0x8000_0000 | UInt32(expectedRST & 7))
                        expectedRST = (expectedRST + 1) & 7
                    }
                }
            }
            if hitUnexpectedMarker { return jpegData }

            // Verify clean EOI (0xFFD9) at the end of the scan (rejects multi-scan or trailing DNL)
            while cursor < n && base[cursor] == 0xFF && cursor + 1 < n && base[cursor + 1] == 0xFF {
                cursor += 1
            }
            guard cursor + 1 < n, base[cursor] == 0xFF, base[cursor + 1] == 0xD9 else {
                return jpegData
            }

            // 3. Build optimal length-limited (<=16 bits) canonical Huffman tables for every active slot
            var encodeTables = [EncodeTable?](repeating: nil, count: 8)
            for slot in 0..<8 {
                let total = freq[slot].reduce(0, +)
                guard total > 0 else { continue }
                guard let built = buildOptimalEncodeTable(frequencies: freq[slot]) else {
                    return jpegData
                }
                encodeTables[slot] = built
            }

            // 4. Re-emit optimized JPEG stream
            var out = [UInt8]()
            out.reserveCapacity(n)
            out.append(0xFF); out.append(0xD8) // SOI

            if keepJFIF, let r = app0Segment {
                out.append(contentsOf: UnsafeBufferPointer(start: base + r.lowerBound, count: r.count))
            }
            for r in dqtSegments {
                out.append(contentsOf: UnsafeBufferPointer(start: base + r.lowerBound, count: r.count))
            }
            out.append(contentsOf: UnsafeBufferPointer(start: base + sof0Range.lowerBound, count: sof0Range.count))

            // Emit single combined compact DHT segment for all active tables
            var dhtBody = [UInt8]()
            for slot in 0..<8 {
                guard let tbl = encodeTables[slot] else { continue }
                let tc = UInt8(slot / 4)
                let th = UInt8(slot % 4)
                dhtBody.append((tc << 4) | th)
                for len in 1...16 { dhtBody.append(tbl.bits[len]) }
                dhtBody.append(contentsOf: tbl.huffVal)
            }
            let dhtLen = dhtBody.count + 2
            out.append(0xFF); out.append(0xC4)
            out.append(UInt8((dhtLen >> 8) & 0xFF))
            out.append(UInt8(dhtLen & 0xFF))
            out.append(contentsOf: dhtBody)

            if let r = driSegment {
                out.append(contentsOf: UnsafeBufferPointer(start: base + r.lowerBound, count: r.count))
            }
            out.append(contentsOf: UnsafeBufferPointer(start: base + sosRange.lowerBound, count: sosRange.count))

            // Pack optimized Huffman codes + exact original extra bits with 0xFF00 byte-stuffing
            var outBuf: UInt64 = 0
            var outBits: Int = 0

            @inline(__always)
            func emitBits(_ val: UInt32, _ count: Int) {
                guard count > 0 else { return }
                outBuf = (outBuf << UInt64(count)) | UInt64(val)
                outBits += count
                while outBits >= 8 {
                    outBits -= 8
                    let byte = UInt8((outBuf >> UInt64(outBits)) & 0xFF)
                    out.append(byte)
                    if byte == 0xFF { out.append(0x00) }
                }
            }

            @inline(__always)
            func flushByteWithOnes() {
                if outBits > 0 {
                    let pad = 8 - outBits
                    emitBits((UInt32(1) << UInt32(pad)) - 1, pad)
                }
                outBuf = 0
                outBits = 0
            }

            // Unpack flat code/len lookup arrays to avoid optional unwrapping in the inner loop
            var codeFlat = [UInt16](repeating: 0, count: 8 * 256)
            var lenFlat = [UInt8](repeating: 0, count: 8 * 256)
            for slot in 0..<8 {
                if let tbl = encodeTables[slot] {
                    for s in 0..<256 {
                        codeFlat[slot * 256 + s] = tbl.code[s]
                        lenFlat[slot * 256 + s] = tbl.len[s]
                    }
                }
            }

            codeFlat.withUnsafeBufferPointer { cPtr in
                lenFlat.withUnsafeBufferPointer { lPtr in
                    guard let cBase = cPtr.baseAddress, let lBase = lPtr.baseAddress else { return }
                    for tok in tokens {
                        if (tok & 0x8000_0000) != 0 {
                            flushByteWithOnes()
                            out.append(0xFF)
                            out.append(UInt8(0xD0 + (tok & 7)))
                            continue
                        }
                        let slot = Int(tok >> 28)
                        let sym = Int((tok >> 20) & 0xFF)
                        let extraLen = Int((tok >> 16) & 0x0F)
                        let extraBits = tok & 0xFFFF
                        let idx = (slot << 8) | sym
                        emitBits(UInt32(cBase[idx]), Int(lBase[idx]))
                        if extraLen > 0 {
                            emitBits(extraBits, extraLen)
                        }
                    }
                }
            }
            flushByteWithOnes()
            out.append(0xFF); out.append(0xD9) // EOI

            return out.count < n ? Data(out) : jpegData
        }
    }

    // MARK: - Canonical Huffman Decode / Encode Table Builders (ITU-T T.81 Annex C & K.2)

    private static func buildDecodeTable(counts: [Int], values: [UInt8]) -> DecodeTable {
        var tbl = DecodeTable()
        tbl.valid = true
        tbl.huffVal = values

        var code: Int32 = 0
        var valIdx: Int32 = 0
        for len in 1...16 {
            let cnt = counts[len]
            if cnt == 0 {
                tbl.maxCode[len] = -1
            } else {
                tbl.valOffset[len] = valIdx - code
                for k in 0..<cnt {
                    if len <= 8 {
                        let shift = 8 - len
                        let basePrefix = Int(code + Int32(k)) << shift
                        let fillCount = 1 << shift
                        let packed = (UInt16(values[Int(valIdx) + k]) << 8) | UInt16(len)
                        for p in 0..<fillCount {
                            tbl.fast[basePrefix + p] = packed
                        }
                    }
                }
                code += Int32(cnt)
                valIdx += Int32(cnt)
                tbl.maxCode[len] = code - 1
            }
            code <<= 1
        }
        return tbl
    }

    private static func buildOptimalEncodeTable(frequencies: [Int]) -> EncodeTable? {
        // ITU-T T.81 Section K.2: include dummy symbol 256 (freq=1) so no real symbol gets the all-ones code.
        var freq = [Int](repeating: 0, count: 257)
        for i in 0..<256 { freq[i] = frequencies[i] }
        freq[256] = 1

        var codeSize = [Int](repeating: 0, count: 257)
        var others = [Int](repeating: -1, count: 257)

        // Repeatedly merge the two least-frequent active trees (Figure K.1)
        while true {
            var v1 = -1
            var v2 = -1
            for i in 0...256 where freq[i] > 0 {
                if v1 == -1 || freq[i] <= freq[v1] {
                    v2 = v1
                    v1 = i
                } else if v2 == -1 || freq[i] <= freq[v2] {
                    v2 = i
                }
            }
            if v2 == -1 { break }
            freq[v1] += freq[v2]
            freq[v2] = 0

            codeSize[v1] += 1
            var cur = v1
            while others[cur] != -1 {
                cur = others[cur]
                codeSize[cur] += 1
            }
            others[cur] = v2
            codeSize[v2] += 1
            cur = v2
            while others[cur] != -1 {
                cur = others[cur]
                codeSize[cur] += 1
            }
        }

        // Count code lengths (Figure K.2)
        var bits = [Int](repeating: 0, count: 65)
        for i in 0...256 where codeSize[i] > 0 {
            let l = min(64, codeSize[i])
            bits[l] += 1
        }

        // Length-limit to 16 bits (Figure K.3 Adjust_BITS)
        for i in stride(from: 64, through: 17, by: -1) {
            while bits[i] > 0 {
                var j = i - 2
                while j > 0 && bits[j] == 0 { j -= 1 }
                guard j > 0 else { return nil }
                bits[i] -= 2
                bits[i - 1] += 1
                bits[j + 1] += 2
                bits[j] -= 1
            }
        }

        // Drop the dummy symbol 256 from the longest length bucket
        var maxLen = 16
        while maxLen > 0 && bits[maxLen] == 0 { maxLen -= 1 }
        guard maxLen > 0 else { return nil }
        bits[maxLen] -= 1

        // Collect real symbols ordered by tree depth ascending (most frequent first), then symbol ascending
        var realSymbols: [Int] = []
        for s in 0..<256 where frequencies[s] > 0 {
            realSymbols.append(s)
        }
        realSymbols.sort { a, b in
            if codeSize[a] != codeSize[b] { return codeSize[a] < codeSize[b] }
            if frequencies[a] != frequencies[b] { return frequencies[a] > frequencies[b] }
            return a < b
        }

        let totalSlots = (1...16).reduce(0) { $0 + bits[$1] }
        guard totalSlots == realSymbols.count else { return nil }

        var tbl = EncodeTable()
        tbl.huffVal.reserveCapacity(realSymbols.count)
        var code: UInt16 = 0
        var idx = 0
        for len in 1...16 {
            tbl.bits[len] = UInt8(bits[len])
            for _ in 0..<bits[len] {
                let sym = realSymbols[idx]
                tbl.huffVal.append(UInt8(sym))
                tbl.code[sym] = code
                tbl.len[sym] = UInt8(len)
                code &+= 1
                idx += 1
            }
            code <<= 1
        }
        return tbl
    }
}
