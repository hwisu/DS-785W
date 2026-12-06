import Foundation

public struct InstalledDriverReport: Codable, Sendable {
    public struct ComponentStatus: Codable, Identifiable, Sendable {
        public var id: String { path }
        public let name: String
        public let path: String
        public let exists: Bool
        public let version: String?
    }

    public let modelName: String
    public let internalModelID: String
    public let vendorIDHex: String
    public let productIDHex: String
    public let opticalResolutions: [Int]
    public let maxInterpolatedResolution: Int
    public let maxLongPaperDots: Int
    public let officialJpegQualityByDPI: [String: Int]
    public let pushScanButtonCount: Int
    public let pushScanDefaultTarget: String
    public let components: [ComponentStatus]
    public let allCoreFrameworksReady: Bool
}

public enum InstalledDriverInspector {
    public static let coreFrameworkNames = [
        "Utility",
        "DataManager",
        "Scanner",
        "ImageProcessor",
        "ScanEngine",
        "EpsonScan2"
    ]

    public static func inspect() -> InstalledDriverReport {
        let fm = FileManager.default

        var modelName = DS785WConstants.modelName
        var maxInterpolated = DS785WConstants.maxUpscaledResolution
        var maxLongDots = DS785WConstants.maxLongPaperHeightDotsAt600DPI
        var pushTarget = "com.epson.Document-Capture"

        if let modelDict = NSDictionary(contentsOfFile: DS785WConstants.modelPlistPath) as? [String: Any],
           let hw = modelDict["HardwareInfo"] as? [String: Any] {
            if let m = hw["ESModelName"] as? String {
                modelName = m
            }
            if let longMax = hw["ESADFHeightMax"] as? Int {
                maxLongDots = longMax
            }
            if let res = hw["ESResolution"] as? [String: Any], let maxRes = res["Max"] as? Int {
                maxInterpolated = maxRes
            }
            if let pushDest = hw["ESPushScanEventDestination"] as? [String: String],
               let ww = pushDest["WW"] ?? pushDest["US"] {
                pushTarget = ww
            }
        }

        var opticalRes = DS785WConstants.opticalResolutions
        if let resDict = NSDictionary(contentsOfFile: DS785WConstants.resolutionTablePath) as? [String: Any],
           let resTable = resDict["Resolution"] as? [String: Any],
           let outputs = resTable["Output"] as? [Int] {
            opticalRes = Array(Set(outputs)).sorted()
        }

        var jpegMap: [String: Int] = [:]
        if let jpegDict = NSDictionary(contentsOfFile: DS785WConstants.jpegQualityTablePath) as? [String: Any],
           let table = jpegDict["JpegQuality"] as? [String: Any],
           let dpis = table["Resolution"] as? [Int],
           let qualities = table["Quality"] as? [Int] {
            for (dpi, q) in zip(dpis, qualities) {
                jpegMap["\(dpi)dpi"] = q
            }
        }

        var buttonCount = 30
        if let dcDict = NSDictionary(contentsOfFile: DS785WConstants.dcInfoPlistPath) as? [String: Any],
           let modelSection = dcDict["2C2"] as? [String: Any],
           let buttons = modelSection["buttons"] as? [[String: Any]] {
            buttonCount = buttons.count
        }

        var components: [InstalledDriverReport.ComponentStatus] = []
        var frameworksOK = true

        for fw in coreFrameworkNames {
            let fwBundle = "\(DS785WConstants.coreFrameworksDir)/\(fw).framework"
            let fwBinary = "\(fwBundle)/\(fw)"
            let exists = fm.fileExists(atPath: fwBinary)
            if !exists { frameworksOK = false }
            components.append(
                .init(
                    name: "\(fw).framework",
                    path: fwBundle,
                    exists: exists,
                    version: bundleVersion(at: fwBundle)
                )
            )
        }

        let extraBundles: [(String, String)] = [
            ("ES02C2 모델 정의 번들", DS785WConstants.modelBundlePath),
            ("macOS ICA 드라이버 (ES02C2)", DS785WConstants.icaDeviceBundlePath),
            ("TWAIN 데이터 소스 (ES02C2)", DS785WConstants.twainBundlePath),
            ("Epson Scan 2.app", DS785WConstants.epsonScan2AppPath),
            ("Epson Scan 2 Utility.app", DS785WConstants.epsonScan2UtilityAppPath),
            ("Document Capture.app", DS785WConstants.documentCaptureAppPath),
            ("Event Manager.app", DS785WConstants.eventManagerAppPath),
            ("Epson Scanner Monitor.app", DS785WConstants.scannerMonitorAppPath)
        ]

        for (label, path) in extraBundles {
            components.append(
                .init(
                    name: label,
                    path: path,
                    exists: fm.fileExists(atPath: path),
                    version: bundleVersion(at: path)
                )
            )
        }

        return InstalledDriverReport(
            modelName: modelName,
            internalModelID: DS785WConstants.internalModelID,
            vendorIDHex: String(format: "0x%04X", DS785WConstants.vendorID),
            productIDHex: String(format: "0x%04X", DS785WConstants.productID),
            opticalResolutions: opticalRes,
            maxInterpolatedResolution: maxInterpolated,
            maxLongPaperDots: maxLongDots,
            officialJpegQualityByDPI: jpegMap,
            pushScanButtonCount: buttonCount,
            pushScanDefaultTarget: pushTarget,
            components: components,
            allCoreFrameworksReady: frameworksOK
        )
    }

    private static func bundleVersion(at bundlePath: String) -> String? {
        guard let bundle = Bundle(path: bundlePath) else { return nil }
        return (bundle.infoDictionary?["CFBundleShortVersionString"] as? String)
            ?? (bundle.infoDictionary?["CFBundleVersion"] as? String)
    }
}
