import CoreGraphics
import Foundation

/// Physical scanner input unit (ESC/I-2 `#UNT` / eSCL `InputSource`).
public enum ScannerFunctionalUnit: Int, Codable, CaseIterable, Sendable, Hashable {
    case flatbed = 1
    case adf = 2

    public var displayName: String {
        switch self {
        case .flatbed: return "평판 (Flatbed)"
        case .adf: return "자동 급지대 (ADF)"
        }
    }
}

/// Wire-level hardware pixel format requested from the scanner sensor (distinct from Mac post-processing auto-color).
public enum HardwarePixelFormat: String, Codable, CaseIterable, Sendable, Hashable {
    case rgb24
    case grayscale8
    case monochrome1
}

/// Hardware model descriptor enabling the same ESC/I-2 + eSCL driver stack to target
/// Epson WorkForce DS/ES scanners and standard AirScan (eSCL) devices without hardcoding a single model.
public struct ScannerModelProfile: Codable, Hashable, Sendable, Identifiable {
    public let id: String
    public let displayName: String
    public let vendorID: UInt16
    public let productID: UInt16
    public let wireModelTokens: [String]
    public let supportedUnits: Set<ScannerFunctionalUnit>
    public let maxOpticalDPI: Int
    public let supportsESCI2: Bool
    public let supportsESCL: Bool
    public let wifiAdaptiveJPEGQualityCap: Bool

    public init(
        id: String,
        displayName: String,
        vendorID: UInt16,
        productID: UInt16,
        wireModelTokens: [String],
        supportedUnits: Set<ScannerFunctionalUnit>,
        maxOpticalDPI: Int = 600,
        supportsESCI2: Bool = true,
        supportsESCL: Bool = true,
        wifiAdaptiveJPEGQualityCap: Bool = true
    ) {
        self.id = id
        self.displayName = displayName
        self.vendorID = vendorID
        self.productID = productID
        self.wireModelTokens = wireModelTokens
        self.supportedUnits = supportedUnits
        self.maxOpticalDPI = maxOpticalDPI
        self.supportsESCI2 = supportsESCI2
        self.supportsESCL = supportsESCL
        self.wifiAdaptiveJPEGQualityCap = wifiAdaptiveJPEGQualityCap
    }

    public func matchesWireProductName(_ rawName: String?) -> Bool {
        guard let raw = rawName?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return false
        }
        guard !wireModelTokens.isEmpty else { return false }
        let upper = raw.uppercased()
        return wireModelTokens.contains { upper.contains($0.uppercased()) }
    }

    public static let ds785w = ScannerModelProfile(
        id: "epson-ds-785w",
        displayName: "EPSON DS-785W",
        vendorID: DS785WConstants.vendorID,
        productID: DS785WConstants.productID,
        wireModelTokens: ["785", "ES02C2"],
        supportedUnits: [.adf],
        maxOpticalDPI: 600,
        supportsESCI2: true,
        supportsESCL: true,
        wifiAdaptiveJPEGQualityCap: true
    )

    public static let ds570w = ScannerModelProfile(
        id: "epson-ds-570w",
        displayName: "EPSON DS-570W / DS-575W",
        vendorID: 0x04B8,
        productID: 0x015F,
        wireModelTokens: ["570", "575", "ES0112"],
        supportedUnits: [.adf],
        maxOpticalDPI: 600
    )

    public static let ds770 = ScannerModelProfile(
        id: "epson-ds-770",
        displayName: "EPSON DS-770 / DS-780N",
        vendorID: 0x04B8,
        productID: 0x015D,
        wireModelTokens: ["770", "780"],
        supportedUnits: [.adf],
        maxOpticalDPI: 600
    )

    public static let ds870 = ScannerModelProfile(
        id: "epson-ds-870",
        displayName: "EPSON DS-870 / DS-970",
        vendorID: 0x04B8,
        productID: 0x016B,
        wireModelTokens: ["870", "970"],
        supportedUnits: [.adf],
        maxOpticalDPI: 600
    )

    public static let es580w = ScannerModelProfile(
        id: "epson-es-580w",
        displayName: "EPSON ES-580W",
        vendorID: 0x04B8,
        productID: 0x0177,
        wireModelTokens: ["580", "ES01C0"],
        supportedUnits: [.adf],
        maxOpticalDPI: 600
    )

    public static let ds1630 = ScannerModelProfile(
        id: "epson-ds-1630",
        displayName: "EPSON DS-1630 / DS-1660W (ADF + Flatbed)",
        vendorID: 0x04B8,
        productID: 0x015E,
        wireModelTokens: ["1630", "1660"],
        supportedUnits: [.adf, .flatbed],
        maxOpticalDPI: 600
    )

    public static let genericESCL = ScannerModelProfile(
        id: "generic-escl",
        displayName: "AirScan (eSCL) 네트워크 스캐너",
        vendorID: 0x0000,
        productID: 0x0000,
        wireModelTokens: [],
        supportedUnits: [.adf, .flatbed],
        maxOpticalDPI: 600,
        supportsESCI2: false,
        supportsESCL: true,
        wifiAdaptiveJPEGQualityCap: false
    )

    public static let builtInProfiles: [ScannerModelProfile] = [
        .ds785w,
        .ds570w,
        .ds770,
        .ds870,
        .es580w,
        .ds1630,
        .genericESCL
    ]
}

/// Thread-safe registry of supported hardware scanner profiles.
/// `.ds785w` is always prioritized first; custom profiles can be registered at runtime for new models.
public final class ScannerModelRegistry: @unchecked Sendable {
    public static let shared = ScannerModelRegistry()

    private let lock = NSLock()
    private var profiles: [ScannerModelProfile]

    public init(profiles: [ScannerModelProfile] = ScannerModelProfile.builtInProfiles) {
        self.profiles = profiles
    }

    public var allProfiles: [ScannerModelProfile] {
        lock.withLock { profiles }
    }

    public var usbProfiles: [ScannerModelProfile] {
        lock.withLock {
            profiles.filter { $0.vendorID != 0 && $0.productID != 0 }
        }
    }

    public func register(_ profile: ScannerModelProfile) {
        lock.withLock {
            if let idx = profiles.firstIndex(where: { $0.id == profile.id }) {
                profiles[idx] = profile
            } else {
                profiles.append(profile)
            }
        }
    }

    public func matchingUSBProfile(vendorID: UInt16, productID: UInt16) -> ScannerModelProfile? {
        lock.withLock {
            profiles.first { $0.vendorID == vendorID && $0.productID == productID }
        }
    }

    public func matchingWireProfile(productName: String?) -> ScannerModelProfile? {
        lock.withLock {
            profiles.first { $0.matchesWireProductName(productName) }
        }
    }

    public func matchesKnownBonjourOrEpsonName(_ rawName: String) -> Bool {
        if rawName.localizedCaseInsensitiveContains("EPSON") {
            return true
        }
        return lock.withLock {
            profiles.contains { profile in
                profile.wireModelTokens.contains { rawName.localizedCaseInsensitiveContains($0) }
            }
        }
    }
}

/// Negotiated per-session hardware capabilities queried directly from the connected scanner (`INFO`/`CAPA` or `/eSCL/ScannerCapabilities`).
public struct ScannerCapabilities: Codable, Hashable, Sendable {
    public let productName: String
    public let firmwareVersion: String
    public let serialNumber: String
    public let supportedUnits: Set<ScannerFunctionalUnit>
    public let opticalResolutions: [Int]
    public let maxADFWidthInches: Double
    public let maxADFHeightInches: Double
    public let supportsDuplex: Bool
    public let supportsHardwareJPEG: Bool
    public let supportsUltrasonicDoubleFeed: Bool
    public let supportsPushScan: Bool
    public let isVerifiedHardwareIdentity: Bool

    public init(
        productName: String,
        firmwareVersion: String = "-",
        serialNumber: String = "-",
        supportedUnits: Set<ScannerFunctionalUnit> = [.adf],
        opticalResolutions: [Int] = DS785WConstants.opticalResolutions,
        maxADFWidthInches: Double = 8.50,
        maxADFHeightInches: Double = 15.50,
        supportsDuplex: Bool = true,
        supportsHardwareJPEG: Bool = true,
        supportsUltrasonicDoubleFeed: Bool = true,
        supportsPushScan: Bool = true,
        isVerifiedHardwareIdentity: Bool = false
    ) {
        self.productName = productName
        self.firmwareVersion = firmwareVersion
        self.serialNumber = serialNumber
        self.supportedUnits = supportedUnits
        self.opticalResolutions = opticalResolutions
        self.maxADFWidthInches = maxADFWidthInches
        self.maxADFHeightInches = maxADFHeightInches
        self.supportsDuplex = supportsDuplex
        self.supportsHardwareJPEG = supportsHardwareJPEG
        self.supportsUltrasonicDoubleFeed = supportsUltrasonicDoubleFeed
        self.supportsPushScan = supportsPushScan
        self.isVerifiedHardwareIdentity = isVerifiedHardwareIdentity
    }
}

/// Pure driver-layer capture specification (strictly hardware parameters: physical optical DPI,
/// functional unit, wire pixel format, ADF crop/skew/protection — free of Mac ISP, OCR, or PDF policies).
public struct HardwareCaptureSpec: Codable, Hashable, Sendable {
    public var unit: ScannerFunctionalUnit
    public var opticalDPI: Int
    public var duplex: Bool
    public var pixelFormat: HardwarePixelFormat
    public var transferFormat: ScanTransferFormat
    public var jpegQuality: Int
    public var skipHardwareEnhancement: Bool
    public var pageWidthMm: Double
    public var pageHeightMm: Double
    public var autoCrop: Bool
    public var inscribedAutoCrop: Bool
    public var overScan: Bool
    public var hardwareSkewCorrection: Bool
    public var brightness: Int
    public var contrast: Int
    public var threshold: Int
    public var backgroundRemoval: Int
    public var sharpnessLevel: Int
    public var lightIntensityFront: Int?
    public var lightIntensityBack: Int?
    public var customGammaValue: Double?
    public var doubleFeedPolicy: DoubleFeedPolicy
    public var doubleFeedRangeOffsetMm: Double?
    public var doubleFeedRangeLengthMm: Double?
    public var paperProtectionLevel: Int
    public var quietMode: Bool
    public var laminatedPaperMode: Bool
    public var cardMode: Bool
    public var skipBlankPagesHardware: Bool
    public var blankPageHardwareLevel: Int
    public var maxPages: Int
    public var rawOverrides: [String: Int]

    public init(
        unit: ScannerFunctionalUnit = .adf,
        opticalDPI: Int = 300,
        duplex: Bool = true,
        pixelFormat: HardwarePixelFormat = .rgb24,
        transferFormat: ScanTransferFormat = .hardwareJPEG,
        jpegQuality: Int = 90,
        skipHardwareEnhancement: Bool = false,
        pageWidthMm: Double = 210.0,
        pageHeightMm: Double = 297.0,
        autoCrop: Bool = true,
        inscribedAutoCrop: Bool = false,
        overScan: Bool = false,
        hardwareSkewCorrection: Bool = true,
        brightness: Int = 0,
        contrast: Int = 0,
        threshold: Int = 128,
        backgroundRemoval: Int = 0,
        sharpnessLevel: Int = 0,
        lightIntensityFront: Int? = nil,
        lightIntensityBack: Int? = nil,
        customGammaValue: Double? = nil,
        doubleFeedPolicy: DoubleFeedPolicy = .standard,
        doubleFeedRangeOffsetMm: Double? = nil,
        doubleFeedRangeLengthMm: Double? = nil,
        paperProtectionLevel: Int = 2,
        quietMode: Bool = false,
        laminatedPaperMode: Bool = false,
        cardMode: Bool = false,
        skipBlankPagesHardware: Bool = false,
        blankPageHardwareLevel: Int = 10,
        maxPages: Int = 0,
        rawOverrides: [String: Int] = [:]
    ) {
        self.unit = unit
        self.opticalDPI = min(DS785WConstants.maxSensorOpticalDPI, max(DS785WConstants.minResolution, opticalDPI))
        self.duplex = (unit == .flatbed) ? false : duplex
        self.pixelFormat = pixelFormat
        self.transferFormat = transferFormat
        self.jpegQuality = max(1, min(100, jpegQuality))
        self.skipHardwareEnhancement = skipHardwareEnhancement
        self.pageWidthMm = pageWidthMm
        self.pageHeightMm = pageHeightMm
        self.autoCrop = autoCrop
        self.inscribedAutoCrop = inscribedAutoCrop
        self.overScan = overScan
        self.hardwareSkewCorrection = hardwareSkewCorrection
        self.brightness = brightness
        self.contrast = contrast
        self.threshold = threshold
        self.backgroundRemoval = backgroundRemoval
        self.sharpnessLevel = sharpnessLevel
        self.lightIntensityFront = lightIntensityFront
        self.lightIntensityBack = lightIntensityBack
        self.customGammaValue = customGammaValue
        self.doubleFeedPolicy = doubleFeedPolicy
        self.doubleFeedRangeOffsetMm = doubleFeedRangeOffsetMm
        self.doubleFeedRangeLengthMm = doubleFeedRangeLengthMm
        self.paperProtectionLevel = paperProtectionLevel
        self.quietMode = quietMode
        self.laminatedPaperMode = laminatedPaperMode
        self.cardMode = cardMode
        self.skipBlankPagesHardware = skipBlankPagesHardware
        self.blankPageHardwareLevel = blankPageHardwareLevel
        self.maxPages = (unit == .flatbed) ? 1 : maxPages
        self.rawOverrides = rawOverrides
    }

    /// Translates legacy combined `ScanParameters` into a strict hardware-only `HardwareCaptureSpec`.
    public init(from legacy: ScanParameters) {
        let resolvedUnit: ScannerFunctionalUnit = (legacy.rawOverrides[ESCI2Key.functionalUnitType] == ScannerFunctionalUnit.flatbed.rawValue)
            ? .flatbed
            : .adf
        let resolvedFormat: HardwarePixelFormat = {
            switch legacy.colorMode {
            case .color24, .autoColor:
                return .rgb24
            case .grayscale8:
                return .grayscale8
            case .mono1:
                // Capture 8-bit grayscale/RGB in hardware so Mac Sauvola adaptive binarization has tonal data.
                return (legacy.pipelineMode == .macDirectISP) ? .rgb24 : .grayscale8
            }
        }()
        self.init(
            unit: resolvedUnit,
            opticalDPI: legacy.dpi,
            duplex: legacy.duplex,
            pixelFormat: resolvedFormat,
            transferFormat: legacy.transferFormat,
            jpegQuality: legacy.jpegQuality,
            skipHardwareEnhancement: legacy.skipHardwareEnhancement || legacy.pipelineMode == .macDirectISP,
            pageWidthMm: legacy.pageWidthMm,
            pageHeightMm: legacy.pageHeightMm,
            autoCrop: legacy.autoCrop,
            inscribedAutoCrop: legacy.inscribedAutoCrop,
            overScan: legacy.overScan,
            hardwareSkewCorrection: legacy.hardwareSkewCorrection,
            brightness: legacy.brightness,
            contrast: legacy.contrast,
            threshold: legacy.threshold,
            backgroundRemoval: legacy.backgroundRemoval,
            sharpnessLevel: legacy.sharpnessLevel,
            lightIntensityFront: legacy.lightIntensityFront,
            lightIntensityBack: legacy.lightIntensityBack,
            customGammaValue: legacy.customGammaValue,
            doubleFeedPolicy: legacy.doubleFeedPolicy,
            doubleFeedRangeOffsetMm: legacy.doubleFeedRangeOffsetMm,
            doubleFeedRangeLengthMm: legacy.doubleFeedRangeLengthMm,
            paperProtectionLevel: legacy.paperProtectionLevel,
            quietMode: legacy.quietMode,
            laminatedPaperMode: legacy.laminatedPaperMode,
            cardMode: legacy.cardMode,
            skipBlankPagesHardware: legacy.skipBlankPagesHardware,
            blankPageHardwareLevel: legacy.blankPageHardwareLevel,
            maxPages: legacy.maxPages,
            rawOverrides: legacy.rawOverrides
        )
    }

    public func toScanParameters(
        pipelineMode: ProcessingPipelineMode = .scannerHardware,
        colorMode: ScanColorMode? = nil
    ) -> ScanParameters {
        var overrides = rawOverrides
        if unit == .flatbed {
            overrides[ESCI2Key.functionalUnitType] = ScannerFunctionalUnit.flatbed.rawValue
        }
        let resolvedColor: ScanColorMode = colorMode ?? {
            switch pixelFormat {
            case .rgb24: return .color24
            case .grayscale8: return .grayscale8
            case .monochrome1: return .mono1
            }
        }()
        return ScanParameters(
            pipelineMode: pipelineMode,
            dpi: opticalDPI,
            duplex: duplex,
            colorMode: resolvedColor,
            transferFormat: transferFormat,
            jpegQuality: jpegQuality,
            skipHardwareEnhancement: skipHardwareEnhancement,
            pageWidthMm: pageWidthMm,
            pageHeightMm: pageHeightMm,
            autoCrop: autoCrop,
            inscribedAutoCrop: inscribedAutoCrop,
            overScan: overScan,
            hardwareSkewCorrection: hardwareSkewCorrection,
            brightness: brightness,
            contrast: contrast,
            threshold: threshold,
            backgroundRemoval: backgroundRemoval,
            sharpnessLevel: sharpnessLevel,
            lightIntensityFront: lightIntensityFront,
            lightIntensityBack: lightIntensityBack,
            customGammaValue: customGammaValue,
            doubleFeedPolicy: doubleFeedPolicy,
            doubleFeedRangeOffsetMm: doubleFeedRangeOffsetMm,
            doubleFeedRangeLengthMm: doubleFeedRangeLengthMm,
            paperProtectionLevel: paperProtectionLevel,
            quietMode: quietMode,
            laminatedPaperMode: laminatedPaperMode,
            cardMode: cardMode,
            skipBlankPagesHardware: skipBlankPagesHardware,
            blankPageHardwareLevel: blankPageHardwareLevel,
            maxPages: maxPages,
            rawOverrides: overrides
        )
    }
}
