import Foundation
import CoreGraphics

public enum DS785WConstants {
    public static let modelName = "EPSON DS-785W"
    public static let shortModelName = "DS-785W"
    public static let internalModelID = "ES02C2"
    public static let vendorID: UInt16 = 0x04B8
    public static let productID: UInt16 = 0x01A3
    public static let esciNetworkPort: UInt16 = 1865

    /// True physical CIS optical resolutions of DS-785W (`ESResolution0162.plist`).
    public static let opticalResolutions: [Int] = [50, 75, 100, 150, 200, 240, 300, 360, 400, 600]
    /// Selectable resolutions in UI/CLI: optical 75~600 dpi + 1200 dpi software upscale (no unsupported 2400/4800).
    public static let selectableResolutions: [Int] = [75, 100, 150, 200, 240, 300, 360, 400, 600, 1200]
    public static let maxSensorOpticalDPI = 600
    public static let minResolution = 50
    public static let maxUpscaledResolution = 1200
    public static let maxLongPaperHeightDotsAt600DPI = 60960 // ~2580mm @600dpi, up to 6096mm @300dpi

    public static let epsonScan2Root = "/Library/Image Capture/Support/EPSON/Epson Scan 2"
    public static let coreFrameworksDir = "\(epsonScan2Root)/Core"
    public static let modelBundlePath = "\(epsonScan2Root)/Models/ES02C2/ES02C2.bundle"
    public static let modelPlistPath = "\(modelBundlePath)/Contents/Resources/All/ES02C2.plist"
    public static let dcInfoPlistPath = "\(modelBundlePath)/Contents/Resources/DCinfo.plist"
    public static let resolutionTablePath = "\(epsonScan2Root)/Models/Common/Tables/Resolution.bundle/Contents/Resources/Resolution/ESResolution0162.plist"
    public static let jpegQualityTablePath = "\(epsonScan2Root)/Models/Common/Tables/JpegQuality.bundle/Contents/Resources/JpegQuality/ESJpegQuality0002.plist"
    public static let icaDeviceBundlePath = "/Library/Image Capture/Devices/EPSON ES02C2.app"
    public static let twainBundlePath = "/Library/Image Capture/TWAIN Data Sources/Epson Scan 2 ES02C2.ds"
    public static let epsonScan2AppPath = "/Applications/Epson Software/Epson Scan 2.app"
    public static let epsonScan2UtilityAppPath = "/Applications/Epson Software/Epson Scan 2 Utility.app"
    public static let documentCaptureAppPath = "/Applications/Epson Software/Document Capture.app"
    public static let eventManagerAppPath = "/Applications/Epson Software/Event Manager.app"
    public static let scannerMonitorAppPath = "/Library/Application Support/Epson/Scanner/ScannerMonitor/Epson Scanner Monitor.app"
}

public enum ScannerConnectionMode: String, Codable, CaseIterable, Sendable {
    case auto = "auto"
    case usb = "usb"
    case wifi = "wifi"

    public var displayName: String {
        switch self {
        case .auto: return "자동 (USB 우선)"
        case .usb: return "USB 케이블"
        case .wifi: return "Wi-Fi 네트워크"
        }
    }
}

public enum ScannerConnectionTarget: Codable, Hashable, Sendable {
    case auto
    case usb(locationID: UInt32, name: String)
    case network(host: String, esciPort: UInt16 = 1865, esclPort: UInt16? = nil, name: String = "EPSON DS-785W")
    case virtualScanner(path: String)

    public var isUSB: Bool {
        if case .usb = self { return true }
        return false
    }

    public var isNetwork: Bool {
        if case .network = self { return true }
        return false
    }

    public var displayName: String {
        switch self {
        case .auto:
            return "자동 탐색 (USB + Wi-Fi)"
        case let .usb(locationID, name):
            return "\(name) [USB 0x\(String(locationID, radix: 16))]"
        case let .network(host, esciPort, _, name):
            return "\(name) [Wi-Fi \(host):\(esciPort)]"
        case let .virtualScanner(path):
            return "가상 스캐너 (\((path as NSString).lastPathComponent))"
        }
    }
}

public enum CapabilityCategory: String, Codable, CaseIterable, Sendable {
    case sensorAndQuality = "센서·광원·화질"
    case mechanicalCalibration = "기구·급지 영점 보정"
    case protectionAndFeed = "특수원고·이중급지·보호"
    case autoFeeding = "자동 급지(AFM)"
    case countersAndHealth = "소모품·진단 카운터"
    case powerAndSystem = "전원·절전·시스템"
}

public struct CapabilityDescriptor: Identifiable, Codable, Hashable, Sendable {
    public var id: String { key }
    public let key: String
    public let title: String
    public let summary: String
    public let category: CapabilityCategory
    public let hiddenInOfficialUI: Bool

    public init(
        key: String,
        title: String,
        summary: String,
        category: CapabilityCategory,
        hiddenInOfficialUI: Bool
    ) {
        self.key = key
        self.title = title
        self.summary = summary
        self.category = category
        self.hiddenInOfficialUI = hiddenInOfficialUI
    }
}

/// Verified KVC keys exposed by `ESCI2Scanner` in Epson's `Scanner.framework`.
public enum ESCI2Key {
    // Priority keys (must be configured first per `ESCI2Scanner.priorKeys`)
    public static let functionalUnitType = "functionalUnitType"
    public static let xResolution = "xResolution"
    public static let yResolution = "yResolution"
    public static let xOffsetMargin = "xOffsetMargin"
    public static let yOffsetMargin = "yOffsetMargin"
    public static let colorFormat = "colorFormat"
    public static let scanArea = "scanArea"
    public static let scanAreaInPixel = "scanAreaInPixel"
    public static let scanSize = "scanSize"
    public static let scanSizeInPixel = "scanSizeInPixel"
    public static let maxScanSize = "maxScanSize"
    public static let maxScanSizeInLongLength = "maxScanSizeInLongLength"
    public static let minScanSize = "minScanSize"
    public static let autoCropping = "autoCropping"
    public static let colorMatrixMode = "colorMatrixMode"
    public static let colorMatrix = "colorMatrix"
    public static let imageFormat = "imageFormat"

    // Sensor, ISP & Image Quality
    public static let jpegQuality = "JPEGQuality"
    public static let skipImageEnhancement = "skipImageEnhancement"
    public static let lightIntensityFB = "lightIntensityFB"
    public static let lightIntensityBack = "lightIntensityBack"
    public static let gammaMode = "gammaMode"
    public static let gammaScale = "gammaScale"
    public static let gammaTableRed = "gammaTableRed"
    public static let gammaTableGreen = "gammaTableGreen"
    public static let gammaTableBlue = "gammaTableBlue"
    public static let gammaTableMono = "gammaTableMono"
    public static let brightness = "brightness"
    public static let contrast = "contrast"
    public static let threshold = "threshold"
    public static let sharpnessFilterLevel = "sharpnessFilterLevel"
    public static let backgroundRemoval = "backGroundRemoval" // Exact Epson KVC spelling
    public static let bgColor = "BGColor"
    public static let eDocumentMode = "eDocumentMode"
    public static let detectBlankPageEnabled = "detectBlankPageEnabled"
    public static let detectBlankPageLevel = "detectBlankPageLevel"
    public static let detectColorTypeEnabled = "detectColorTypeEnabled"

    // Mechanical & Geometry Calibration
    public static let duplex = "duplex"
    public static let documentTopCorrectionFront = "documentTopCorrectionFront"
    public static let documentTopCorrectionBack = "documentTopCorrectionBack"
    public static let documentDriveCorrectionFront = "documentDriveCorrectionFront"
    public static let documentDriveCorrectionBack = "documentDriveCorrectionBack"
    public static let documentFeederBGLevelFront = "documentFeederBGLevelFront"
    public static let documentFeederBGLevelBack = "documentFeederBGLevelBack"
    public static let overScan = "overScan"
    public static let overScanForCropping = "overScanForCropping"
    public static let autoCroppingInscribed = "autoCroppingInscribed"
    public static let skewCorrection = "skewCorrection"
    public static let edgeFillColor = "edgeFillColor"
    public static let edgeFillWidthTop = "edgeFillWidthTop"
    public static let edgeFillWidthBottom = "edgeFillWidthBottom"
    public static let edgeFillWidthLeft = "edgeFillWidthLeft"
    public static let edgeFillWidthRight = "edgeFillWidthRight"
    public static let paperEndDetection = "paperEndDetection"

    // Ultrasonic Double-Feed, Paper Protection & Media Modes
    public static let doubleFeedDetection = "doubleFeedDetection"
    public static let doubleFeedDetectionRangeOffset = "doubleFeedDetectionRangeOffset"
    public static let doubleFeedDetectionRangeLength = "doubleFeedDetectionRangeLength"
    public static let behaviorWhenDoubleFeed = "behaviorWhenDoubleFeed"
    public static let imageDoubleFeedDetection = "imageDoubleFeedDetection"
    public static let lengthDoubleFeedDetection = "lengthDoubleFeedDetection"
    public static let lengthDoubleFeedDetectionLength = "lengthDoubleFeedDetectionLength"
    public static let adfPaperProtection = "adfPaperProtection"
    public static let imagePaperProtection = "imagePaperProtection"
    public static let quietMode = "quietMode"
    public static let laminatedPaperMode = "laminatedPaperMode"
    public static let cardScanning = "cardScanning"
    public static let carrierSheetDetection = "carrierSheetDeteciton" // Exact Epson KVC spelling
    public static let passportCRSheet = "passportCRSheet"
    public static let pagesToBeScanned = "pagesToBeScanned"

    // Auto Feeding Mode (AFM)
    public static let autoFeedingMode = "autoFeedingMode"
    public static let continuousAutoFeedingMode = "continuousAutoFeedingMode"
    public static let autoFeedingModeTimeout = "autoFeedingModeTimeout"
    public static let documentLoaded = "documentLoaded"

    // Counters, Sensors & Diagnostics
    public static let productName = "productName"
    public static let productVersion = "productVersion"
    public static let serialNumber = "serialNumber"
    public static let firstPCConnectionDate = "firstPCConnectionDate"
    public static let scanCounter = "scanCounter"
    public static let simplexScanCounter = "simplexScanCounter"
    public static let duplexScanCounter = "duplexScanCounter"
    public static let simplexCardScanCounter = "simplexCardScanCounter"
    public static let duplexCardScanCounter = "duplexCardScanCounter"
    public static let specialDocumentCounter = "specialDocumentCounter"
    public static let pickupRollerCounter = "pickupRollerCounter"
    public static let pickupRollerLifeLimit = "pickupRollerLifeLimit"
    public static let pickupRollerNearend = "pickupRollerNearend"
    public static let retardRollerCounter = "retardRollerCounter"
    public static let retardRollerLifeLimit = "retardRollerLifeLimit"
    public static let separationPadCounter = "separationPadCounter"
    public static let separationPadLifeLimit = "separationPadLifeLimit"
    public static let rollerKitCounter = "rollerKitCounter"
    public static let rollerKitLifeLimit = "rollerKitLifeLimit"
    public static let paperJamCounter = "paperJamCounter"
    public static let ultraSonicDoubleFeedCounter = "ultraSonicDoubleFeedCounter"
    public static let lengthDoubleFeedCounter = "lengthDoubleFeedCounter"
    public static let imageDoubleFeedCounter = "imageDoubleFeedCounter"
    public static let paperProtectionCounter = "paperProtectionCounter"
    public static let cleaningWarningCounter = "cleaningWarningCounter"
    public static let sensorGlassStatus = "sensorGlassStatus"
    public static let sensorGlassDirtSensitivity = "sensorGlassDirtSensitivity"
    public static let errorStatus = "errorStatus"
    public static let errorCode = "errorCode"
    public static let warningStatus = "warningStatus"

    // Power & System
    public static let powerSaveTime = "powerSaveTime"
    public static let powerOffTime = "powerOffTime"
    public static let powerOffTime2nd = "powerOffTime2nd"
    public static let nonConnectPowerOff = "nonConnectPowerOff"
    public static let directPowerOn = "directPowerOn"
    public static let adminLockEnabled = "adminLockEnabled"
    public static let workFolder = "workFolder"

    public static let curatedCatalog: [CapabilityDescriptor] = [
        CapabilityDescriptor(
            key: skipImageEnhancement,
            title: "내장 이미지 보정 완전 우회 (Pure RAW)",
            summary: "스캐너 내부 ISP 보정을 건너뛰고 순수 센서 데이터를 그대로 수신합니다.",
            category: .sensorAndQuality,
            hiddenInOfficialUI: true
        ),
        CapabilityDescriptor(
            key: jpegQuality,
            title: "하드웨어 JPEG 압축 품질 (1~100)",
            summary: "공식 드라이버가 300dpi에서 품질을 80으로 강제 하향하는 제한을 풀어 95~100 고화질을 유지합니다.",
            category: .sensorAndQuality,
            hiddenInOfficialUI: true
        ),
        CapabilityDescriptor(
            key: lightIntensityFB,
            title: "전면 CIS 광원 밝기 미세 제어",
            summary: "전면 스캔 LED 광원 세기를 직접 조절합니다.",
            category: .sensorAndQuality,
            hiddenInOfficialUI: true
        ),
        CapabilityDescriptor(
            key: lightIntensityBack,
            title: "후면 CIS 광원 밝기 미세 제어",
            summary: "양면 스캔 시 전·후면 밝기 편차를 하드웨어 광원 단계에서 맞춥니다.",
            category: .sensorAndQuality,
            hiddenInOfficialUI: true
        ),
        CapabilityDescriptor(
            key: documentTopCorrectionFront,
            title: "전면 상단 스캔 시작 오프셋 영점 보정",
            summary: "전면 급지 시 문서 상단이 잘리거나 여백이 밀리는 현상을 기구 레지스터로 보정합니다.",
            category: .mechanicalCalibration,
            hiddenInOfficialUI: true
        ),
        CapabilityDescriptor(
            key: documentTopCorrectionBack,
            title: "후면 상단 스캔 시작 오프셋 영점 보정",
            summary: "후면 급지 시 상단 시작 위치 오차를 독립적으로 보정합니다.",
            category: .mechanicalCalibration,
            hiddenInOfficialUI: true
        ),
        CapabilityDescriptor(
            key: documentDriveCorrectionFront,
            title: "전면 모터 이송 배율(세로 비율) 보정",
            summary: "롤러 마모 등에 따른 세로 길이 늘어남/줄어듦을 모터 이송 보정치로 맞춥니다.",
            category: .mechanicalCalibration,
            hiddenInOfficialUI: true
        ),
        CapabilityDescriptor(
            key: documentDriveCorrectionBack,
            title: "후면 모터 이송 배율(세로 비율) 보정",
            summary: "후면 세로 비율 오차를 독립 보정합니다.",
            category: .mechanicalCalibration,
            hiddenInOfficialUI: true
        ),
        CapabilityDescriptor(
            key: autoCroppingInscribed,
            title: "하드웨어 내접(Inscribed) 자동 크롭",
            summary: "기울어진 원고에서 바깥 검은 삼각형 여백이 남지 않도록 원고 안쪽 경계로 깔끔히 크롭합니다.",
            category: .mechanicalCalibration,
            hiddenInOfficialUI: true
        ),
        CapabilityDescriptor(
            key: overScan,
            title: "오버스캔 (경계 바깥 여유 스캔)",
            summary: "원고 상하좌우 끝단 잘림을 막기 위해 경계 너머까지 여유 있게 캡처합니다.",
            category: .mechanicalCalibration,
            hiddenInOfficialUI: true
        ),
        CapabilityDescriptor(
            key: doubleFeedDetectionRangeOffset,
            title: "초음파 이중급지 감지 시작 위치 (mm)",
            summary: "영수증·포스트잇·견출지가 붙은 상단 구간을 건너뛰고 이중급지를 감지합니다.",
            category: .protectionAndFeed,
            hiddenInOfficialUI: true
        ),
        CapabilityDescriptor(
            key: doubleFeedDetectionRangeLength,
            title: "초음파 이중급지 감지 구간 길이 (mm)",
            summary: "특정 구간에서만 초음파 센서를 활성화해 오탐 정지를 방지합니다.",
            category: .protectionAndFeed,
            hiddenInOfficialUI: true
        ),
        CapabilityDescriptor(
            key: behaviorWhenDoubleFeed,
            title: "이중급지 감지 시 동작 정책",
            summary: "이중급지 감지 즉시 급지를 멈출지, 경고 후 계속 스캔할지 결정합니다.",
            category: .protectionAndFeed,
            hiddenInOfficialUI: true
        ),
        CapabilityDescriptor(
            key: adfPaperProtection,
            title: "원고 보호(구겨짐·스테이플 감지) 민감도",
            summary: "급지 이상음/기울어짐 발생 시 원고가 찢어지기 전에 즉시 정지시키는 민감도입니다.",
            category: .protectionAndFeed,
            hiddenInOfficialUI: false
        ),
        CapabilityDescriptor(
            key: laminatedPaperMode,
            title: "코팅지·특수용지 급지 모드",
            summary: "코팅된 용지나 사진 원고 급지 시 롤러 미끄러짐과 센서 오작동을 줄입니다.",
            category: .protectionAndFeed,
            hiddenInOfficialUI: true
        ),
        CapabilityDescriptor(
            key: quietMode,
            title: "저소음·저속 안정 급지 모드",
            summary: "얇은 종이(갱지·고서)나 야간 작업 시 모터 속도와 소음을 낮춰 안전하게 스캔합니다.",
            category: .protectionAndFeed,
            hiddenInOfficialUI: false
        ),
        CapabilityDescriptor(
            key: autoFeedingModeTimeout,
            title: "자동 급지(AFM) 연속 투입 대기 시간",
            summary: "급지대에 원고를 올리면 자동 시작하는 AFM 모드의 추가 원고 대기 타이머입니다.",
            category: .autoFeeding,
            hiddenInOfficialUI: true
        ),
        CapabilityDescriptor(
            key: sensorGlassDirtSensitivity,
            title: "센서 유리 오염 감지 민감도",
            summary: "CIS 유리면 먼지로 인한 세로줄 발생을 사전에 감지하는 민감도입니다.",
            category: .countersAndHealth,
            hiddenInOfficialUI: false
        ),
        CapabilityDescriptor(
            key: directPowerOn,
            title: "전원 연결 시 자동 켜짐 (Direct Power On)",
            summary: "멀티탭/스마트플러그 전원이 들어오면 본체 전원 버튼을 누르지 않아도 즉시 켜집니다.",
            category: .powerAndSystem,
            hiddenInOfficialUI: true
        ),
        CapabilityDescriptor(
            key: powerSaveTime,
            title: "절전(슬립) 진입 시간 (분)",
            summary: "대기 상태에서 절전 모드로 전환되는 시간을 설정합니다.",
            category: .powerAndSystem,
            hiddenInOfficialUI: false
        ),
        CapabilityDescriptor(
            key: powerOffTime,
            title: "자동 전원 꺼짐 타이머 (분)",
            summary: "미사용 시 자동으로 전원을 끄는 시간을 설정합니다 (0 = 끄지 않음).",
            category: .powerAndSystem,
            hiddenInOfficialUI: false
        )
    ]
}

public struct ScannerHealthSnapshot: Codable, Sendable {
    public var capturedAt: Date
    public var productName: String
    public var firmwareVersion: String
    public var serialNumber: String
    public var documentLoaded: Bool
    public var errorStatus: Int
    public var errorCode: Int
    public var sensorGlassStatus: Int
    public var sensorGlassDirtSensitivity: Int

    public var totalScans: Int
    public var simplexScans: Int
    public var duplexScans: Int
    public var pickupRollerCount: Int
    public var pickupRollerLifeLimit: Int
    public var retardRollerCount: Int
    public var retardRollerLifeLimit: Int
    public var separationPadCount: Int
    public var separationPadLifeLimit: Int
    public var rollerKitCount: Int
    public var rollerKitLifeLimit: Int

    public var paperJamCount: Int
    public var ultraSonicDoubleFeedCount: Int
    public var paperProtectionCount: Int

    public var powerSaveMinutes: Int
    public var powerOffMinutes: Int
    public var directPowerOn: Int

    public var topCorrectionFront: Int
    public var topCorrectionBack: Int
    public var driveCorrectionFront: Int
    public var driveCorrectionBack: Int

    public init(
        capturedAt: Date = Date(),
        productName: String = DS785WConstants.modelName,
        firmwareVersion: String = "-",
        serialNumber: String = "-",
        documentLoaded: Bool = false,
        errorStatus: Int = 0,
        errorCode: Int = 0,
        sensorGlassStatus: Int = 0,
        sensorGlassDirtSensitivity: Int = 1,
        totalScans: Int = 0,
        simplexScans: Int = 0,
        duplexScans: Int = 0,
        pickupRollerCount: Int = 0,
        pickupRollerLifeLimit: Int = 200_000,
        retardRollerCount: Int = 0,
        retardRollerLifeLimit: Int = 200_000,
        separationPadCount: Int = 0,
        separationPadLifeLimit: Int = 200_000,
        rollerKitCount: Int = 0,
        rollerKitLifeLimit: Int = 200_000,
        paperJamCount: Int = 0,
        ultraSonicDoubleFeedCount: Int = 0,
        paperProtectionCount: Int = 0,
        powerSaveMinutes: Int = 15,
        powerOffMinutes: Int = 60,
        directPowerOn: Int = 0,
        topCorrectionFront: Int = 0,
        topCorrectionBack: Int = 0,
        driveCorrectionFront: Int = 0,
        driveCorrectionBack: Int = 0
    ) {
        self.capturedAt = capturedAt
        self.productName = productName
        self.firmwareVersion = firmwareVersion
        self.serialNumber = serialNumber
        self.documentLoaded = documentLoaded
        self.errorStatus = errorStatus
        self.errorCode = errorCode
        self.sensorGlassStatus = sensorGlassStatus
        self.sensorGlassDirtSensitivity = sensorGlassDirtSensitivity
        self.totalScans = totalScans
        self.simplexScans = simplexScans
        self.duplexScans = duplexScans
        self.pickupRollerCount = pickupRollerCount
        self.pickupRollerLifeLimit = pickupRollerLifeLimit
        self.retardRollerCount = retardRollerCount
        self.retardRollerLifeLimit = retardRollerLifeLimit
        self.separationPadCount = separationPadCount
        self.separationPadLifeLimit = separationPadLifeLimit
        self.rollerKitCount = rollerKitCount
        self.rollerKitLifeLimit = rollerKitLifeLimit
        self.paperJamCount = paperJamCount
        self.ultraSonicDoubleFeedCount = ultraSonicDoubleFeedCount
        self.paperProtectionCount = paperProtectionCount
        self.powerSaveMinutes = powerSaveMinutes
        self.powerOffMinutes = powerOffMinutes
        self.directPowerOn = directPowerOn
        self.topCorrectionFront = topCorrectionFront
        self.topCorrectionBack = topCorrectionBack
        self.driveCorrectionFront = driveCorrectionFront
        self.driveCorrectionBack = driveCorrectionBack
    }

    public var rollerUsageRatio: Double {
        let count = max(pickupRollerCount, rollerKitCount)
        let limit = max(pickupRollerLifeLimit, rollerKitLifeLimit, 1)
        return min(1.0, Double(count) / Double(limit))
    }
}

public enum ProcessingPipelineMode: String, Codable, CaseIterable, Sendable {
    /// Disables all in-scanner ISP (RAW, skipImageEnhancement, linear 1:1 LUT, no sharpen/bg-clip/deskew)
    /// and reconstructs color, tone, geometry, and sharpness in 32-bit float on the Mac.
    case macDirectISP = "mac_isp"
    /// Uses DS-785W's built-in ASIC image processing & hardware JPEG compression for maximum transfer speed.
    case scannerHardware = "scanner_hw"

    public var displayName: String {
        switch self {
        case .macDirectISP: return "Mac 직접 처리 (스캐너 후처리 끔)"
        case .scannerHardware: return "스캐너 내장 처리 (고속)"
        }
    }
}

public enum MacToneProfile: String, Codable, CaseIterable, Sendable {
    /// Preserves faint pencil/stamps/watermarks (`180..235`) that aggressive in-scanner highlight clipping removes.
    case documentBalanced = "document_balanced"
    /// Flattens uneven paper illumination and reverse-side bleed-through into clean white paper.
    case adaptiveWhitePaper = "adaptive_white"
    /// Sensor color only, zero highlight/shadow curve modification (photos/art).
    case faithfulNatural = "faithful_natural"

    public var displayName: String {
        switch self {
        case .documentBalanced: return "문서 표준 (연필·도장 계조 보존)"
        case .adaptiveWhitePaper: return "배경 백색화 (갱지·뒷비침 억제)"
        case .faithfulNatural: return "원본 계조 유지 (사진·인쇄물)"
        }
    }
}

public enum ScanColorMode: String, Codable, CaseIterable, Sendable {
    case color24 = "color24"
    case grayscale8 = "grayscale8"
    case mono1 = "mono1"
    case autoColor = "auto"

    public var displayName: String {
        switch self {
        case .color24: return "24-bit 컬러"
        case .grayscale8: return "8-bit 그레이스케일"
        case .mono1: return "1-bit 흑백(이진화)"
        case .autoColor: return "자동 컬러/흑백 감지"
        }
    }
}

public enum ScanTransferFormat: String, Codable, CaseIterable, Sendable {
    case rawLossless = "raw"
    case hardwareJPEG = "jpeg"

    public var displayName: String {
        switch self {
        case .rawLossless: return "무압축 센서 원본 (Lossless RAW)"
        case .hardwareJPEG: return "하드웨어 고속 JPEG"
        }
    }
}

public enum DoubleFeedPolicy: String, Codable, CaseIterable, Sendable {
    case off = "off"
    case standard = "standard"
    case highSensitivity = "high"
    case rangedZone = "ranged"

    public var displayName: String {
        switch self {
        case .off: return "끄기 (봉투·두꺼운 용지·부착물)"
        case .standard: return "표준 초음파 감지"
        case .highSensitivity: return "고감도 초음파 감지"
        case .rangedZone: return "특정 구간 지정 감지 (포스트잇·영수증 우회)"
        }
    }
}

public struct ScanParameters: Codable, Hashable, Sendable {
    public var pipelineMode: ProcessingPipelineMode
    public var dpi: Int
    public var duplex: Bool
    public var colorMode: ScanColorMode
    public var transferFormat: ScanTransferFormat
    public var jpegQuality: Int
    public var skipHardwareEnhancement: Bool

    // Paper size (mm) - nil means auto-crop / full ADF width
    public var pageWidthMm: Double
    public var pageHeightMm: Double
    public var autoCrop: Bool
    public var inscribedAutoCrop: Bool
    public var overScan: Bool
    public var hardwareSkewCorrection: Bool

    // Optical & Tone
    public var brightness: Int
    public var contrast: Int
    public var threshold: Int
    public var backgroundRemoval: Int
    public var sharpnessLevel: Int
    public var lightIntensityFront: Int?
    public var lightIntensityBack: Int?
    public var customGammaValue: Double?

    // Mechanical & Protection
    public var doubleFeedPolicy: DoubleFeedPolicy
    public var doubleFeedRangeOffsetMm: Double?
    public var doubleFeedRangeLengthMm: Double?
    public var paperProtectionLevel: Int
    public var quietMode: Bool
    public var laminatedPaperMode: Bool
    public var cardMode: Bool
    public var skipBlankPagesHardware: Bool
    public var blankPageHardwareLevel: Int
    public var maxPages: Int // 0 = all sheets in ADF

    // Raw KVC overrides for any of the 159 ESCI2Scanner keys
    public var rawOverrides: [String: Int]

    public init(
        pipelineMode: ProcessingPipelineMode = .macDirectISP,
        dpi: Int = 300,
        duplex: Bool = true,
        colorMode: ScanColorMode = .color24,
        transferFormat: ScanTransferFormat = .rawLossless,
        jpegQuality: Int = 96,
        skipHardwareEnhancement: Bool = true,
        pageWidthMm: Double = 210.0,
        pageHeightMm: Double = 297.0,
        autoCrop: Bool = true,
        inscribedAutoCrop: Bool = false,
        overScan: Bool = false,
        hardwareSkewCorrection: Bool = false,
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
        self.pipelineMode = pipelineMode
        self.dpi = dpi
        self.duplex = duplex
        self.colorMode = colorMode
        self.transferFormat = transferFormat
        self.jpegQuality = jpegQuality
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
        self.maxPages = maxPages
        self.rawOverrides = rawOverrides
    }

    public var isNativeOpticalDPI: Bool {
        DS785WConstants.opticalResolutions.contains(dpi)
    }
}

public enum ScannedSurface: String, Codable, Sendable {
    case front = "front"
    case back = "back"
}

/// Hardware-calibrated ADF backing/roller background RGB & tolerance read via KVC
/// (`documentFeederBGLevelFront` / `documentFeederBGLevelBack`) for Chebyshev chromatic segmentation.
public struct PlatenBGLevel: Codable, Hashable, Sendable {
    public let red: UInt8
    public let redWidth: UInt8
    public let green: UInt8
    public let greenWidth: UInt8
    public let blue: UInt8
    public let blueWidth: UInt8
    public let mono: UInt8
    public let monoWidth: UInt8

    public init(
        red: UInt8 = 106,
        redWidth: UInt8 = 26,
        green: UInt8 = 108,
        greenWidth: UInt8 = 26,
        blue: UInt8 = 110,
        blueWidth: UInt8 = 26,
        mono: UInt8 = 108,
        monoWidth: UInt8 = 26
    ) {
        self.red = red
        self.redWidth = redWidth
        self.green = green
        self.greenWidth = greenWidth
        self.blue = blue
        self.blueWidth = blueWidth
        self.mono = mono
        self.monoWidth = monoWidth
    }

    public var lumaCenter: UInt8 {
        let y = (77 * Int(red) + 150 * Int(green) + 29 * Int(blue) + 128) >> 8
        return UInt8(clamping: y > 0 ? y : Int(mono))
    }

    public var lumaHalfRange: Int {
        let w = max(Int(monoWidth), max(Int(redWidth), max(Int(greenWidth), Int(blueWidth))))
        return max(18, min(46, w + 10))
    }

    public var lumaUpperBound: UInt8 {
        UInt8(clamping: min(172, Int(lumaCenter) + lumaHalfRange))
    }

    @inline(__always)
    public func isPlatenPixel(r: UInt8, g: UInt8, b: UInt8) -> Bool {
        let tr = max(20, Int(redWidth) + 10)
        let tg = max(20, Int(greenWidth) + 10)
        let tb = max(20, Int(blueWidth) + 10)
        return abs(Int(r) - Int(red)) <= tr
            && abs(Int(g) - Int(green)) <= tg
            && abs(Int(b) - Int(blue)) <= tb
    }

    @inline(__always)
    public func isPlatenLuma(_ y: UInt8) -> Bool {
        abs(Int(y) - Int(lumaCenter)) <= lumaHalfRange
    }
}

public struct ScannedPage {
    public let pageIndex: Int
    public let paperSerial: Int
    public let surface: ScannedSurface
    public let cgImage: CGImage
    public let dpi: Int
    public let doubleFeedDetected: Bool
    public let platenBGLevel: PlatenBGLevel?

    public init(
        pageIndex: Int,
        paperSerial: Int,
        surface: ScannedSurface,
        cgImage: CGImage,
        dpi: Int,
        doubleFeedDetected: Bool = false,
        platenBGLevel: PlatenBGLevel? = nil
    ) {
        self.pageIndex = pageIndex
        self.paperSerial = paperSerial
        self.surface = surface
        self.cgImage = cgImage
        self.dpi = dpi
        self.doubleFeedDetected = doubleFeedDetected
        self.platenBGLevel = platenBGLevel
    }
}
