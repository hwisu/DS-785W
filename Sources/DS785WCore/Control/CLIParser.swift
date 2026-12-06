import DocumentScanPipeline
import Foundation
import CoreGraphics
import ImageIO
import ScannerDriverKit

public enum DS785WCLIVersion {
    public static let current = "1.3.0"
}

/// Structured command-line arguments with strict separation between boolean flags and key-value options
/// so boolean flags (e.g. `--usb`) never accidentally swallow positional arguments (`hq-1200`, filenames).
public struct CLIArguments: Sendable, Equatable {
    public var command: String
    public var positional: [String]
    public var flags: Set<String>
    public var values: [String: String]

    public init(
        command: String = "help",
        positional: [String] = [],
        flags: Set<String> = [],
        values: [String: String] = [:]
    ) {
        self.command = command
        self.positional = positional
        self.flags = flags
        self.values = values
    }

    /// Flags that never take a separate following value token.
    public static let booleanFlags: Set<String> = [
        "usb", "wifi", "escl", "mac-isp", "hw-isp", "raw",
        "simplex", "duplex", "ocr", "no-ocr", "skip-blank", "keep-blank",
        "auto-rotate", "no-auto-rotate", "punch-holes", "no-punch-holes",
        "descreen", "no-descreen", "open", "no-open",
        "json", "live", "hidden", "maintenance", "auto-scan",
        "help", "version", "quiet"
    ]

    public static func parse(_ args: [String]) -> CLIArguments {
        var parsed = CLIArguments(command: "help")
        guard args.count > 1 else { return parsed }

        var index = 1
        let first = args[1]
        if first == "-h" || first == "--help" || first == "help" {
            parsed.command = "help"
            parsed.flags.insert("help")
            return parsed
        }
        if first == "-v" || first == "--version" || first == "version" {
            parsed.command = "version"
            parsed.flags.insert("version")
            return parsed
        }
        if first.hasPrefix("-") {
            // Sensible default: `ds785w -o ~/Desktop/out.pdf` or `ds785w --usb` runs `scan` directly.
            parsed.command = "scan"
        } else {
            parsed.command = first
            index = 2
        }

        while index < args.count {
            let arg = args[index]
            if arg == "--" {
                parsed.positional.append(contentsOf: args[(index + 1)...])
                break
            }
            if arg.hasPrefix("--") {
                let raw = String(arg.dropFirst(2))
                if let eq = raw.firstIndex(of: "=") {
                    let key = String(raw[..<eq])
                    let val = String(raw[raw.index(after: eq)...])
                    parsed.values[key] = val
                    index += 1
                } else if booleanFlags.contains(raw) {
                    parsed.flags.insert(raw)
                    index += 1
                } else if index + 1 < args.count {
                    parsed.values[raw] = args[index + 1]
                    index += 2
                } else {
                    parsed.flags.insert(raw)
                    index += 1
                }
            } else if arg.hasPrefix("-"), arg.count == 2 {
                let short = arg.dropFirst()
                switch short {
                case "h":
                    parsed.flags.insert("help")
                    index += 1
                case "v":
                    parsed.flags.insert("version")
                    index += 1
                case "j":
                    parsed.flags.insert("json")
                    index += 1
                case "q":
                    parsed.flags.insert("quiet")
                    index += 1
                case "o":
                    if index + 1 < args.count {
                        parsed.values["out"] = args[index + 1]
                        index += 2
                    } else {
                        index += 1
                    }
                case "m":
                    if index + 1 < args.count {
                        parsed.values["mode"] = args[index + 1]
                        index += 2
                    } else {
                        index += 1
                    }
                case "c":
                    if index + 1 < args.count {
                        parsed.values["color"] = args[index + 1]
                        index += 2
                    } else {
                        index += 1
                    }
                case "d":
                    if index + 1 < args.count {
                        parsed.values["dpi"] = args[index + 1]
                        index += 2
                    } else {
                        index += 1
                    }
                case "f":
                    if index + 1 < args.count {
                        parsed.values["format"] = args[index + 1]
                        index += 2
                    } else {
                        index += 1
                    }
                default:
                    parsed.positional.append(arg)
                    index += 1
                }
            } else {
                parsed.positional.append(arg)
                index += 1
            }
        }

        if parsed.flags.contains("help") {
            parsed.command = "help"
        } else if parsed.flags.contains("version") {
            parsed.command = "version"
        }
        return parsed
    }
}

public enum CLIParser {
    /// Resolves the base preset for `scan`, `fast`, or `hq` commands.
    public static func resolvePreset(args: CLIArguments, config: DS785WAppConfig) throws -> ScanPreset {
        let requestedID: String
        if args.command == "fast" {
            requestedID = "fast-300"
        } else if args.command == "hq" {
            requestedID = "hq-600"
        } else {
            let candidate = args.values["mode"] ?? args.values["preset"] ?? args.positional.first ?? config.defaultPresetID
            switch candidate.lowercased() {
            case "fast", "fast-300", "300":
                requestedID = "fast-300"
            case "hq", "hq-600", "600", "hq-1200", "1200", "high":
                requestedID = "hq-600"
            default:
                requestedID = candidate
            }
        }

        if let found = config.presets.first(where: { $0.id == requestedID }) {
            return found
        }
        if requestedID == "hq-600", let legacyFound = config.presets.first(where: { $0.id == "hq-1200" }) {
            return legacyFound
        }
        if let builtIn = ScanPreset.builtInDefaults.first(where: { $0.id == requestedID }) {
            return builtIn
        }
        throw DS785WBridgeError.scanFailed(
            message: "프리셋을 찾을 수 없습니다: '\(requestedID)'. `ds785w presets`로 목록을 확인하거나 fast / hq 를 사용하세요."
        )
    }

    /// Applies CLI scan, image optimization, OCR, and output destination flags onto `base`.
    public static func applyOverrides(_ args: CLIArguments, to base: ScanPreset) throws -> ScanPreset {
        var preset = base

        if let modeVal = args.values["mode"]?.lowercased() {
            switch modeVal {
            case "fast", "fast-300", "300":
                if let def = ScanPreset.builtInDefaults.first(where: { $0.id == "fast-300" }) {
                    preset = def
                }
            case "hq", "hq-600", "600", "hq-1200", "1200", "high":
                if let def = ScanPreset.builtInDefaults.first(where: { $0.id == "hq-600" }) {
                    preset = def
                }
            default:
                break
            }
        }

        if let dpiRaw = args.values["dpi"] {
            guard let dpi = Int(dpiRaw) else {
                throw DS785WBridgeError.scanFailed(message: "잘못된 --dpi 값입니다: \(dpiRaw)")
            }
            preset.scanParameters.dpi = min(
                DS785WConstants.maxUpscaledResolution,
                max(DS785WConstants.minResolution, dpi)
            )
        }

        if args.flags.contains("mac-isp") {
            preset.scanParameters.pipelineMode = .macDirectISP
        } else if args.flags.contains("hw-isp") {
            preset.scanParameters.pipelineMode = .scannerHardware
        }

        if args.flags.contains("raw") {
            preset.scanParameters.transferFormat = .rawLossless
        }

        if let jqRaw = args.values["jpeg-quality"] {
            guard let jq = Int(jqRaw), (1...100).contains(jq) else {
                throw DS785WBridgeError.scanFailed(message: "잘못된 --jpeg-quality 값입니다 (1~100): \(jqRaw)")
            }
            preset.scanParameters.transferFormat = .hardwareJPEG
            preset.scanParameters.jpegQuality = jq
        }

        if let pqRaw = args.values["pdf-quality"] {
            guard let pq = Double(pqRaw), pq >= 0.3 && pq <= 1.0 else {
                throw DS785WBridgeError.scanFailed(message: "잘못된 --pdf-quality 값입니다 (0.3~1.0): \(pqRaw)")
            }
            preset.postProcessing.pdfJPEGCompressionQuality = pq
        }

        if args.flags.contains("simplex") {
            preset.scanParameters.duplex = false
        } else if args.flags.contains("duplex") {
            preset.scanParameters.duplex = true
        }

        if let colorRaw = args.values["color"]?.lowercased() {
            switch colorRaw {
            case "auto", "autocolor", "auto-color":
                preset.scanParameters.colorMode = .autoColor
            case "color", "color24", "rgb":
                preset.scanParameters.colorMode = .color24
            case "gray", "grey", "grayscale", "grayscale8":
                preset.scanParameters.colorMode = .grayscale8
            case "bw", "mono", "mono1", "lineart", "blackwhite":
                preset.scanParameters.colorMode = .mono1
            default:
                throw DS785WBridgeError.scanFailed(message: "지원하지 않는 --color 값입니다 (auto|color|gray|bw): \(colorRaw)")
            }
        }

        if args.flags.contains("ocr") {
            preset.postProcessing.enableVisionOCR = true
        } else if args.flags.contains("no-ocr") {
            preset.postProcessing.enableVisionOCR = false
        }

        if args.flags.contains("skip-blank") {
            preset.postProcessing.skipBlankPagesSoftware = true
        } else if args.flags.contains("keep-blank") {
            preset.postProcessing.skipBlankPagesSoftware = false
        }

        // Image adjustments
        var adj = preset.resolvedAdjustments
        var touchedAdj = false

        if let docRaw = args.values["doc-type"]?.lowercased() {
            let docType: ImageAdjustments.DocumentType
            switch docRaw {
            case "original", "orig", "raw": docType = .original
            case "text", "doc", "book": docType = .text
            case "mixed", "text-photo": docType = .mixed
            case "photo", "image": docType = .photo
            case "form": docType = .form
            default:
                throw DS785WBridgeError.scanFailed(message: "지원하지 않는 --doc-type 값입니다 (original|text|mixed|photo|form): \(docRaw)")
            }
            adj = adj.applying(docType)
            if docType == .form && (preset.scanParameters.colorMode == .color24 || preset.scanParameters.colorMode == .autoColor) {
                preset.scanParameters.colorMode = .grayscale8
            }
            touchedAdj = true
        }

        func parseLevel(_ raw: String, option: String) throws -> ImageAdjustments.Level {
            switch raw.lowercased() {
            case "off", "none", "0": return .off
            case "standard", "std", "normal", "1": return .standard
            case "high", "strong", "2": return .high
            default:
                throw DS785WBridgeError.scanFailed(message: "지원하지 않는 \(option) 값입니다 (off|standard|high): \(raw)")
            }
        }

        func parseChannel(_ raw: String, option: String) throws -> ImageAdjustments.ColorChannel {
            switch raw.lowercased() {
            case "none", "off": return .none
            case "red", "r": return .red
            case "green", "g": return .green
            case "blue", "b": return .blue
            default:
                throw DS785WBridgeError.scanFailed(message: "지원하지 않는 \(option) 값입니다 (none|red|green|blue): \(raw)")
            }
        }

        if let raw = args.values["bg-removal"] {
            adj.backgroundRemoval = try parseLevel(raw, option: "--bg-removal")
            adj.documentType = .custom
            touchedAdj = true
        }
        if let raw = args.values["text-enhance"] {
            adj.textEnhancement = try parseLevel(raw, option: "--text-enhance")
            adj.documentType = .custom
            touchedAdj = true
        }
        if let raw = args.values["deskew"] {
            switch raw.lowercased() {
            case "off", "none": adj.deskew = .off
            case "paper": adj.deskew = .paper
            case "content", "paper-and-content", "paperandcontent", "all": adj.deskew = .paperAndContent
            default:
                throw DS785WBridgeError.scanFailed(message: "지원하지 않는 --deskew 값입니다 (off|paper|content): \(raw)")
            }
            adj.documentType = .custom
            touchedAdj = true
        }
        if args.flags.contains("auto-rotate") {
            adj.autoRotate = true
            touchedAdj = true
        } else if args.flags.contains("no-auto-rotate") {
            adj.autoRotate = false
            touchedAdj = true
        }
        if args.flags.contains("punch-holes") {
            adj.punchHoleRemoval = true
            touchedAdj = true
        } else if args.flags.contains("no-punch-holes") {
            adj.punchHoleRemoval = false
            touchedAdj = true
        }
        if args.flags.contains("descreen") {
            adj.descreening = true
            adj.documentType = .custom
            touchedAdj = true
        } else if args.flags.contains("no-descreen") {
            adj.descreening = false
            adj.documentType = .custom
            touchedAdj = true
        }
        if let raw = args.values["dropout"] {
            let ch = try parseChannel(raw, option: "--dropout")
            adj.dropout = ch
            if ch != .none {
                adj.colorEnhance = .none
                if preset.scanParameters.colorMode == .color24 || preset.scanParameters.colorMode == .autoColor {
                    preset.scanParameters.colorMode = .grayscale8
                }
            }
            adj.documentType = .custom
            touchedAdj = true
        }
        if let raw = args.values["enhance-color"] {
            let ch = try parseChannel(raw, option: "--enhance-color")
            adj.colorEnhance = ch
            if ch != .none {
                adj.dropout = .none
                if preset.scanParameters.colorMode == .color24 || preset.scanParameters.colorMode == .autoColor {
                    preset.scanParameters.colorMode = .grayscale8
                }
            }
            adj.documentType = .custom
            touchedAdj = true
        }
        if let raw = args.values["edge-fill"] {
            switch raw.lowercased() {
            case "none", "off": adj.edgeFill = .none
            case "white": adj.edgeFill = .white
            case "black": adj.edgeFill = .black
            default:
                throw DS785WBridgeError.scanFailed(message: "지원하지 않는 --edge-fill 값입니다 (none|white|black): \(raw)")
            }
            adj.documentType = .custom
            touchedAdj = true
        }
        if let raw = args.values["edge-mm"] {
            guard let mm = Double(raw), mm >= 0 && mm <= 20 else {
                throw DS785WBridgeError.scanFailed(message: "잘못된 --edge-mm 값입니다 (0~20): \(raw)")
            }
            adj.edgeFillMm = mm
            touchedAdj = true
        }
        if let raw = args.values["blank-sensitivity"] {
            switch raw.lowercased() {
            case "low": adj.blankSensitivity = .low
            case "standard", "std", "normal": adj.blankSensitivity = .standard
            case "high": adj.blankSensitivity = .high
            default:
                throw DS785WBridgeError.scanFailed(message: "지원하지 않는 --blank-sensitivity 값입니다 (low|standard|high): \(raw)")
            }
            touchedAdj = true
        }
        if let raw = args.values["bw-threshold"] {
            guard let t = Int(raw), (0...255).contains(t) else {
                throw DS785WBridgeError.scanFailed(message: "잘못된 --bw-threshold 값입니다 (0~255): \(raw)")
            }
            adj.bwThreshold = t
            touchedAdj = true
        }
        if let raw = args.values["brightness"] {
            guard let b = Int(raw), (-100...100).contains(b) else {
                throw DS785WBridgeError.scanFailed(message: "잘못된 --brightness 값입니다 (-100~100): \(raw)")
            }
            adj.brightness = b
            adj.documentType = .custom
            touchedAdj = true
        }
        if let raw = args.values["contrast"] {
            guard let c = Int(raw), (-100...100).contains(c) else {
                throw DS785WBridgeError.scanFailed(message: "잘못된 --contrast 값입니다 (-100~100): \(raw)")
            }
            adj.contrast = c
            adj.documentType = .custom
            touchedAdj = true
        }
        if let raw = args.values["gamma"] {
            guard let g = Double(raw), g >= 0.5 && g <= 2.5 else {
                throw DS785WBridgeError.scanFailed(message: "잘못된 --gamma 값입니다 (0.5~2.5): \(raw)")
            }
            adj.gamma = g
            adj.documentType = .custom
            touchedAdj = true
        }

        if touchedAdj {
            preset.postProcessing.adjustments = adj
        }

        // Output destination: support both `-o ~/Desktop` (directory) and `-o ~/Desktop/report.pdf` (exact file)
        if let unitRaw = args.values["unit"]?.lowercased() {
            switch unitRaw {
            case "adf", "feeder":
                preset.scanParameters.rawOverrides[ESCI2Key.functionalUnitType] = ScannerFunctionalUnit.adf.rawValue
            case "flatbed", "fb", "platen":
                preset.scanParameters.rawOverrides[ESCI2Key.functionalUnitType] = ScannerFunctionalUnit.flatbed.rawValue
                preset.scanParameters.duplex = false
                preset.scanParameters.maxPages = 1
            default:
                throw DS785WBridgeError.scanFailed(message: "지원하지 않는 --unit 값입니다 (adf|flatbed): \(unitRaw)")
            }
        }

        if let fmtRaw = args.values["format"]?.lowercased() {
            switch fmtRaw {
            case "pdf":
                preset.outputRule.format = .searchablePDF
            case "png":
                preset.outputRule.format = .losslessPNGFolder
            case "jpg", "jpeg":
                preset.outputRule.format = .jpegFolder
            case "tif", "tiff":
                preset.outputRule.format = .multiPageTIFF
            default:
                throw DS785WBridgeError.scanFailed(message: "지원하지 않는 --format 값입니다 (pdf|png|jpg|tiff): \(fmtRaw)")
            }
        }

        if let outRaw = args.values["out"], !outRaw.isEmpty {
            let expanded = (outRaw as NSString).expandingTildeInPath
            let lower = expanded.lowercased()
            if lower.hasSuffix(".pdf") {
                let fileURL = URL(fileURLWithPath: expanded)
                preset.outputRule.explicitOutputFilePath = fileURL.path
                preset.outputRule.outputDirectory = fileURL.deletingLastPathComponent().path
                preset.outputRule.format = .searchablePDF
            } else if lower.hasSuffix(".tif") || lower.hasSuffix(".tiff") {
                let fileURL = URL(fileURLWithPath: expanded)
                preset.outputRule.explicitOutputFilePath = fileURL.path
                preset.outputRule.outputDirectory = fileURL.deletingLastPathComponent().path
                preset.outputRule.format = .multiPageTIFF
            } else {
                preset.outputRule.outputDirectory = outRaw
                preset.outputRule.explicitOutputFilePath = nil
            }
        }

        // CLI stays quiet by default (no Finder popup unless `--open` is explicitly passed)
        preset.outputRule.openInFinderAfterSave = args.flags.contains("open")

        return preset
    }

    /// Loads raster images (PNG/JPEG/TIFF/HEIC, including multi-frame TIFFs) and PDF pages into `ScannedPage`s
    /// for offline CLI `convert` / `ocr` workflows.
    public static func loadInputPages(from paths: [String], fallbackDPI: Int = 300) throws -> [ScannedPage] {
        var pages: [ScannedPage] = []
        let renderDPI = min(600, max(150, fallbackDPI))

        for rawPath in paths {
            let expanded = (rawPath as NSString).expandingTildeInPath
            let url = URL(fileURLWithPath: expanded)
            guard FileManager.default.fileExists(atPath: url.path) else {
                throw DS785WBridgeError.scanFailed(message: "입력 파일을 찾을 수 없습니다: \(rawPath)")
            }

            if url.pathExtension.lowercased() == "pdf" {
                guard let pdf = CGPDFDocument(url as CFURL), pdf.numberOfPages > 0 else {
                    throw DS785WBridgeError.scanFailed(message: "PDF 파일을 열 수 없습니다: \(rawPath)")
                }
                let scale = CGFloat(renderDPI) / 72.0
                let sRGB = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
                for pageNum in 1...pdf.numberOfPages {
                    guard let page = pdf.page(at: pageNum) else { continue }
                    let box = page.getBoxRect(.mediaBox)
                    let pw = max(16, Int((box.width * scale).rounded()))
                    let ph = max(16, Int((box.height * scale).rounded()))
                    guard let ctx = CGContext(
                        data: nil,
                        width: pw,
                        height: ph,
                        bitsPerComponent: 8,
                        bytesPerRow: pw * 4,
                        space: sRGB,
                        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
                    ) else { continue }
                    ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
                    ctx.fill(CGRect(x: 0, y: 0, width: pw, height: ph))
                    ctx.saveGState()
                    ctx.scaleBy(x: scale, y: scale)
                    ctx.translateBy(x: -box.origin.x, y: -box.origin.y)
                    ctx.drawPDFPage(page)
                    ctx.restoreGState()
                    if let cg = ctx.makeImage() {
                        let idx = pages.count + 1
                        pages.append(ScannedPage(pageIndex: idx, paperSerial: idx, surface: .front, cgImage: cg, dpi: renderDPI))
                    }
                }
            } else {
                guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else {
                    throw DS785WBridgeError.scanFailed(message: "이미지를 열 수 없습니다: \(rawPath)")
                }
                let count = max(1, CGImageSourceGetCount(src))
                for frame in 0..<count {
                    guard let cg = CGImageSourceCreateImageAtIndex(src, frame, nil) else { continue }
                    let props = CGImageSourceCopyPropertiesAtIndex(src, frame, nil) as? [CFString: Any]
                    let dpi = (props?[kCGImagePropertyDPIWidth] as? Int) ?? fallbackDPI
                    let idx = pages.count + 1
                    pages.append(ScannedPage(pageIndex: idx, paperSerial: idx, surface: .front, cgImage: cg, dpi: dpi))
                }
            }
        }

        guard !pages.isEmpty else {
            throw DS785WBridgeError.scanFailed(message: "변환할 유효한 페이지가 없습니다.")
        }
        return pages
    }
}
