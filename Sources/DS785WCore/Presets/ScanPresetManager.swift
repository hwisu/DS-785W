import DocumentScanPipeline
import Foundation
import ScannerDriverKit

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
            assignedButtonID: nil,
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
            assignedButtonID: nil,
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

public extension ScanPreset {
    /// Effective adjustments (stored value, or the mode's default for presets saved before options existed).
    var resolvedAdjustments: ImageAdjustments {
        postProcessing.adjustments ?? ImageAdjustments.defaults(for: scanParameters.pipelineMode)
    }

    /// Strict driver-layer capture specification extracted from this preset.
    var captureSpec: HardwareCaptureSpec {
        HardwareCaptureSpec(from: resolvedForExecution().scanParameters)
    }

    /// Strict pipeline-layer document processing & export specification extracted from this preset.
    var processingSpec: DocumentProcessingSpec {
        let resolved = resolvedForExecution()
        return DocumentProcessingSpec(
            targetDPI: resolved.scanParameters.dpi,
            pipelineMode: resolved.scanParameters.pipelineMode,
            outputColorMode: resolved.postProcessing.outputColorMode ?? resolved.scanParameters.colorMode,
            postProcessing: resolved.postProcessing,
            routing: resolved.outputRule
        )
    }

    /// Converts the user-facing options into the concrete scanner registers and pipeline settings used for a scan.
    /// Presets without stored options are returned unchanged (identical to their previous behavior).
    func resolvedForExecution() -> ScanPreset {
        guard let adj = postProcessing.adjustments else { return self }
        var p = self
        let isMacISP = scanParameters.pipelineMode == .macDirectISP

        p.postProcessing.macToneProfile = adj.macToneProfile
        p.postProcessing.macUnsharpIntensity = adj.unsharpIntensity
        p.postProcessing.bleedThroughSuppression = adj.backgroundRemoval != .off
        p.postProcessing.bleedThroughStrength = adj.bleedThroughStrength
        p.scanParameters.threshold = max(0, min(255, adj.bwThreshold))

        // Skew: hardware straightens paper in the fast mode; content refinement runs on the Mac.
        p.scanParameters.hardwareSkewCorrection = !isMacISP && adj.deskew != .off
        p.postProcessing.enableSoftwareDeskew = isMacISP ? adj.deskew != .off : adj.deskew == .paperAndContent

        // Edge fill width in pixels is resolved at the page's DPI by the pipeline; keep legacy px at 0.
        p.postProcessing.edgeCleanupPx = isMacISP ? postProcessing.edgeCleanupPx : 0

        // Channel dropout / enhancement needs color from the scanner, converted on the Mac.
        if adj.hasChannelMix, scanParameters.colorMode == .grayscale8 || scanParameters.colorMode == .mono1 {
            p.postProcessing.outputColorMode = scanParameters.colorMode
            p.scanParameters.colorMode = .color24
        } else {
            p.postProcessing.outputColorMode = nil
        }
        return p
    }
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
    public static let currentSchemaVersion = 11

    public var schemaVersion: Int?
    public var connectionMode: ScannerConnectionMode?
    public var preferredScannerIP: String
    public var preferredConnection: ScannerConnectionTarget
    public var defaultPresetID: String
    public var autoScanWhenPaperLoaded: Bool
    public var paperWatchIntervalSeconds: Double
    public var listenPushScanButtons: Bool
    public var showMenuBarExtra: Bool
    public var hideDockIconWhenClosed: Bool
    public var presets: [ScanPreset]
    public var recentHistory: [ScanHistoryEntry]

    public var resolvedConnectionMode: ScannerConnectionMode {
        get { connectionMode ?? .auto }
        set { connectionMode = newValue }
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, connectionMode, preferredScannerIP, preferredConnection
        case defaultPresetID, autoScanWhenPaperLoaded, paperWatchIntervalSeconds
        case listenPushScanButtons, showMenuBarExtra, hideDockIconWhenClosed
        case presets, recentHistory
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try c.decodeIfPresent(Int.self, forKey: .schemaVersion)
        connectionMode = try c.decodeIfPresent(ScannerConnectionMode.self, forKey: .connectionMode)
        preferredScannerIP = try c.decodeIfPresent(String.self, forKey: .preferredScannerIP) ?? ""
        preferredConnection = try c.decodeIfPresent(ScannerConnectionTarget.self, forKey: .preferredConnection) ?? .auto
        defaultPresetID = try c.decodeIfPresent(String.self, forKey: .defaultPresetID) ?? "fast-300"
        autoScanWhenPaperLoaded = try c.decodeIfPresent(Bool.self, forKey: .autoScanWhenPaperLoaded) ?? false
        paperWatchIntervalSeconds = try c.decodeIfPresent(Double.self, forKey: .paperWatchIntervalSeconds) ?? 2.5
        listenPushScanButtons = try c.decodeIfPresent(Bool.self, forKey: .listenPushScanButtons) ?? true
        showMenuBarExtra = try c.decodeIfPresent(Bool.self, forKey: .showMenuBarExtra) ?? true
        hideDockIconWhenClosed = try c.decodeIfPresent(Bool.self, forKey: .hideDockIconWhenClosed) ?? false
        presets = try c.decodeIfPresent([ScanPreset].self, forKey: .presets) ?? ScanPreset.builtInDefaults
        recentHistory = try c.decodeIfPresent([ScanHistoryEntry].self, forKey: .recentHistory) ?? []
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
        showMenuBarExtra: Bool = true,
        hideDockIconWhenClosed: Bool = false,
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
        self.showMenuBarExtra = showMenuBarExtra
        self.hideDockIconWhenClosed = hideDockIconWhenClosed
        self.presets = presets
        self.recentHistory = recentHistory
    }
}

public final class ScanPresetStore: @unchecked Sendable {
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
        lock.withLock {
            loadUnlocked()
        }
    }

    private func loadUnlocked() -> DS785WAppConfig {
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
                        if savedVersion < 11 && decoded.presets[idx].assignedButtonID == 1 {
                            decoded.presets[idx].assignedButtonID = nil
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
                        if savedVersion < 11 && decoded.presets[idx].assignedButtonID == 2 {
                            decoded.presets[idx].assignedButtonID = nil
                        }
                    }
                }
            }
            decoded.schemaVersion = DS785WAppConfig.currentSchemaVersion
            saveUnlocked(decoded)
        }
        return decoded
    }

    public func save(_ config: DS785WAppConfig) {
        lock.withLock {
            saveUnlocked(config)
        }
    }

    public func upsertPreset(_ preset: ScanPreset) {
        lock.withLock {
            var cfg = loadUnlocked()
            if let idx = cfg.presets.firstIndex(where: { $0.id == preset.id }) {
                cfg.presets[idx] = preset
            } else {
                cfg.presets.append(preset)
            }
            saveUnlocked(cfg)
        }
    }

    public func deletePreset(id: String) {
        lock.withLock {
            var cfg = loadUnlocked()
            cfg.presets.removeAll { $0.id == id }
            if cfg.presets.isEmpty {
                cfg.presets = ScanPreset.builtInDefaults
            }
            saveUnlocked(cfg)
        }
    }

    public func appendHistory(_ entry: ScanHistoryEntry) {
        lock.withLock {
            var cfg = loadUnlocked()
            cfg.recentHistory.insert(entry, at: 0)
            if cfg.recentHistory.count > 50 {
                cfg.recentHistory = Array(cfg.recentHistory.prefix(50))
            }
            saveUnlocked(cfg)
        }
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
