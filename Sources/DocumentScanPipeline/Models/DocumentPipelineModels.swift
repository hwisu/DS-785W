import Foundation
import ScannerDriverKit

public enum OutputFileFormat: String, Codable, CaseIterable, Sendable {
    case searchablePDF = "pdf"
    case losslessPNGFolder = "png"
    case jpegFolder = "jpg"
    case multiPageTIFF = "tiff"

    public var displayName: String {
        switch self {
        case .searchablePDF: return "검색 가능 PDF (Vision 투명 텍스트 레이어)"
        case .losslessPNGFolder: return "무손실 PNG 개별 이미지"
        case .jpegFolder: return "고화질 JPEG 개별 이미지"
        case .multiPageTIFF: return "다중 페이지 무손실 TIFF"
        }
    }

    public var shortDisplayName: String {
        switch self {
        case .searchablePDF: return "검색 가능 PDF (.pdf)"
        case .losslessPNGFolder: return "무손실 PNG 폴더 (.png)"
        case .jpegFolder: return "고화질 JPEG 폴더 (.jpg)"
        case .multiPageTIFF: return "다중 페이지 TIFF (.tiff)"
        }
    }
}

public struct PostProcessingOptions: Codable, Hashable, Sendable {
    public var macToneProfile: MacToneProfile
    public var macUnsharpIntensity: Double // 0.0 ... 1.0 (default 0.40)
    public var enableSoftwareDeskew: Bool
    public var bleedThroughSuppression: Bool
    public var bleedThroughStrength: Double // 0.0 ... 1.0
    public var edgeCleanupPx: Int
    public var skipBlankPagesSoftware: Bool
    public var blankPageStdDevThreshold: Double // e.g., 0.010
    public var enableVisionOCR: Bool
    public var ocrLanguages: [String]
    public var pdfJPEGCompressionQuality: Double // 0.93 default, 1.0 lossless
    /// Epson Scan 2-style image options (nil for presets saved before options existed -> mode defaults).
    public var adjustments: ImageAdjustments?
    /// Final color mode when it differs from the capture mode (e.g. color capture -> gray output for dropout).
    public var outputColorMode: ScanColorMode?

    public init(
        macToneProfile: MacToneProfile = .documentBalanced,
        macUnsharpIntensity: Double = 0.40,
        enableSoftwareDeskew: Bool = true,
        bleedThroughSuppression: Bool = false,
        bleedThroughStrength: Double = 0.35,
        edgeCleanupPx: Int = 6,
        skipBlankPagesSoftware: Bool = true,
        blankPageStdDevThreshold: Double = 0.010,
        enableVisionOCR: Bool = true,
        ocrLanguages: [String] = ["ko-KR", "en-US"],
        pdfJPEGCompressionQuality: Double = 0.93,
        adjustments: ImageAdjustments? = nil,
        outputColorMode: ScanColorMode? = nil
    ) {
        self.macToneProfile = macToneProfile
        self.macUnsharpIntensity = macUnsharpIntensity
        self.enableSoftwareDeskew = enableSoftwareDeskew
        self.bleedThroughSuppression = bleedThroughSuppression
        self.bleedThroughStrength = bleedThroughStrength
        self.edgeCleanupPx = edgeCleanupPx
        self.skipBlankPagesSoftware = skipBlankPagesSoftware
        self.blankPageStdDevThreshold = blankPageStdDevThreshold
        self.enableVisionOCR = enableVisionOCR
        self.ocrLanguages = ocrLanguages
        self.pdfJPEGCompressionQuality = pdfJPEGCompressionQuality
        self.adjustments = adjustments
        self.outputColorMode = outputColorMode
    }
}

public struct OutputRoutingRule: Codable, Hashable, Sendable {
    public var outputDirectory: String
    public var filenameTemplate: String // Tokens: {date}, {time}, {preset}, {ocr_title}, {pages}
    public var format: OutputFileFormat
    public var openInFinderAfterSave: Bool
    /// Optional explicit output file path (e.g. CLI `-o ~/Desktop/report.pdf`). Omitted from JSON when `nil`.
    public var explicitOutputFilePath: String?

    public init(
        outputDirectory: String = "~/Documents/Scans",
        filenameTemplate: String = "{date}_{time}_{ocr_title}",
        format: OutputFileFormat = .searchablePDF,
        openInFinderAfterSave: Bool = true,
        explicitOutputFilePath: String? = nil
    ) {
        self.outputDirectory = outputDirectory
        self.filenameTemplate = filenameTemplate
        self.format = format
        self.openInFinderAfterSave = openInFinderAfterSave
        self.explicitOutputFilePath = explicitOutputFilePath
    }

    private enum CodingKeys: String, CodingKey {
        case outputDirectory, filenameTemplate, format, openInFinderAfterSave, explicitOutputFilePath
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        outputDirectory = try c.decodeIfPresent(String.self, forKey: .outputDirectory) ?? "~/Documents/Scans"
        filenameTemplate = try c.decodeIfPresent(String.self, forKey: .filenameTemplate) ?? "{date}_{time}_{ocr_title}"
        format = try c.decodeIfPresent(OutputFileFormat.self, forKey: .format) ?? .searchablePDF
        openInFinderAfterSave = try c.decodeIfPresent(Bool.self, forKey: .openInFinderAfterSave) ?? true
        explicitOutputFilePath = try c.decodeIfPresent(String.self, forKey: .explicitOutputFilePath)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(outputDirectory, forKey: .outputDirectory)
        try c.encode(filenameTemplate, forKey: .filenameTemplate)
        try c.encode(format, forKey: .format)
        try c.encode(openInFinderAfterSave, forKey: .openInFinderAfterSave)
        if let explicitOutputFilePath, !explicitOutputFilePath.isEmpty {
            try c.encode(explicitOutputFilePath, forKey: .explicitOutputFilePath)
        }
    }

    public var resolvedDirectoryURL: URL {
        let expanded = (outputDirectory as NSString).expandingTildeInPath
        return URL(fileURLWithPath: expanded, isDirectory: true)
    }
}

/// Pure document-processing & export specification (Mac ISP, deskew, Vision OCR, target upscale DPI, output routing)
/// cleanly separated from hardware-level `HardwareCaptureSpec`.
public struct DocumentProcessingSpec: Codable, Hashable, Sendable {
    public var targetDPI: Int
    public var pipelineMode: ProcessingPipelineMode
    public var outputColorMode: ScanColorMode
    public var postProcessing: PostProcessingOptions
    public var routing: OutputRoutingRule

    public init(
        targetDPI: Int,
        pipelineMode: ProcessingPipelineMode,
        outputColorMode: ScanColorMode,
        postProcessing: PostProcessingOptions,
        routing: OutputRoutingRule
    ) {
        self.targetDPI = targetDPI
        self.pipelineMode = pipelineMode
        self.outputColorMode = outputColorMode
        self.postProcessing = postProcessing
        self.routing = routing
    }
}

/// Extensible post-save sink protocol allowing workflows to attach custom destinations
/// (e.g., Finder reveal, clipboard copy, Paperless-ngx / WebDAV upload, automation webhook)
/// without coupling `DocumentScanPipeline` or `ScannerDriverKit` to any specific destination.
public protocol ScanOutputSink: Sendable {
    var id: String { get }
    func didWriteScanOutput(_ summary: PipelineOutputSummary, routing: OutputRoutingRule) async throws
}
