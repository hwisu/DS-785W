import Foundation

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

public struct ScanPreset: Identifiable, Codable, Hashable, Sendable {
    public var id: String
    public var name: String
    public var symbolName: String
    public var summary: String
    public var assignedButtonID: Int? // 1...30 Push Scan button on DS-785W
    public var scanParameters: ScanParameters
    public var postProcessing: PostProcessingOptions
    public var outputRule: OutputRoutingRule

    public init(
        id: String,
        name: String,
        symbolName: String,
        summary: String,
        assignedButtonID: Int? = nil,
        scanParameters: ScanParameters,
        postProcessing: PostProcessingOptions = PostProcessingOptions(),
        outputRule: OutputRoutingRule = OutputRoutingRule()
    ) {
        self.id = id
        self.name = name
        self.symbolName = symbolName
        self.summary = summary
        self.assignedButtonID = assignedButtonID
        self.scanParameters = scanParameters
        self.postProcessing = postProcessing
        self.outputRule = outputRule
    }

    public static let builtInDefaults: [ScanPreset] = [
        ScanPreset(
            id: "fast-300",
            name: "300 dpi 고속",
            symbolName: "bolt.fill",
            summary: "일상 문서 권장 · 고속 스캔 · 색상 자동 분리 · 한/영 검색 PDF",
            assignedButtonID: 1,
            scanParameters: ScanParameters(
                pipelineMode: .scannerHardware,
                dpi: 300,
                duplex: true,
                colorMode: .autoColor,
                transferFormat: .hardwareJPEG,
                jpegQuality: 90,
                skipHardwareEnhancement: false,
                autoCrop: true,
                inscribedAutoCrop: true,
                hardwareSkewCorrection: true,
                doubleFeedPolicy: .standard,
                skipBlankPagesHardware: false
            ),
            postProcessing: PostProcessingOptions(
                macToneProfile: .faithfulNatural,
                macUnsharpIntensity: 0.0,
                enableSoftwareDeskew: false,
                edgeCleanupPx: 0,
                skipBlankPagesSoftware: true,
                enableVisionOCR: true,
                pdfJPEGCompressionQuality: 0.85,
                adjustments: ImageAdjustments.defaults(for: .scannerHardware)
            ),
            outputRule: OutputRoutingRule(
                outputDirectory: "~/Documents/Scans",
                filenameTemplate: "{date}_{time}_{ocr_title}",
                format: .searchablePDF,
                openInFinderAfterSave: true
            )
        ),
        ScanPreset(
            id: "hq-600",
            name: "600 dpi 고급",
            symbolName: "sparkles",
            summary: "책·중요 문서 권장 · 순백 배경·글자 보정 · 색상 자동 분리 · 600dpi 검색 PDF",
            assignedButtonID: 2,
            scanParameters: ScanParameters(
                pipelineMode: .macDirectISP,
                dpi: 600,
                duplex: true,
                colorMode: .autoColor,
                transferFormat: .hardwareJPEG,
                jpegQuality: 98,
                skipHardwareEnhancement: false,
                autoCrop: true,
                doubleFeedPolicy: .standard
            ),
            postProcessing: PostProcessingOptions(
                macToneProfile: .adaptiveWhitePaper,
                macUnsharpIntensity: 0.26,
                enableSoftwareDeskew: true,
                bleedThroughSuppression: true,
                bleedThroughStrength: 0.22,
                edgeCleanupPx: 0,
                skipBlankPagesSoftware: true,
                enableVisionOCR: true,
                pdfJPEGCompressionQuality: 0.85,
                adjustments: ImageAdjustments.defaults(for: .macDirectISP)
            ),
            outputRule: OutputRoutingRule(
                outputDirectory: "~/Documents/Scans",
                filenameTemplate: "{date}_{time}_{ocr_title}",
                format: .searchablePDF,
                openInFinderAfterSave: true
            )
        )
    ]
}

public struct ScanHistoryEntry: Identifiable, Codable, Sendable {
    public var id: UUID
    public var timestamp: Date
    public var presetName: String
    public var pageCount: Int
    public var outputPath: String
    public var recognizedTitle: String?

    public init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        presetName: String,
        pageCount: Int,
        outputPath: String,
        recognizedTitle: String?
    ) {
        self.id = id
        self.timestamp = timestamp
        self.presetName = presetName
        self.pageCount = pageCount
        self.outputPath = outputPath
        self.recognizedTitle = recognizedTitle
    }
}

public struct DS785WAppConfig: Codable, Sendable {
    public static let currentSchemaVersion = 10

    public var schemaVersion: Int?
    public var connectionMode: ScannerConnectionMode?
    public var preferredScannerIP: String
    public var preferredConnection: ScannerConnectionTarget
    public var defaultPresetID: String
    public var autoScanWhenPaperLoaded: Bool
    public var paperWatchIntervalSeconds: Double
    public var listenPushScanButtons: Bool
    public var presets: [ScanPreset]
    public var recentHistory: [ScanHistoryEntry]

    public var resolvedConnectionMode: ScannerConnectionMode {
        get { connectionMode ?? .auto }
        set { connectionMode = newValue }
    }

    public init(
        schemaVersion: Int? = Self.currentSchemaVersion,
        connectionMode: ScannerConnectionMode? = .auto,
        preferredScannerIP: String = "",
        preferredConnection: ScannerConnectionTarget = .auto,
        defaultPresetID: String = "fast-300",
        autoScanWhenPaperLoaded: Bool = false,
        paperWatchIntervalSeconds: Double = 2.5,
        listenPushScanButtons: Bool = true,
        presets: [ScanPreset] = ScanPreset.builtInDefaults,
        recentHistory: [ScanHistoryEntry] = []
    ) {
        self.schemaVersion = schemaVersion
        self.connectionMode = connectionMode
        self.preferredScannerIP = preferredScannerIP
        self.preferredConnection = preferredConnection
        self.defaultPresetID = defaultPresetID
        self.autoScanWhenPaperLoaded = autoScanWhenPaperLoaded
        self.paperWatchIntervalSeconds = paperWatchIntervalSeconds
        self.listenPushScanButtons = listenPushScanButtons
        self.presets = presets
        self.recentHistory = recentHistory
    }
}

public final class ScanPresetStore {
    public static let shared = ScanPresetStore()

    public let configURL: URL
    private let lock = NSLock()

    public init(customDirectory: URL? = nil) {
        if let customDirectory {
            self.configURL = customDirectory.appendingPathComponent("config.json")
        } else if let envDir = ProcessInfo.processInfo.environment["DS785W_CONFIG_DIR"], !envDir.isEmpty {
            self.configURL = URL(fileURLWithPath: envDir, isDirectory: true).appendingPathComponent("config.json")
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            let primaryDir = appSupport?.appendingPathComponent("DS785WStudio", isDirectory: true)
            if let primaryDir, (try? FileManager.default.createDirectory(at: primaryDir, withIntermediateDirectories: true)) != nil {
                self.configURL = primaryDir.appendingPathComponent("config.json")
            } else {
                let fallback = FileManager.default.temporaryDirectory
                    .appendingPathComponent("ds785w-config", isDirectory: true)
                try? FileManager.default.createDirectory(at: fallback, withIntermediateDirectories: true)
                self.configURL = fallback.appendingPathComponent("config.json")
            }
        }
    }

    public func load() -> DS785WAppConfig {
        lock.lock()
        defer { lock.unlock() }
        guard let data = try? Data(contentsOf: configURL),
              var decoded = try? JSONDecoder().decode(DS785WAppConfig.self, from: data) else {
            let initial = DS785WAppConfig()
            saveUnlocked(initial)
            return initial
        }
        let savedVersion = decoded.schemaVersion ?? 1
        if savedVersion < DS785WAppConfig.currentSchemaVersion {
            let hasCorePresets = decoded.presets.contains(where: { $0.id == "fast-300" })
                && decoded.presets.contains(where: { $0.id == "hq-600" || $0.id == "hq-1200" })
            if savedVersion < 5 || !hasCorePresets {
                let preservedDir = decoded.presets.first?.outputRule.outputDirectory
                var migratedDefaults = ScanPreset.builtInDefaults
                if let preservedDir, !preservedDir.isEmpty {
                    for idx in migratedDefaults.indices {
                        migratedDefaults[idx].outputRule.outputDirectory = preservedDir
                    }
                }
                decoded.presets = migratedDefaults
                if decoded.defaultPresetID == "hq-1200" || decoded.defaultPresetID == "hq-600" {
                    decoded.defaultPresetID = "hq-600"
                } else {
                    decoded.defaultPresetID = "fast-300"
                }
            } else {
                // Non-destructive v5..v9 -> v10 migration: preserve user folders, custom profiles & history
                // while migrating `hq-1200` -> `hq-600`, enabling 3-way auto color separation by default,
                // and calibrating PDF JPEG quality to 0.85.
                if decoded.defaultPresetID == "hq-1200" {
                    decoded.defaultPresetID = "hq-600"
                }
                for idx in decoded.presets.indices {
                    decoded.presets[idx].outputRule.format = .searchablePDF
                    if var adj = decoded.presets[idx].postProcessing.adjustments, adj.contrast == -8 {
                        adj.contrast = 0
                        if adj.documentType == .mixed {
                            adj.textEnhancement = .off
                            adj.gamma = 1.0
                        }
                        decoded.presets[idx].postProcessing.adjustments = adj
                    }
                    if decoded.presets[idx].id == "fast-300" {
                        if decoded.presets[idx].scanParameters.jpegQuality <= 80 {
                            decoded.presets[idx].scanParameters.jpegQuality = 90
                        }
                        if savedVersion < 9 {
                            decoded.presets[idx].postProcessing.enableVisionOCR = true
                            decoded.presets[idx].outputRule.openInFinderAfterSave = true
                        }
                        if savedVersion < 10 {
                            if decoded.presets[idx].scanParameters.colorMode == .color24 {
                                decoded.presets[idx].scanParameters.colorMode = .autoColor
                            }
                            decoded.presets[idx].postProcessing.pdfJPEGCompressionQuality = 0.85
                            decoded.presets[idx].summary = ScanPreset.builtInDefaults[0].summary
                        }
                    }
                    if decoded.presets[idx].id == "hq-1200" || decoded.presets[idx].id == "hq-600" {
                        decoded.presets[idx].id = "hq-600"
                        if decoded.presets[idx].name.contains("1200") {
                            decoded.presets[idx].name = "600 dpi 고급"
                        }
                        if decoded.presets[idx].scanParameters.dpi == 1200 {
                            decoded.presets[idx].scanParameters.dpi = 600
                        }
                        if savedVersion < 9 {
                            decoded.presets[idx].outputRule.openInFinderAfterSave = true
                        }
                        if savedVersion < 10 {
                            if decoded.presets[idx].scanParameters.colorMode == .color24 {
                                decoded.presets[idx].scanParameters.colorMode = .autoColor
                            }
                            decoded.presets[idx].postProcessing.edgeCleanupPx = 0
                            if decoded.presets[idx].postProcessing.pdfJPEGCompressionQuality >= 0.86 {
                                decoded.presets[idx].postProcessing.pdfJPEGCompressionQuality = 0.85
                            }
                            decoded.presets[idx].summary = ScanPreset.builtInDefaults[1].summary
                        }
                    }
                }
            }
            decoded.schemaVersion = DS785WAppConfig.currentSchemaVersion
            saveUnlocked(decoded)
        } else {
            // Ensure PDF output format remains locked across the two profiles.
            var didFixFormat = false
            for idx in decoded.presets.indices where decoded.presets[idx].outputRule.format != .searchablePDF {
                decoded.presets[idx].outputRule.format = .searchablePDF
                didFixFormat = true
            }
            if didFixFormat {
                saveUnlocked(decoded)
            }
        }
        return decoded
    }

    public func save(_ config: DS785WAppConfig) {
        lock.lock()
        defer { lock.unlock() }
        saveUnlocked(config)
    }

    public func upsertPreset(_ preset: ScanPreset) {
        var cfg = load()
        if let idx = cfg.presets.firstIndex(where: { $0.id == preset.id }) {
            cfg.presets[idx] = preset
        } else {
            cfg.presets.append(preset)
        }
        save(cfg)
    }

    public func deletePreset(id: String) {
        var cfg = load()
        cfg.presets.removeAll { $0.id == id }
        if cfg.presets.isEmpty {
            cfg.presets = ScanPreset.builtInDefaults
        }
        save(cfg)
    }

    public func appendHistory(_ entry: ScanHistoryEntry) {
        var cfg = load()
        cfg.recentHistory.insert(entry, at: 0)
        if cfg.recentHistory.count > 50 {
            cfg.recentHistory = Array(cfg.recentHistory.prefix(50))
        }
        save(cfg)
    }

    private func saveUnlocked(_ config: DS785WAppConfig) {
        let dir = configURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(config) {
            try? data.write(to: configURL, options: .atomic)
        }
    }
}
