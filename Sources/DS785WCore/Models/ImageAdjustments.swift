import Foundation

/// Epson Scan 2–style image options, applied by DS-785W Studio's own pipeline so that the in-app before/after
/// previews are rendered by exactly the same code as the real scan.
public struct ImageAdjustments: Codable, Hashable, Sendable {
    public enum Level: String, Codable, CaseIterable, Sendable {
        case off, standard, high

        public var displayName: String {
            switch self {
            case .off: return "끔"
            case .standard: return "표준"
            case .high: return "높음"
            }
        }
    }

    public enum DeskewMode: String, Codable, CaseIterable, Sendable {
        case off, paper, paperAndContent

        public var displayName: String {
            switch self {
            case .off: return "끔"
            case .paper: return "용지"
            case .paperAndContent: return "용지+내용"
            }
        }
    }

    public enum ColorChannel: String, Codable, CaseIterable, Sendable {
        case none, red, green, blue

        public var displayName: String {
            switch self {
            case .none: return "없음"
            case .red: return "빨강"
            case .green: return "초록"
            case .blue: return "파랑"
            }
        }
    }

    public enum EdgeFill: String, Codable, CaseIterable, Sendable {
        case none, white, black

        public var displayName: String {
            switch self {
            case .none: return "없음"
            case .white: return "흰색"
            case .black: return "검정"
            }
        }
    }

    public enum BlankSensitivity: String, Codable, CaseIterable, Sendable {
        case low, standard, high

        public var displayName: String {
            switch self {
            case .low: return "낮음"
            case .standard: return "보통"
            case .high: return "높음"
            }
        }

        /// Max fraction of content pixels for a page to still count as blank.
        public var outlierRatio: Double {
            switch self {
            case .low: return 0.0008
            case .standard: return 0.0025
            case .high: return 0.0070
            }
        }
    }

    /// One-click document presets that set several options at once.
    public enum DocumentType: String, Codable, CaseIterable, Sendable {
        case original, text, mixed, photo, form, custom

        public var displayName: String {
            switch self {
            case .original: return "원본"
            case .text: return "텍스트"
            case .mixed: return "텍스트+사진"
            case .photo: return "사진"
            case .form: return "서식"
            case .custom: return "직접 설정"
            }
        }

        public var summary: String {
            switch self {
            case .original: return "배경 표백 없이 자연스러운 종이·색감 유지 (은은한 센서 회색기만 보정)"
            case .text: return "종이는 순백(#FFFFFF)으로, 글자는 또렷하게 (책·일반 문서)"
            case .mixed: return "종이는 순백으로 정리하되 회색 도표·사진 계조는 부드럽게 보존"
            case .photo: return "배경 표백 없이 인쇄 망점(모아레) 제거 + 원본 색감 유지"
            case .form: return "빨간 서식 칸·인쇄 줄을 지우고 글씨만 남김 (회색조)"
            case .custom: return "아래 세부 옵션을 직접 조정한 상태"
            }
        }
    }

    public var documentType: DocumentType
    public var backgroundRemoval: Level
    public var textEnhancement: Level
    public var brightness: Int // -100 ... 100
    public var contrast: Int // -100 ... 100
    public var gamma: Double // 0.5 ... 2.5 (1.0 = unchanged; >1 brightens midtones)
    public var deskew: DeskewMode
    public var dropout: ColorChannel
    public var colorEnhance: ColorChannel
    public var descreening: Bool
    public var edgeFill: EdgeFill
    public var edgeFillMm: Double // 0 ... 20
    public var blankSensitivity: BlankSensitivity
    public var bwThreshold: Int // 0 ... 255 (128 = neutral)
    /// Fills punch holes near the sheet edges with the surrounding paper tone (default off).
    public var punchHoleRemoval: Bool
    /// Rotates pages by 90/180/270 degrees so text reads upright (default off).
    public var autoRotate: Bool

    public init(
        documentType: DocumentType = .custom,
        backgroundRemoval: Level = .off,
        textEnhancement: Level = .off,
        brightness: Int = 0,
        contrast: Int = 0,
        gamma: Double = 1.0,
        deskew: DeskewMode = .paper,
        dropout: ColorChannel = .none,
        colorEnhance: ColorChannel = .none,
        descreening: Bool = false,
        edgeFill: EdgeFill = .none,
        edgeFillMm: Double = 3.0,
        blankSensitivity: BlankSensitivity = .standard,
        bwThreshold: Int = 128,
        punchHoleRemoval: Bool = false,
        autoRotate: Bool = false
    ) {
        self.documentType = documentType
        self.backgroundRemoval = backgroundRemoval
        self.textEnhancement = textEnhancement
        self.brightness = brightness
        self.contrast = contrast
        self.gamma = gamma
        self.deskew = deskew
        self.dropout = dropout
        self.colorEnhance = colorEnhance
        self.descreening = descreening
        self.edgeFill = edgeFill
        self.edgeFillMm = edgeFillMm
        self.blankSensitivity = blankSensitivity
        self.bwThreshold = bwThreshold
        self.punchHoleRemoval = punchHoleRemoval
        self.autoRotate = autoRotate
    }

    // Tolerant decoding: options saved by older versions (missing keys) load with defaults instead of failing.
    private enum CodingKeys: String, CodingKey {
        case documentType, backgroundRemoval, textEnhancement, brightness, contrast, gamma, deskew, dropout
        case colorEnhance, descreening, edgeFill, edgeFillMm, blankSensitivity, bwThreshold, punchHoleRemoval, autoRotate
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = ImageAdjustments()
        documentType = (try? c.decodeIfPresent(DocumentType.self, forKey: .documentType)) ?? d.documentType
        backgroundRemoval = (try? c.decodeIfPresent(Level.self, forKey: .backgroundRemoval)) ?? d.backgroundRemoval
        textEnhancement = (try? c.decodeIfPresent(Level.self, forKey: .textEnhancement)) ?? d.textEnhancement
        brightness = (try? c.decodeIfPresent(Int.self, forKey: .brightness)) ?? d.brightness
        contrast = (try? c.decodeIfPresent(Int.self, forKey: .contrast)) ?? d.contrast
        gamma = (try? c.decodeIfPresent(Double.self, forKey: .gamma)) ?? d.gamma
        deskew = (try? c.decodeIfPresent(DeskewMode.self, forKey: .deskew)) ?? d.deskew
        dropout = (try? c.decodeIfPresent(ColorChannel.self, forKey: .dropout)) ?? d.dropout
        colorEnhance = (try? c.decodeIfPresent(ColorChannel.self, forKey: .colorEnhance)) ?? d.colorEnhance
        descreening = (try? c.decodeIfPresent(Bool.self, forKey: .descreening)) ?? d.descreening
        edgeFill = (try? c.decodeIfPresent(EdgeFill.self, forKey: .edgeFill)) ?? d.edgeFill
        edgeFillMm = (try? c.decodeIfPresent(Double.self, forKey: .edgeFillMm)) ?? d.edgeFillMm
        blankSensitivity = (try? c.decodeIfPresent(BlankSensitivity.self, forKey: .blankSensitivity)) ?? d.blankSensitivity
        bwThreshold = (try? c.decodeIfPresent(Int.self, forKey: .bwThreshold)) ?? d.bwThreshold
        punchHoleRemoval = (try? c.decodeIfPresent(Bool.self, forKey: .punchHoleRemoval)) ?? d.punchHoleRemoval
        autoRotate = (try? c.decodeIfPresent(Bool.self, forKey: .autoRotate)) ?? d.autoRotate
    }

    // MARK: Presets

    /// Applies a document preset (keeps blank sensitivity, threshold and edge fill, which are user preferences).
    public func applying(_ type: DocumentType) -> ImageAdjustments {
        var a = self
        a.documentType = type
        a.brightness = 0
        a.contrast = 0
        a.gamma = 1.0
        switch type {
        case .original:
            a.backgroundRemoval = .off
            a.textEnhancement = .off
            a.descreening = false
            a.dropout = .none
            a.colorEnhance = .none
            a.deskew = .paper
        case .text:
            a.backgroundRemoval = .standard
            a.textEnhancement = .standard
            a.descreening = false
            a.dropout = .none
            a.colorEnhance = .none
            a.deskew = .paperAndContent
        case .mixed:
            a.backgroundRemoval = .standard
            a.textEnhancement = .off
            a.descreening = false
            a.dropout = .none
            a.colorEnhance = .none
            a.deskew = .paperAndContent
            a.contrast = 0
            a.gamma = 1.0
        case .photo:
            a.backgroundRemoval = .off
            a.textEnhancement = .off
            a.descreening = true
            a.dropout = .none
            a.colorEnhance = .none
            a.deskew = .paper
        case .form:
            a.backgroundRemoval = .standard
            a.textEnhancement = .high
            a.descreening = false
            a.dropout = .red
            a.colorEnhance = .none
            a.deskew = .paperAndContent
        case .custom:
            return a
        }
        return a
    }

    /// Defaults matching each built-in mode's previous behavior.
    public static func defaults(for mode: ProcessingPipelineMode) -> ImageAdjustments {
        switch mode {
        case .scannerHardware: return ImageAdjustments().applying(.original)
        case .macDirectISP: return ImageAdjustments().applying(.text)
        }
    }

    // MARK: Derived properties

    public var hasToneCurve: Bool {
        brightness != 0 || contrast != 0 || abs(gamma - 1.0) > 0.005
    }

    public var hasChannelMix: Bool {
        dropout != .none || colorEnhance != .none
    }

    /// True when any option inside the collapsible "고급 옵션" section differs from its sensible default.
    public var hasNonDefaultAdvancedOptions: Bool {
        dropout != .none || colorEnhance != .none || descreening || punchHoleRemoval
            || edgeFill != .none || hasToneCurve || blankSensitivity != .standard || bwThreshold != 128
    }

    /// True when the current options match the recommended sensible defaults for `mode`.
    public func isRecommendedDefault(for mode: ProcessingPipelineMode) -> Bool {
        self == Self.defaults(for: mode)
    }

    /// True when the option set needs the Mac pipeline (i.e. the zero-decode hardware JPEG fast path can't be used).
    public var requiresMacProcessing: Bool {
        backgroundRemoval != .off || textEnhancement != .off || hasToneCurve || hasChannelMix
            || descreening || edgeFill != .none || deskew == .paperAndContent || punchHoleRemoval || autoRotate
    }

    public var macToneProfile: MacToneProfile {
        backgroundRemoval == .off ? .faithfulNatural : .adaptiveWhitePaper
    }

    public var bleedThroughStrength: Double {
        switch backgroundRemoval {
        case .off: return 0.0
        case .standard: return 0.22
        case .high: return 0.45
        }
    }

    public var unsharpIntensity: Double {
        switch textEnhancement {
        case .off: return 0.0
        case .standard: return 0.26
        case .high: return 0.50
        }
    }

    /// 256-entry tone curve: gamma, then contrast around mid-gray, then brightness offset.
    public func toneCurveLUT() -> [UInt8] {
        let g = max(0.2, min(5.0, gamma))
        let c = Double(max(-100, min(100, contrast))) / 100.0
        let slope = tan((c + 1.0) * Double.pi / 4.0) // -100 -> 0 (flat), 0 -> 1, +100 -> very steep
        let offset = Double(max(-100, min(100, brightness))) / 100.0 * 0.35
        return (0..<256).map { i in
            var x = Double(i) / 255.0
            x = pow(x, 1.0 / g)
            x = (x - 0.5) * min(slope, 12.0) + 0.5
            x += offset
            return UInt8(max(0.0, min(255.0, (x * 255.0).rounded())))
        }
    }
}

public extension ScanPreset {
    /// Effective adjustments (stored value, or the mode's default for presets saved before options existed).
    var resolvedAdjustments: ImageAdjustments {
        postProcessing.adjustments ?? ImageAdjustments.defaults(for: scanParameters.pipelineMode)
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
