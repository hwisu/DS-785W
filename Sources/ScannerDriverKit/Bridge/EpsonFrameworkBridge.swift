import Foundation
import ObjectiveC
import CoreGraphics
import CoreServices
import ImageIO

public typealias ScannerDriverError = DS785WBridgeError

public enum DS785WBridgeError: LocalizedError {
    case frameworksNotInstalled(missing: [String])
    case classUnavailable(String)
    case interfaceInitFailed(String)
    case interfaceOpenFailed(code: Int)
    case scannerOpenFailed(code: Int32)
    case scannerCaptureFailed(code: Int32)
    case scanFailed(message: String)
    case noScannerFound
    case usbScannerNotFound
    case wifiScannerNotFound
    // Typed hardware/driver domain errors (replacing raw magic numbers and string-matching control flow)
    case adfPaperEmpty
    case paperJam
    case doubleFeedDetected
    case coverOpen
    case deviceBusy
    case transportTimeout(seconds: Int)
    case unverifiedDevice(displayName: String)

    public var isRetryableTransportFailure: Bool {
        switch self {
        case .interfaceOpenFailed, .deviceBusy, .transportTimeout:
            return true
        case let .scannerOpenFailed(code), let .scannerCaptureFailed(code):
            return [101, 202, 203, 300, 304].contains(code)
        default:
            return false
        }
    }

    public var isADFPaperEmpty: Bool {
        switch self {
        case .adfPaperEmpty:
            return true
        case let .scannerOpenFailed(code):
            return code == 302
        default:
            return false
        }
    }

    public static func isRetryable(_ error: Error) -> Bool {
        (error as? DS785WBridgeError)?.isRetryableTransportFailure ?? false
    }

    public static func isPaperEmpty(_ error: Error) -> Bool {
        (error as? DS785WBridgeError)?.isADFPaperEmpty ?? false
    }

    public var errorDescription: String? {
        switch self {
        case let .frameworksNotInstalled(missing):
            return "엡손 코어 프레임워크를 찾을 수 없습니다: \(missing.joined(separator: ", "))"
        case let .classUnavailable(cls):
            return "Objective-C 런타임 클래스를 찾을 수 없습니다: \(cls)"
        case let .interfaceInitFailed(detail):
            return "스캐너 인터페이스 초기화 실패: \(detail)"
        case let .interfaceOpenFailed(code):
            return "스캐너 통신 포트 열기 실패 (\(Self.describeEpsonCode(Int32(code)))). 전원과 연결 상태를 확인해 주세요."
        case let .scannerOpenFailed(code):
            return "스캐너 세션 열기 실패 (\(Self.describeEpsonCode(code)))."
        case let .scannerCaptureFailed(code):
            return "스캐너 제어권 획득 실패 (\(Self.describeEpsonCode(code)))."
        case let .scanFailed(message):
            return "스캔 오류: \(message)"
        case .noScannerFound:
            return "연결된 스캐너를 찾지 못했습니다 (USB 및 Wi-Fi)."
        case .usbScannerNotFound:
            return "USB로 연결된 스캐너를 찾지 못했습니다. USB 케이블과 스캐너 전원을 확인해 주세요."
        case .wifiScannerNotFound:
            return "Wi-Fi 네트워크에서 스캐너를 찾지 못했습니다. 전원 및 IP 설정을 확인해 주세요."
        case .adfPaperEmpty:
            return "스캔 오류: 수신된 페이지가 없습니다. 급지대(ADF)에 용지를 넣어주세요."
        case .paperJam:
            return "스캔 오류: 용지 걸림(Paper Jam)이 감지되었습니다. 커버를 열고 용지를 제거해 주세요."
        case .doubleFeedDetected:
            return "스캔 오류: 두 장이 겹쳐 들어가는 이중 급지가 감지되었습니다."
        case .coverOpen:
            return "스캔 오류: 스캐너 덮개가 열려 있습니다. 덮개를 닫아 주세요."
        case .deviceBusy:
            return "스캔 오류: 스캐너가 다른 작업을 처리 중이거나 다른 프로그램이 점유 중입니다."
        case let .transportTimeout(seconds):
            return "스캐너가 \(seconds)초 동안 응답하지 않습니다. 스캐너 전원·절전 상태와 USB/Wi-Fi 연결을 확인하고, 다른 프로그램이 스캐너를 사용 중이면 종료한 뒤 다시 시도하세요."
        case let .unverifiedDevice(displayName):
            return "검증되지 않은 네트워크 기기(\(displayName))의 Push Scan 요청을 차단했습니다."
        }
    }

    public static func describeEpsonCode(_ code: Int32) -> String {
        switch code {
        case 101:
            return "코드 101: 제어 모드 진입 실패 — 스캐너가 절전 복귀 중이거나 다른 앱이 사용 중일 수 있습니다"
        case 202:
            return "코드 202: 기기 응답 오류 — 네트워크 신호 또는 케이블 상태를 확인해 주세요"
        case 203:
            return "코드 203: 통신 포트(USB 또는 Wi-Fi 1865) 열기 실패 — 다른 앱 점유 또는 전원·연결 상태를 확인해 주세요"
        case 300:
            return "코드 300: 스캐너가 현재 다른 작업 처리 중입니다"
        case 302:
            return "코드 302: 급지대(ADF)에 용지가 없습니다"
        case 303:
            return "코드 303: 용지 걸림(Paper Jam)이 감지되었습니다"
        case 304:
            return "코드 304: 다른 프로그램(Epson Scan 2 등)이 스캐너를 점유 중입니다"
        case 305:
            return "코드 305: 스캐너 덮개가 열려 있습니다"
        case 308:
            return "코드 308: 이중 급지가 감지되었습니다"
        case 311:
            return "코드 311: 스캐너 관리자 잠금/인증이 활성화되어 있습니다"
        case 320:
            return "코드 320: 급지 레버/포지션 상태를 확인해 주세요"
        default:
            return "코드: \(code)"
        }
    }
}

/// Dynamically loads Epson's official arm64 frameworks from `/Library/Image Capture/Support/EPSON/Epson Scan 2/Core`
/// in read-only mode without modifying any system files.
public final class EpsonFrameworkLoader {
    public static let shared = EpsonFrameworkLoader()

    private let lock = NSLock()
    private var loadedHandles: [String: UnsafeMutableRawPointer] = [:]
    private var isLoaded = false

    private init() {}

    public var isAvailable: Bool {
        if ProcessInfo.processInfo.environment["DS785W_FORCE_NATIVE_ESCI2"] == "1" {
            return false
        }
        return (try? ensureLoaded()) != nil
    }

    @discardableResult
    public func ensureLoaded() throws -> [String] {
        lock.lock()
        defer { lock.unlock() }

        if isLoaded {
            return Array(loadedHandles.keys).sorted()
        }

        var missing: [String] = []
        for name in InstalledDriverInspector.coreFrameworkNames {
            let path = "\(DS785WConstants.coreFrameworksDir)/\(name).framework/\(name)"
            if let handle = dlopen(path, RTLD_NOW | RTLD_GLOBAL) {
                loadedHandles[name] = handle
            } else {
                missing.append(name)
            }
        }

        if missing.contains("Scanner") {
            throw DS785WBridgeError.frameworksNotInstalled(missing: missing)
        }

        isLoaded = true
        return Array(loadedHandles.keys).sorted()
    }

    public func scannerClass() throws -> NSObject.Type {
        try ensureLoaded()
        guard let cls = NSClassFromString("ESCI2Scanner") as? NSObject.Type else {
            throw DS785WBridgeError.classUnavailable("ESCI2Scanner")
        }
        return cls
    }

    public func availableCapabilitiesOffline() throws -> (allKeys: [String], priorKeys: [String]) {
        let cls = try scannerClass()
        let instance = cls.init()
        let allKeys = ObjCInvoke.object(instance, "allKeys") as? [String] ?? []
        let priorKeys = ObjCInvoke.object(instance, "priorKeys") as? [String] ?? []
        return (allKeys.sorted(), priorKeys)
    }

    public func matchingUSBDevices() -> [[String: Any]] {
        guard (try? ensureLoaded()) != nil,
              let usbCls = NSClassFromString("USBInterface") else {
            return []
        }
        let query: NSDictionary = [
            "idVendor": Int(DS785WConstants.vendorID),
            "idProduct": Int(DS785WConstants.productID)
        ]
        if let arr = ObjCInvoke.objectWithArg(usbCls, "devicesMatchProperty:", query) as? [[String: Any]] {
            return arr
        }
        return []
    }
}

/// Type-safe low-level Objective-C `objc_msgSend` wrappers matching verified arm64 type encodings.
enum ObjCInvoke {
    static func int32(_ target: AnyObject, _ selectorName: String) -> Int32 {
        let sel = NSSelectorFromString(selectorName)
        guard target.responds(to: sel),
              let imp = class_getMethodImplementation(object_getClass(target), sel) else {
            return -1
        }
        typealias Fn = @convention(c) (AnyObject, Selector) -> Int32
        return unsafeBitCast(imp, to: Fn.self)(target, sel)
    }

    static func int32WithUInt8(_ target: AnyObject, _ selectorName: String, _ arg: UInt8) -> Int32 {
        let sel = NSSelectorFromString(selectorName)
        guard target.responds(to: sel),
              let imp = class_getMethodImplementation(object_getClass(target), sel) else {
            return -1
        }
        typealias Fn = @convention(c) (AnyObject, Selector, UInt8) -> Int32
        return unsafeBitCast(imp, to: Fn.self)(target, sel, arg)
    }

    static func int32WithBool(_ target: AnyObject, _ selectorName: String, _ arg: Bool) -> Int32 {
        let sel = NSSelectorFromString(selectorName)
        guard target.responds(to: sel),
              let imp = class_getMethodImplementation(object_getClass(target), sel) else {
            return -1
        }
        typealias Fn = @convention(c) (AnyObject, Selector, Bool) -> Int32
        return unsafeBitCast(imp, to: Fn.self)(target, sel, arg)
    }

    static func int16(_ target: AnyObject, _ selectorName: String) -> Int16 {
        let sel = NSSelectorFromString(selectorName)
        guard target.responds(to: sel),
              let imp = class_getMethodImplementation(object_getClass(target), sel) else {
            return -1
        }
        typealias Fn = @convention(c) (AnyObject, Selector) -> Int16
        return unsafeBitCast(imp, to: Fn.self)(target, sel)
    }

    static func bool(_ target: AnyObject, _ selectorName: String) -> Bool {
        let sel = NSSelectorFromString(selectorName)
        guard target.responds(to: sel),
              let imp = class_getMethodImplementation(object_getClass(target), sel) else {
            return false
        }
        typealias Fn = @convention(c) (AnyObject, Selector) -> Bool
        return unsafeBitCast(imp, to: Fn.self)(target, sel)
    }

    static func uint64(_ target: AnyObject, _ selectorName: String) -> UInt64 {
        let sel = NSSelectorFromString(selectorName)
        guard target.responds(to: sel),
              let imp = class_getMethodImplementation(object_getClass(target), sel) else {
            return 0
        }
        typealias Fn = @convention(c) (AnyObject, Selector) -> UInt64
        return unsafeBitCast(imp, to: Fn.self)(target, sel)
    }

    static func cgSize(_ target: AnyObject, _ selectorName: String) -> CGSize {
        let sel = NSSelectorFromString(selectorName)
        guard target.responds(to: sel),
              let imp = class_getMethodImplementation(object_getClass(target), sel) else {
            return .zero
        }
        typealias Fn = @convention(c) (AnyObject, Selector) -> CGSize
        return unsafeBitCast(imp, to: Fn.self)(target, sel)
    }

    static func void(_ target: AnyObject, _ selectorName: String) {
        let sel = NSSelectorFromString(selectorName)
        guard target.responds(to: sel),
              let imp = class_getMethodImplementation(object_getClass(target), sel) else {
            return
        }
        typealias Fn = @convention(c) (AnyObject, Selector) -> Void
        unsafeBitCast(imp, to: Fn.self)(target, sel)
    }

    static func voidWithObject(_ target: AnyObject, _ selectorName: String, _ arg: AnyObject?) {
        let sel = NSSelectorFromString(selectorName)
        guard target.responds(to: sel),
              let imp = class_getMethodImplementation(object_getClass(target), sel) else {
            return
        }
        typealias Fn = @convention(c) (AnyObject, Selector, AnyObject?) -> Void
        unsafeBitCast(imp, to: Fn.self)(target, sel, arg)
    }

    static func voidWithUInt64(_ target: AnyObject, _ selectorName: String, _ arg: UInt64) {
        let sel = NSSelectorFromString(selectorName)
        guard target.responds(to: sel),
              let imp = class_getMethodImplementation(object_getClass(target), sel) else {
            return
        }
        typealias Fn = @convention(c) (AnyObject, Selector, UInt64) -> Void
        unsafeBitCast(imp, to: Fn.self)(target, sel, arg)
    }

    static func object(_ target: AnyObject, _ selectorName: String) -> AnyObject? {
        let sel = NSSelectorFromString(selectorName)
        guard target.responds(to: sel),
              let imp = class_getMethodImplementation(object_getClass(target), sel) else {
            return nil
        }
        typealias Fn = @convention(c) (AnyObject, Selector) -> Unmanaged<AnyObject>?
        return unsafeBitCast(imp, to: Fn.self)(target, sel)?.takeUnretainedValue()
    }

    static func objectWithArg(_ target: AnyObject, _ selectorName: String, _ arg: AnyObject?) -> AnyObject? {
        let sel = NSSelectorFromString(selectorName)
        guard target.responds(to: sel),
              let imp = class_getMethodImplementation(object_getClass(target), sel) else {
            return nil
        }
        typealias Fn = @convention(c) (AnyObject, Selector, AnyObject?) -> Unmanaged<AnyObject>?
        return unsafeBitCast(imp, to: Fn.self)(target, sel, arg)?.takeUnretainedValue()
    }

    static func setKeyValue(_ target: AnyObject, value: AnyObject?, forKey key: String) {
        let sel = NSSelectorFromString("setValue:forKey:")
        guard target.responds(to: sel),
              let imp = class_getMethodImplementation(object_getClass(target), sel) else {
            return
        }
        typealias Fn = @convention(c) (AnyObject, Selector, AnyObject?, NSString) -> Void
        unsafeBitCast(imp, to: Fn.self)(target, sel, value, key as NSString)
    }

    static func sanitizeHost(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let schemeRange = s.range(of: "://") {
            s = String(s[schemeRange.upperBound...])
        }
        if let slashIdx = s.firstIndex(of: "/") {
            s = String(s[..<slashIdx])
        }
        if s.filter({ $0 == ":" }).count == 1, let colonIdx = s.lastIndex(of: ":") {
            s = String(s[..<colonIdx])
        }
        if s.hasPrefix("[") && s.hasSuffix("]") {
            s = String(s.dropFirst().dropLast())
        }
        while s.hasSuffix(".") {
            s.removeLast()
        }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func allocUnretained(_ cls: NSObject.Type, label: String) throws -> Unmanaged<NSObject> {
        let allocSel = NSSelectorFromString("alloc")
        guard let allocImp = class_getMethodImplementation(object_getClass(cls), allocSel) else {
            throw DS785WBridgeError.interfaceInitFailed(label)
        }
        typealias AllocFn = @convention(c) (AnyObject, Selector) -> Unmanaged<NSObject>
        return unsafeBitCast(allocImp, to: AllocFn.self)(cls, allocSel)
    }

    /// Allocates and initializes Epson's `ISInterface` (`-initWithAddress:` -> `@24@0:8@16`) for DS-785W (`ESProtocol == 1`).
    /// Note: DS-785W speaks IS-packet-framed ESC/I-2 on TCP 1865 (`ISInterface`), NOT raw unframed `ESNWInterface`.
    static func createNetworkInterface(host: String, port: UInt16, timeoutSeconds: UInt64 = 15) throws -> NSObject {
        let cleanHost = sanitizeHost(host)
        guard !cleanHost.isEmpty else {
            throw DS785WBridgeError.interfaceInitFailed("비어 있는 스캐너 호스트 주소")
        }

        if port == DS785WConstants.esciNetworkPort,
           let isCls = NSClassFromString("ISInterface") as? NSObject.Type {
            let rawRef = try allocUnretained(isCls, label: "ISInterface.alloc")
            let unretainedObj = rawRef.takeUnretainedValue()
            let initSel = NSSelectorFromString("initWithAddress:")
            guard let initImp = class_getMethodImplementation(object_getClass(unretainedObj), initSel) else {
                rawRef.release()
                throw DS785WBridgeError.interfaceInitFailed("ISInterface.initWithAddress:")
            }
            typealias ISInitFn = @convention(c) (NSObject, Selector, NSString) -> Unmanaged<NSObject>?
            guard let initialized = unsafeBitCast(initImp, to: ISInitFn.self)(
                unretainedObj,
                initSel,
                cleanHost as NSString
            )?.takeRetainedValue() else {
                throw DS785WBridgeError.interfaceInitFailed("ISInterface(\(cleanHost))")
            }
            voidWithUInt64(initialized, "setTimeout:", timeoutSeconds)
            return initialized
        }

        guard let cls = NSClassFromString("ESNWInterface") as? NSObject.Type else {
            throw DS785WBridgeError.classUnavailable("ISInterface / ESNWInterface")
        }
        let rawRef = try allocUnretained(cls, label: "ESNWInterface.alloc")
        let unretainedObj = rawRef.takeUnretainedValue()
        let initSel = NSSelectorFromString("initWithAddress:port:")
        guard let initImp = class_getMethodImplementation(object_getClass(unretainedObj), initSel) else {
            rawRef.release()
            throw DS785WBridgeError.interfaceInitFailed("initWithAddress:port:")
        }
        typealias InitFn = @convention(c) (NSObject, Selector, NSString, UInt64) -> Unmanaged<NSObject>?
        guard let initialized = unsafeBitCast(initImp, to: InitFn.self)(
            unretainedObj,
            initSel,
            cleanHost as NSString,
            UInt64(port)
        )?.takeRetainedValue() else {
            throw DS785WBridgeError.interfaceInitFailed("ESNWInterface(\(cleanHost):\(port))")
        }
        voidWithUInt64(initialized, "setTimeout:", timeoutSeconds)
        return initialized
    }

    /// Allocates and initializes `USBInterface` (`-initWithLocationID:productIDForValidation:` -> `@24@0:8I16S20`).
    static func createUSBInterface(locationID: UInt32, productID: UInt16 = DS785WConstants.productID) throws -> NSObject {
        guard let cls = NSClassFromString("USBInterface") as? NSObject.Type else {
            throw DS785WBridgeError.classUnavailable("USBInterface")
        }
        let rawRef = try allocUnretained(cls, label: "USBInterface.alloc")
        let unretainedObj = rawRef.takeUnretainedValue()
        let initSel = NSSelectorFromString("initWithLocationID:productIDForValidation:")
        guard let initImp = class_getMethodImplementation(object_getClass(unretainedObj), initSel) else {
            rawRef.release()
            throw DS785WBridgeError.interfaceInitFailed("initWithLocationID:productIDForValidation:")
        }
        typealias InitFn = @convention(c) (NSObject, Selector, UInt32, UInt16) -> Unmanaged<NSObject>?
        guard let initialized = unsafeBitCast(initImp, to: InitFn.self)(
            unretainedObj,
            initSel,
            locationID,
            productID
        )?.takeRetainedValue() else {
            throw DS785WBridgeError.interfaceInitFailed("USBInterface(0x\(String(locationID, radix: 16)))")
        }
        return initialized
    }

    /// Allocates and initializes `ESCI2Scanner` (`-initWithInterface:` -> `@24@0:8@16`).
    static func createESCI2Scanner(interface: NSObject) throws -> NSObject {
        guard let cls = NSClassFromString("ESCI2Scanner") as? NSObject.Type else {
            throw DS785WBridgeError.classUnavailable("ESCI2Scanner")
        }
        let rawRef = try allocUnretained(cls, label: "ESCI2Scanner.alloc")
        let unretainedObj = rawRef.takeUnretainedValue()
        let initSel = NSSelectorFromString("initWithInterface:")
        guard let initImp = class_getMethodImplementation(object_getClass(unretainedObj), initSel) else {
            rawRef.release()
            throw DS785WBridgeError.interfaceInitFailed("ESCI2Scanner.initWithInterface:")
        }
        typealias InitFn = @convention(c) (NSObject, Selector, NSObject) -> Unmanaged<NSObject>?
        guard let scanner = unsafeBitCast(initImp, to: InitFn.self)(
            unretainedObj,
            initSel,
            interface
        )?.takeRetainedValue() else {
            throw DS785WBridgeError.interfaceInitFailed("ESCI2Scanner initialization returned nil")
        }
        return scanner
    }

    /// Allocates and initializes `ESVirtualScanner` (`-initWithPath:`) for offline verification.
    static func createVirtualScanner(path: String) throws -> NSObject {
        guard let cls = NSClassFromString("ESVirtualScanner") as? NSObject.Type else {
            throw DS785WBridgeError.classUnavailable("ESVirtualScanner")
        }
        let rawRef = try allocUnretained(cls, label: "ESVirtualScanner.alloc")
        let unretainedObj = rawRef.takeUnretainedValue()
        let initSel = NSSelectorFromString("initWithPath:")
        guard let initImp = class_getMethodImplementation(object_getClass(unretainedObj), initSel) else {
            rawRef.release()
            throw DS785WBridgeError.interfaceInitFailed("ESVirtualScanner.initWithPath:")
        }
        typealias InitFn = @convention(c) (NSObject, Selector, NSString) -> Unmanaged<NSObject>?
        guard let scanner = unsafeBitCast(initImp, to: InitFn.self)(
            unretainedObj,
            initSel,
            path as NSString
        )?.takeRetainedValue() else {
            throw DS785WBridgeError.interfaceInitFailed("ESVirtualScanner(\(path))")
        }
        return scanner
    }
}

/// Verified `ESColorFormat` constants from `Scanner.framework` (`-[ESCI2Scanner(Accessor) colorFormat]` / `setColorFormat:`).
/// Encodes `(channelMask << 8) | bitsPerSample`:
/// - `0x0100` = Red, `0x0200` = Green, `0x0400` = Blue, `0x0700` = RGB (`'C0..'`), `0x0800` = Mono (`'M0..'`).
public enum ESCI2ColorFormat: Int, Sendable {
    case red1 = 0x0101    // 'R001' (257)
    case red8 = 0x0108    // 'R008' (264)
    case red16 = 0x0110   // 'R016' (272)
    case green1 = 0x0201  // 'G001' (513)
    case green8 = 0x0208  // 'G008' (520)
    case green16 = 0x0210 // 'G016' (528)
    case blue1 = 0x0401   // 'B001' (1025)
    case blue8 = 0x0408   // 'B008' (1032)
    case blue16 = 0x0410  // 'B016' (1040)
    case rgb3 = 0x0701    // 'C003' (1793)
    case rgb24 = 0x0708   // 'C024' (1800)
    case rgb48 = 0x0710   // 'C048' (1808)
    case mono1 = 0x0801   // 'M001' (2049)
    case mono8 = 0x0808   // 'M008' (2056)
    case mono16 = 0x0810  // 'M016' (2064)

    public var bitsPerSample: Int { rawValue & 0xFF }
}

/// Verified `ESQuietMode` constants from `Scanner.framework` (`-[ESCI2Scanner(Accessor) setQuietMode:]`).
public enum ESCI2QuietMode: Int, Sendable {
    case devicePreference = 0 // 'PREF'
    case off = 1              // 'OFF '
    case on = 2               // 'ON  '
}

/// Verified `ESGammaMode` constants from `Scanner.framework` (`-[ESCI2Scanner(Accessor) setGammaMode:]`).
public enum ESCI2GammaMode: Int, Sendable {
    case linear10 = 0x03  // 'UG10' (gamma 1.0)
    case gamma18 = 0x04   // 'UG18' (gamma 1.8)
    case gamma22 = 0x22   // 'UG22' (gamma 2.2, 34)
}

/// Verified `ESGammaChannel` ASCII codes from `Scanner.framework` (`-[ESCI2Scanner(Accessor) setGammaTable:forChannel:]`).
public enum ESCI2GammaChannel: Int, Sendable {
    case blue = 0x42  // 'B' (66)
    case green = 0x47 // 'G' (71)
    case mono = 0x4D  // 'M' (77)
    case red = 0x52   // 'R' (82)
}

/// Coordinates cleanly with Epson's background `Epson Scanner Monitor.app` (`com.epson.scannermonitor`)
/// and ICA button monitor (`com.epson.ica.es02c2`) using Epson's native `'EPsc'/'mutx'` AppleEvent mutex
/// and `com.epson.device.scanner.<locationID>` Mach DO channel so USB & Wi-Fi sessions coexist with zero port contention.
public enum ScannerMonitorCoordinator {
    private static let epsonEventClass: AEEventClass = 0x4550_7363 // 'EPsc'
    private static let mutexEventID: AEEventID = 0x6d75_7478       // 'mutx'
    private static let suspendKeyword: AEKeyword = 0x732f_7220     // 's/r '
    private static let errorNumberKeyword: AEKeyword = 0x6572_726e // 'errn'

    private static let residentMonitorBundleIDs = [
        "com.epson.scannermonitor",
        "com.epson.ica.es02c2"
    ]

    public static func acquireMonitorLease(for target: ScannerConnectionTarget?) {
        let needsUSBMutex = target?.isUSB ?? true
        if needsUSBMutex {
            setUSBMonitorSuspended(true, target: target)
        } else {
            notifyMonitor(suspended: true)
        }
    }

    public static func releaseMonitorLease(for target: ScannerConnectionTarget?) {
        let needsUSBMutex = target?.isUSB ?? true
        if needsUSBMutex {
            setUSBMonitorSuspended(false, target: target)
        } else {
            notifyMonitor(suspended: false)
        }
    }

    public static func withExclusiveSession<T>(
        for target: ScannerConnectionTarget? = nil,
        _ body: () throws -> T
    ) rethrows -> T {
        acquireMonitorLease(for: target)
        defer { releaseMonitorLease(for: target) }
        return try body()
    }

    private static let hookLock = NSLock()
    private static var _runningProcessIDsProvider: (@Sendable (String) -> [pid_t])?

    /// Injectable hook so desktop apps can provide `NSRunningApplication` PID lookup without linking `AppKit` in `ScannerDriverKit`.
    public static func setRunningProcessIDsProvider(_ provider: (@Sendable (String) -> [pid_t])?) {
        hookLock.withLock {
            _runningProcessIDsProvider = provider
        }
    }

    private static func setUSBMonitorSuspended(_ suspended: Bool, target: ScannerConnectionTarget?) {
        var didSignalDO = false

        // 1. Direct Mach DO proxy path (`com.epson.device.scanner.<locationID>`).
        // Synchronously closes Epson Scanner Monitor's exclusive IOUSBInterface handle in <2ms with zero TCC prompt.
        let locs: [UInt32] = {
            if case let .usb(loc, _) = target { return [loc] }
            return HybridDiscovery.discoverUSB().compactMap {
                if case let .usb(loc, _) = $0 { return loc }
                return nil
            }
        }()
        for loc in locs {
            if invokeDOButtonChecker(locationID: loc, suspended: suspended) {
                didSignalDO = true
            }
        }

        // 2. Only fall back to AppleEvents when Mach DO channel was not registered (avoids multi-second AE waits).
        if !didSignalDO, let pidProvider = hookLock.withLock({ _runningProcessIDsProvider }) {
            for bundleID in residentMonitorBundleIDs {
                for pid in pidProvider(bundleID) {
                    let targetDesc = NSAppleEventDescriptor(processIdentifier: pid)
                    let event = NSAppleEventDescriptor(
                        eventClass: epsonEventClass,
                        eventID: mutexEventID,
                        targetDescriptor: targetDesc,
                        returnID: AEReturnID(kAutoGenerateReturnID),
                        transactionID: AETransactionID(kAnyTransactionID)
                    )
                    event.setDescriptor(NSAppleEventDescriptor(boolean: suspended), forKeyword: suspendKeyword)
                    if suspended {
                        _ = try? event.sendEvent(options: [.waitForReply, .neverInteract], timeout: 0.25)
                    } else {
                        _ = try? event.sendEvent(options: [.noReply, .neverInteract], timeout: 0.10)
                    }
                }
            }
        }

        notifyMonitor(suspended: suspended)

        if suspended && didSignalDO {
            // Brief 40ms settle for IOKit IOUSBInterface user-client release on initial cold session open.
            Thread.sleep(forTimeInterval: 0.04)
        }
    }

    private static func invokeDOButtonChecker(locationID: UInt32, suspended: Bool) -> Bool {
        guard let connCls = NSClassFromString("NSConnection") else { return false }
        let rootSel = NSSelectorFromString("rootProxyForConnectionWithRegisteredName:host:")
        guard (connCls as AnyObject).responds(to: rootSel),
              let imp = class_getMethodImplementation(object_getClass(connCls), rootSel) else {
            return false
        }
        typealias RootProxyFn = @convention(c) (AnyObject, Selector, NSString, AnyObject?) -> Unmanaged<AnyObject>?
        let serviceName = "com.epson.device.scanner.\(locationID)" as NSString
        guard let proxy = unsafeBitCast(imp, to: RootProxyFn.self)(connCls, rootSel, serviceName, nil)?.takeUnretainedValue() else {
            return false
        }
        let selName = suspended ? "suspendPushButtonCheck" : "resumePushButtonCheck"
        let sel = NSSelectorFromString(selName)
        guard proxy.responds(to: sel) else { return false }
        typealias MsgSendInt32 = @convention(c) (AnyObject, Selector) -> Int32
        let msgSendSym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "objc_msgSend")
        if let msgSendSym {
            let fn = unsafeBitCast(msgSendSym, to: MsgSendInt32.self)
            _ = fn(proxy, sel)
        } else {
            _ = proxy.perform(sel)
        }
        return true
    }

    private static func notifyMonitor(suspended: Bool) {
        let center = DistributedNotificationCenter.default()
        let name = Notification.Name(
            suspended
                ? "com.epson.scannermonitor.suspendPushButtonCheck"
                : "com.epson.scannermonitor.resumePushButtonCheck"
        )
        center.postNotificationName(name, object: "com.ds785w.studio", userInfo: nil, deliverImmediately: true)
    }
}

/// Dedicated Objective-C delegate proxy for `ESCI2Scanner`.
/// `Scanner.framework` is MRC (`-fno-objc-arc`), stores `delegate_` unretained (`assign`),
/// invokes all 17 `ESScannerDelegate` selectors without `respondsToSelector:`, and dispatches
/// `notifyCompleteScanningWithError:` asynchronously on a global queue. Keeping this proxy alive
/// across the post-close drain window prevents both dangling-delegate and unrecognized-selector crashes.
private final class ESCI2DelegateProxy: NSObject {
    weak var session: ESCI2Session?

    @objc(scanner:willScanToScannedImageHandle:)
    func scanner(_ scanner: AnyObject, willScanToScannedImageHandle handle: AnyObject) {
        session?.scanner(scanner, willScanToScannedImageHandle: handle)
    }

    @objc(scanner:didScanToScannedImageHandle:)
    func scanner(_ scanner: AnyObject, didScanToScannedImageHandle handle: AnyObject) {
        session?.scanner(scanner, didScanToScannedImageHandle: handle)
    }

    @objc(scanner:didCompleteScanningWithError:)
    func scanner(_ scanner: AnyObject, didCompleteScanningWithError error: NSError?) {
        session?.scanner(scanner, didCompleteScanningWithError: error)
    }

    @objc(scanner:didInterruptScanningWithError:)
    func scanner(_ scanner: AnyObject, didInterruptScanningWithError error: NSError?) {
        session?.scanner(scanner, didInterruptScanningWithError: error)
    }

    @objc(scanner:didEncounterDeviceCommunicationError:)
    func scanner(_ scanner: AnyObject, didEncounterDeviceCommunicationError error: NSError?) {
        session?.scanner(scanner, didEncounterDeviceCommunicationError: error)
    }

    @objc(scanner:didPressButton:)
    func scanner(_ scanner: AnyObject, didPressButton button: Int) {
        session?.scanner(scanner, didPressButton: button)
    }

    @objc(scanner:isReservedByHost:)
    func scanner(_ scanner: AnyObject, isReservedByHost host: AnyObject?) {}

    @objc(scannerWillBeginContinuousScanning:)
    func scannerWillBeginContinuousScanning(_ scanner: AnyObject) {}

    @objc(scannerDidEndContinuousScanning:)
    func scannerDidEndContinuousScanning(_ scanner: AnyObject) {}

    @objc(scannerWillCancelScanning:)
    func scannerWillCancelScanning(_ scanner: AnyObject) {}

    @objc(scannerDidCancelScanning:)
    func scannerDidCancelScanning(_ scanner: AnyObject) {}

    @objc(scannerWillWarmUp:)
    func scannerWillWarmUp(_ scanner: AnyObject) {}

    @objc(scannerDidWarmUp:)
    func scannerDidWarmUp(_ scanner: AnyObject) {}

    @objc(scannerDidDisconnect:)
    func scannerDidDisconnect(_ scanner: AnyObject) {}

    @objc(scannerDidNotifyStatusChange:)
    func scannerDidNotifyStatusChange(_ scanner: AnyObject) {
        session?.scannerDidNotifyStatusChange(scanner)
    }

    @objc(scannerDidRequestPushScanConnection:)
    func scannerDidRequestPushScanConnection(_ scanner: AnyObject) {
        session?.scannerDidRequestPushScanConnection(scanner)
    }

    @objc(scannerDidRequestStop:)
    func scannerDidRequestStop(_ scanner: AnyObject) {
        session?.scannerDidRequestStop(scanner)
    }
}

/// Lightweight, Sendable raw scan payload extracted in `<1ms` inside `didScanToScannedImageHandle:`
/// so `ESCI2Scanner`'s USB/Wi-Fi transfer loop never stalls on synchronous JPEG decoding, ISP, or OCR.
public struct RawScannedPagePacket: Sendable {
    public let pageIndex: Int
    public let paperSerial: Int
    public let surface: ScannedSurface
    public let rawData: Data
    public let imageFormat: Int32
    public let upsideDown: Bool
    public let width: Int
    public let height: Int
    public let bitsPerSample: Int
    public let samplesPerPixel: Int
    public let reportedBytesPerRow: Int
    public let dpi: Int
    public let doubleFeedDetected: Bool
    public let platenBGLevel: PlatenBGLevel?

    public init(
        pageIndex: Int,
        paperSerial: Int,
        surface: ScannedSurface,
        rawData: Data,
        imageFormat: Int32,
        upsideDown: Bool,
        width: Int,
        height: Int,
        bitsPerSample: Int,
        samplesPerPixel: Int,
        reportedBytesPerRow: Int,
        dpi: Int,
        doubleFeedDetected: Bool,
        platenBGLevel: PlatenBGLevel? = nil
    ) {
        self.pageIndex = pageIndex
        self.paperSerial = paperSerial
        self.surface = surface
        self.rawData = rawData
        self.imageFormat = imageFormat
        self.upsideDown = upsideDown
        self.width = width
        self.height = height
        self.bitsPerSample = bitsPerSample
        self.samplesPerPixel = samplesPerPixel
        self.reportedBytesPerRow = reportedBytesPerRow
        self.dpi = dpi
        self.doubleFeedDetected = doubleFeedDetected
        self.platenBGLevel = platenBGLevel
    }
}

/// Active, scoped hardware control session backed by Epson's `ESCI2Scanner`.
/// Releases hardware capture immediately on `close()`/`deinit` so `Epson Scan 2` always works right after.
public final class ESCI2Session: NSObject {
    public let target: ScannerConnectionTarget
    private var nativeSession: NativeESCI2Session?
    private var interfaceObj: NSObject?
    private var scannerObj: NSObject?
    /// Temporary spool directory only allocated when backed by legacy Objective-C `Scanner.framework`.
    /// Pure native ESC/I-2 sessions leave this `nil` (zero temp directory disk I/O).
    private let workFolderURL: URL?
    /// Heap-allocated Objective-C `NSString` strongly pinned for the full lifetime of `ESCI2Scanner`.
    /// Required because `ESScanner`'s `workFolder` property uses unretained (`assign`) MRC storage.
    private let workFolderObj: NSString?
    private let delegateProxy = ESCI2DelegateProxy()
    private var didScheduleFolderCleanup = false
    private var isCaptured = false
    private var isOpen = false
    public var isSessionOpenAndCaptured: Bool {
        if let native = nativeSession { return native.isSessionOpenAndCaptured }
        return isOpen && isCaptured
    }
    internal var isUsingNativeBackend: Bool { nativeSession != nil }
    internal var hasAllocatedWorkFolderForTesting: Bool { workFolderURL != nil }
    internal func nativeCapabilitiesSnapshot() -> ScannerCapabilities? {
        nativeSession?.queryCapabilities()
    }

    private let pageLock = NSLock()
    private var receivedPages: [ScannedPage] = []
    private var receivedRawPackets: [RawScannedPagePacket] = []
    private var receivedPacketCount: Int = 0
    private var scanCompletionError: NSError?
    private var requestedScanDPI: Int = 300
    private var hardwareScanXDPI: Int = 300
    private var hardwareScanYDPI: Int = 300
    private var frontPlatenBG: PlatenBGLevel?
    private var backPlatenBG: PlatenBGLevel?
    private var pendingDelegatePushEvents: [USBPushScanEvent] = []
    public var onButtonPressed: ((Int) -> Void)?
    public var onPageScanned: ((ScannedPage) -> Void)?
    /// When set, each scanned page's raw packet is emitted immediately (`<1ms`) for concurrent Mac ISP & Vision OCR
    /// while the physical ADF rollers continue feeding subsequent sheets without stalling.
    public var onRawPagePacket: ((RawScannedPagePacket) -> Void)?

    public init(target: ScannerConnectionTarget) throws {
        self.target = target
        if !EpsonFrameworkLoader.shared.isAvailable {
            self.workFolderURL = nil
            self.workFolderObj = nil
            self.nativeSession = NativeESCI2Session(target: target)
        } else {
            let folderURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("ds785w-work-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: folderURL, withIntermediateDirectories: true)
            self.workFolderURL = folderURL
            self.workFolderObj = CFStringCreateMutableCopy(kCFAllocatorDefault, 0, folderURL.path as CFString) as NSString
        }
        super.init()
        self.delegateProxy.session = self
    }

    /// Initializes a session backed directly by a clean-room `NativeESCI2Session` transport (used by unit tests
    /// and standalone environments without Epson frameworks). Creates zero temp directories on disk.
    public init(nativeTransportForTesting transport: ESCI2ByteTransport, target: ScannerConnectionTarget = .network(host: "127.0.0.1")) {
        self.target = target
        self.workFolderURL = nil
        self.workFolderObj = nil
        self.nativeSession = NativeESCI2Session(testingTransport: transport, target: target)
        super.init()
        self.delegateProxy.session = self
    }

    init(offlineScannerForTesting scanner: NSObject) throws {
        try EpsonFrameworkLoader.shared.ensureLoaded()
        self.target = .auto
        self.scannerObj = scanner
        let folderURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("ds785w-work-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folderURL, withIntermediateDirectories: true)
        self.workFolderURL = folderURL
        self.workFolderObj = CFStringCreateMutableCopy(kCFAllocatorDefault, 0, folderURL.path as CFString) as NSString
        super.init()
        self.delegateProxy.session = self
        ObjCInvoke.voidWithObject(scanner, "setWorkFolder:", workFolderObj)
        ObjCInvoke.voidWithObject(scanner, "setDelegate:", delegateProxy)
    }

    deinit {
        close()
        if !didScheduleFolderCleanup, let folderURL = workFolderURL {
            try? FileManager.default.removeItem(at: folderURL)
        }
    }

    public func open(capture: Bool = true) throws {
        if let native = nativeSession {
            try native.open(capture: capture)
            isOpen = true
            isCaptured = capture
            return
        }
        if isOpen { return }

        do {
            try openOnce(capture: capture)
        } catch let DS785WBridgeError.scannerOpenFailed(code) where [101, 202, 203, 300].contains(code) {
            // DS-785W with ESNetworkEnergySave=1 can reject the first handshake while waking its ASIC.
            close()
            Thread.sleep(forTimeInterval: 0.35)
            try openOnce(capture: capture)
        } catch let DS785WBridgeError.scannerCaptureFailed(code) where [101, 202, 300].contains(code) {
            close()
            Thread.sleep(forTimeInterval: 0.35)
            try openOnce(capture: capture)
        }
    }

    private func openOnce(capture: Bool) throws {
        switch target {
        case let .network(host, esciPort, _, _):
            let nw = try ObjCInvoke.createNetworkInterface(host: host, port: esciPort)
            self.interfaceObj = nw
            let scanner = try ObjCInvoke.createESCI2Scanner(interface: nw)
            self.scannerObj = scanner

        case let .usb(locationID, _):
            let usb = try ObjCInvoke.createUSBInterface(locationID: locationID)
            self.interfaceObj = usb
            let scanner = try ObjCInvoke.createESCI2Scanner(interface: usb)
            self.scannerObj = scanner

        case let .virtualScanner(path):
            let vscanner = try ObjCInvoke.createVirtualScanner(path: path)
            self.scannerObj = vscanner

        case .auto:
            throw DS785WBridgeError.noScannerFound
        }

        guard let scanner = scannerObj else {
            throw DS785WBridgeError.interfaceInitFailed("scanner instance missing")
        }

        delegateProxy.session = self
        ObjCInvoke.voidWithObject(scanner, "setWorkFolder:", workFolderObj)
        ObjCInvoke.voidWithObject(scanner, "setDelegate:", delegateProxy)
        if !capture {
            // Avoid acquiring exclusive Control mode (0x1C 0x58) when only inspecting status/registers.
            ObjCInvoke.setKeyValue(scanner, value: NSNumber(value: true), forKey: "disableKeepingCapture")
        }

        let openCode = ObjCInvoke.int32(scanner, "open")
        guard openCode == 0 else {
            let iface = interfaceObj
            if let iface {
                ObjCInvoke.void(iface, "close")
            }
            scannerObj = nil
            interfaceObj = nil
            scheduleDeferredScannerRelease(scanner: scanner, iface: iface)
            throw DS785WBridgeError.scannerOpenFailed(code: openCode)
        }
        isOpen = true

        if !capture {
            // Populate status_ dictionary (documentLoaded, errorStatus, sensorGlassStatus) via Inquiry mode (mode 2).
            _ = ObjCInvoke.int32(scanner, "getStatus")
        } else if scanner.responds(to: NSSelectorFromString("captureScanner")) {
            let capCode = ObjCInvoke.int32(scanner, "captureScanner")
            if capCode == 0 {
                isCaptured = true
            } else {
                _ = ObjCInvoke.int32(scanner, "close")
                let iface = interfaceObj
                if let iface {
                    ObjCInvoke.void(iface, "close")
                }
                isOpen = false
                scannerObj = nil
                interfaceObj = nil
                scheduleDeferredScannerRelease(scanner: scanner, iface: iface)
                throw DS785WBridgeError.scannerCaptureFailed(code: capCode)
            }
        }
    }

    public func close() {
        if let native = nativeSession {
            native.close()
            isOpen = false
            isCaptured = false
            return
        }
        guard let scanner = scannerObj else { return }
        let iface = interfaceObj
        delegateProxy.session = nil
        ObjCInvoke.voidWithObject(scanner, "setDelegate:", nil)
        if isCaptured {
            _ = ObjCInvoke.int32(scanner, "releaseScanner")
            isCaptured = false
        }
        if isOpen {
            _ = ObjCInvoke.int32(scanner, "close")
            isOpen = false
        }
        if let iface {
            ObjCInvoke.void(iface, "close")
        }
        scannerObj = nil
        interfaceObj = nil
        scheduleDeferredScannerRelease(scanner: scanner, iface: iface)
    }

    private func scheduleDeferredScannerRelease(scanner: NSObject, iface: NSObject?) {
        delegateProxy.session = nil
        ObjCInvoke.voidWithObject(scanner, "setDelegate:", nil)
        ObjCInvoke.voidWithObject(scanner, "setWorkFolder:", nil)
        let retainedObjects = (scanner, iface, delegateProxy, workFolderObj)
        let folderURL = workFolderURL
        let shouldCleanFolder = !didScheduleFolderCleanup
        didScheduleFolderCleanup = true
        // `Scanner.framework` is non-ARC (MRC): `USBInterface.registerInterruptEventHandler` and
        // `ESCI2Scanner.notifyCompleteScanningWithError:` dispatch async blocks capturing unretained pointers
        // with a 1.0s `NSRunLoop` tick. Keep `(scanner, iface, delegateProxy, workFolderObj)` alive for 1.5s.
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 1.5) {
            _ = retainedObjects
            if shouldCleanFolder, let folderURL {
                try? FileManager.default.removeItem(at: folderURL)
            }
        }
    }

    // MARK: - Capability & Register Inspection / Modification

    public func allSupportedKeys() -> [String] {
        if let native = nativeSession { return native.allSupportedKeys() }
        guard let scanner = scannerObj else { return [] }
        return (ObjCInvoke.object(scanner, "allKeys") as? [String] ?? []).sorted()
    }

    public func readValue(forKey key: String) -> Any? {
        if let native = nativeSession { return native.readValue(forKey: key) }
        guard let scanner = scannerObj else { return nil }
        return ObjCInvoke.objectWithArg(scanner, "valueForKey:", key as NSString)
    }

    public func readInt(forKey key: String, fallback: Int = 0) -> Int {
        if let num = readValue(forKey: key) as? NSNumber {
            return num.intValue
        }
        return fallback
    }

    public func readString(forKey key: String, fallback: String = "-") -> String {
        if let str = readValue(forKey: key) as? String, !str.isEmpty {
            return str
        }
        if let data = readValue(forKey: key) as? Data,
           let str = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .controlCharacters.union(.whitespaces)),
           !str.isEmpty {
            return str
        }
        return fallback
    }

    public func availableValues(forKey key: String) -> Any? {
        if let native = nativeSession { return native.availableValues(forKey: key) }
        guard let scanner = scannerObj else { return nil }
        return ObjCInvoke.objectWithArg(scanner, "availableValuesForKey:", key as NSString)
    }

    public func defaultValue(forKey key: String) -> Any? {
        if let native = nativeSession { return native.defaultValue(forKey: key) }
        guard let scanner = scannerObj else { return nil }
        return ObjCInvoke.objectWithArg(scanner, "defaultValueForKey:", key as NSString)
    }

    public func writeValue(_ value: AnyObject, forKey key: String, commitMaintenance: Bool = false) {
        if let native = nativeSession {
            native.writeValue(value, forKey: key, commitMaintenance: commitMaintenance)
            return
        }
        guard let scanner = scannerObj else { return }
        if let num = value as? NSNumber {
            if let avail = availableValues(forKey: key) {
                if let resolved = Self.resolveSupportedInt(num.intValue, available: avail) {
                    let boxed = NSNumber(value: resolved)
                    ObjCInvoke.setKeyValue(scanner, value: boxed, forKey: key)
                    if commitMaintenance {
                        let dict: NSDictionary = [key: boxed]
                        _ = ObjCInvoke.objectWithArg(scanner, "sendMaintenanceParameters:", dict)
                    }
                }
                return
            } else if !commitMaintenance {
                return
            }
        }
        ObjCInvoke.setKeyValue(scanner, value: value, forKey: key)
        if commitMaintenance {
            let dict: NSDictionary = [key: value]
            _ = ObjCInvoke.objectWithArg(scanner, "sendMaintenanceParameters:", dict)
        }
    }

    public func dumpAllCapabilitiesJSON() -> [String: Any] {
        if let native = nativeSession { return native.dumpAllCapabilitiesJSON() }
        var result: [String: Any] = [:]
        for key in allSupportedKeys() {
            var entry: [String: Any] = [:]
            if let cur = readValue(forKey: key) {
                entry["value"] = sanitizeJSON(cur)
            }
            if let def = defaultValue(forKey: key) {
                entry["default"] = sanitizeJSON(def)
            }
            if let avail = availableValues(forKey: key) {
                entry["available"] = sanitizeJSON(avail)
            }
            if !entry.isEmpty {
                result[key] = entry
            }
        }
        return result
    }

    public var cachedDocumentLoaded: Bool {
        if let native = nativeSession { return native.cachedDocumentLoaded }
        return readInt(forKey: ESCI2Key.documentLoaded) != 0
    }

    public var isVerifiedDS785WScanner: Bool {
        if let native = nativeSession { return native.isVerifiedDS785WScanner }
        let model = readString(forKey: ESCI2Key.productName, fallback: "").uppercased()
        return model.contains("785") || model.contains("ES02C2")
    }

    public func setPanelToPushScanReady(_ ready: Bool) throws {
        if let native = nativeSession {
            try native.setPanelToPushScanReady(ready)
            return
        }
        guard let scanner = scannerObj else { return }
        _ = ObjCInvoke.int32WithBool(scanner, "setPanelToPushScanReady:", ready)
    }

    public func pollPushScanEvent(
        interruptTimeoutMs: UInt32 = 120,
        includeStatCheck: Bool = false
    ) -> USBPushScanEvent {
        if let native = nativeSession {
            return native.pollPushScanEvent(
                interruptTimeoutMs: interruptTimeoutMs,
                includeStatCheck: includeStatCheck
            )
        }
        pageLock.lock()
        if !pendingDelegatePushEvents.isEmpty {
            let next = pendingDelegatePushEvents.removeFirst()
            pageLock.unlock()
            return next
        }
        pageLock.unlock()
        if includeStatCheck {
            _ = pollDocumentLoaded()
        }
        return .none
    }

    public func pollDocumentLoaded() -> Bool {
        if let native = nativeSession { return native.pollDocumentLoaded() }
        guard let scanner = scannerObj else { return false }
        _ = ObjCInvoke.int32(scanner, "getStatus")
        return readInt(forKey: ESCI2Key.documentLoaded) != 0
    }

    public func readHealthSnapshot() -> ScannerHealthSnapshot {
        if let native = nativeSession { return native.readHealthSnapshot() }
        let simplex = readInt(forKey: ESCI2Key.simplexScanCounter)
        let duplex = readInt(forKey: ESCI2Key.duplexScanCounter)
        let rawTotal = readInt(forKey: ESCI2Key.scanCounter)
        let effectiveTotal = rawTotal > 0 ? rawTotal : (simplex + duplex)

        return ScannerHealthSnapshot(
            capturedAt: Date(),
            productName: readString(forKey: ESCI2Key.productName, fallback: DS785WConstants.modelName),
            firmwareVersion: readString(forKey: ESCI2Key.productVersion, fallback: "-"),
            serialNumber: readString(forKey: ESCI2Key.serialNumber, fallback: "-"),
            documentLoaded: readInt(forKey: ESCI2Key.documentLoaded) != 0,
            errorStatus: readInt(forKey: ESCI2Key.errorStatus),
            errorCode: readInt(forKey: ESCI2Key.errorCode),
            sensorGlassStatus: readInt(forKey: ESCI2Key.sensorGlassStatus),
            sensorGlassDirtSensitivity: readInt(forKey: ESCI2Key.sensorGlassDirtSensitivity, fallback: 1),
            totalScans: effectiveTotal,
            simplexScans: simplex,
            duplexScans: duplex,
            pickupRollerCount: readInt(forKey: ESCI2Key.pickupRollerCounter),
            pickupRollerLifeLimit: readInt(forKey: ESCI2Key.pickupRollerLifeLimit, fallback: 200_000),
            retardRollerCount: readInt(forKey: ESCI2Key.retardRollerCounter),
            retardRollerLifeLimit: readInt(forKey: ESCI2Key.retardRollerLifeLimit, fallback: 200_000),
            separationPadCount: readInt(forKey: ESCI2Key.separationPadCounter),
            separationPadLifeLimit: readInt(forKey: ESCI2Key.separationPadLifeLimit, fallback: 200_000),
            rollerKitCount: readInt(forKey: ESCI2Key.rollerKitCounter),
            rollerKitLifeLimit: readInt(forKey: ESCI2Key.rollerKitLifeLimit, fallback: 200_000),
            paperJamCount: readInt(forKey: ESCI2Key.paperJamCounter),
            ultraSonicDoubleFeedCount: readInt(forKey: ESCI2Key.ultraSonicDoubleFeedCounter),
            paperProtectionCount: readInt(forKey: ESCI2Key.paperProtectionCounter),
            powerSaveMinutes: readInt(forKey: ESCI2Key.powerSaveTime, fallback: 15),
            powerOffMinutes: readInt(forKey: ESCI2Key.powerOffTime, fallback: 60),
            directPowerOn: readInt(forKey: ESCI2Key.directPowerOn),
            topCorrectionFront: readInt(forKey: ESCI2Key.documentTopCorrectionFront),
            topCorrectionBack: readInt(forKey: ESCI2Key.documentTopCorrectionBack),
            driveCorrectionFront: readInt(forKey: ESCI2Key.documentDriveCorrectionFront),
            driveCorrectionBack: readInt(forKey: ESCI2Key.documentDriveCorrectionBack)
        )
    }

    // MARK: - Hardware Maintenance Actions

    public func runHardwareCleaning() throws {
        if let native = nativeSession {
            try native.runHardwareCleaning()
            return
        }
        guard let scanner = scannerObj else { return }
        let rc = ObjCInvoke.int32(scanner, "doCleaning")
        if rc != 0 {
            throw DS785WBridgeError.scanFailed(message: "하드웨어 클리닝 명령 실패 (코드: \(rc))")
        }
    }

    public func runHardwareCalibration() throws {
        if let native = nativeSession {
            try native.runHardwareCalibration()
            return
        }
        guard let scanner = scannerObj else { return }
        let rc = ObjCInvoke.int32(scanner, "doCalibration")
        if rc != 0 {
            throw DS785WBridgeError.scanFailed(message: "센서 캘리브레이션 명령 실패 (코드: \(rc))")
        }
    }

    // MARK: - Verified Parameter Mapping & Validation

    /// Resolves `ScanParameters` to a verified `ESColorFormat` constant (`0x708` RGB24, `0x808` Mono8, `0x801` Mono1),
    /// strictly honoring `supportedColorFormats` (`NSIndexSet`) so `-[ESCI2Scanner setColorFormat:]` never asserts.
    public static func resolveColorFormatCode(for params: ScanParameters, supported: IndexSet?) -> Int {
        let isMacDirect = (params.pipelineMode == .macDirectISP)
        let candidates: [ESCI2ColorFormat] = {
            if isMacDirect {
                // In Mac Direct ISP mode, capture full 24-bit RGB or 8-bit Gray linear sensor data
                // and convert to mono/tone on Mac in 32-bit float instead of 1-bit scanner thresholding.
                switch params.colorMode {
                case .grayscale8:
                    return [.mono8, .green8, .rgb24]
                case .color24, .mono1, .autoColor:
                    return [.rgb24, .mono8]
                }
            }
            switch params.colorMode {
            case .color24, .autoColor:
                return [.rgb24, .mono8]
            case .grayscale8:
                return [.mono8, .green8, .rgb24]
            case .mono1:
                return [.mono1, .green1, .mono8, .rgb24]
            }
        }()

        if let supported, !supported.isEmpty {
            for candidate in candidates where supported.contains(candidate.rawValue) {
                return candidate.rawValue
            }
            if let fallback = supported.first {
                return fallback
            }
        }
        return candidates[0].rawValue
    }

    /// Maps `quietMode` (`Bool`) to Epson's `ESQuietMode` (`1 = 'OFF '`, `2 = 'ON  '`, `0 = 'PREF'`).
    public static func resolveQuietModeCode(enabled: Bool, supported: IndexSet?) -> Int? {
        let candidates: [ESCI2QuietMode] = enabled
            ? [.on, .devicePreference]
            : [.off, .devicePreference]
        guard let supported, !supported.isEmpty else {
            return nil
        }
        for candidate in candidates where supported.contains(candidate.rawValue) {
            return candidate.rawValue
        }
        return nil
    }

    /// Validates or snaps an integer parameter against `availableValuesForKey:` (`IndexSet` or `[NSNumber]`)
    /// in O(1) without materializing large index sets, preventing `containsIndex:` assertion failures in `Scanner.framework`.
    public static func resolveSupportedInt(_ desired: Int, available: Any?) -> Int? {
        guard let available else { return nil }
        if available is NSNull {
            return desired
        }
        if let idxSet = available as? IndexSet {
            guard !idxSet.isEmpty else { return nil }
            if desired >= 0, idxSet.contains(desired) {
                return desired
            }
            let clampedTarget = max(0, desired)
            let lower = idxSet.integerLessThanOrEqualTo(clampedTarget)
            let upper = idxSet.integerGreaterThanOrEqualTo(clampedTarget)
            switch (lower, upper) {
            case let (l?, u?):
                return (clampedTarget - l <= u - clampedTarget) ? l : u
            case let (l?, nil):
                return l
            case let (nil, u?):
                return u
            case (nil, nil):
                return idxSet.first
            }
        }
        if let nums = available as? [NSNumber] {
            let ints = nums.map(\.intValue)
            guard !ints.isEmpty else { return nil }
            if ints.contains(desired) {
                return desired
            }
            return ints.min(by: { abs($0 - desired) < abs($1 - desired) })
        }
        return desired
    }

    /// Selects the smallest hardware-supported optical DPI `>= desired` (or highest optical DPI when upscaling, e.g. 1200 -> 600),
    /// based on the resolutions the device reports via `availableValuesForKey:` (`<=300` -> `300`, `360..1200` -> `600`).
    public static func resolveHardwareDPI(_ desired: Int, available: Any?) -> Int? {
        guard let available else { return nil }
        if available is NSNull {
            return desired
        }
        let clamped = max(DS785WConstants.minResolution, desired)
        if let idxSet = available as? IndexSet {
            guard !idxSet.isEmpty else { return nil }
            if let ge = idxSet.integerGreaterThanOrEqualTo(clamped) {
                return ge
            }
            return idxSet.last
        }
        if let nums = available as? [NSNumber] {
            let sorted = nums.map(\.intValue).sorted()
            guard !sorted.isEmpty else { return nil }
            if let ge = sorted.first(where: { $0 >= clamped }) {
                return ge
            }
            return sorted.last
        }
        return desired
    }

    @discardableResult
    private func setValidatedInt(_ desired: Int, forKey key: String, exactOnly: Bool = false) -> Int? {
        guard let scanner = scannerObj else { return nil }
        let avail = availableValues(forKey: key)
        if exactOnly {
            if let idxSet = avail as? IndexSet {
                guard desired >= 0, idxSet.contains(desired) else { return nil }
            } else if let nums = avail as? [NSNumber] {
                guard nums.contains(where: { $0.intValue == desired }) else { return nil }
            } else if avail == nil {
                return nil
            }
            ObjCInvoke.setKeyValue(scanner, value: NSNumber(value: desired), forKey: key)
            return desired
        }
        guard let resolved = Self.resolveSupportedInt(desired, available: avail) else {
            return nil
        }
        ObjCInvoke.setKeyValue(scanner, value: NSNumber(value: resolved), forKey: key)
        return resolved
    }

    private func isBoolSupported(_ flag: Bool, forKey key: String) -> Bool {
        guard let avail = availableValues(forKey: key) else { return false }
        let target = flag ? 1 : 0
        if let nums = avail as? [NSNumber] {
            return nums.contains { $0.intValue == target }
        }
        if let idxSet = avail as? IndexSet {
            return idxSet.contains(target)
        }
        return false
    }

    private func setValidatedBool(_ flag: Bool, forKey key: String) {
        guard let scanner = scannerObj, isBoolSupported(flag, forKey: key) else { return }
        ObjCInvoke.setKeyValue(scanner, value: NSNumber(value: flag), forKey: key)
    }

    /// Parses the live calibrated ADF backing RGB & tolerance dictionary read via KVC
    /// (`documentFeederBGLevelFront` / `documentFeederBGLevelBack`).
    public static func parsePlatenBGLevel(_ rawDict: Any?) -> PlatenBGLevel? {
        guard let dict = rawDict as? NSDictionary else { return nil }
        func byte(_ key: String) -> UInt8? {
            guard let n = dict[key] as? NSNumber else { return nil }
            return UInt8(clamping: n.intValue)
        }
        let r = byte("bgLevelKeyRed") ?? byte("red")
        let g = byte("bgLevelKeyGreen") ?? byte("green")
        let b = byte("bgLevelKeyBlue") ?? byte("blue")
        let m = byte("bgLevelKeyMono") ?? byte("mono")
        guard r != nil || m != nil else { return nil }
        let monoVal = m ?? r ?? 108
        return PlatenBGLevel(
            red: r ?? monoVal,
            redWidth: byte("bgLevelKeyRedWidth") ?? byte("redRange") ?? 24,
            green: g ?? monoVal,
            greenWidth: byte("bgLevelKeyGreenWidth") ?? byte("greenRange") ?? 24,
            blue: b ?? monoVal,
            blueWidth: byte("bgLevelKeyBlueWidth") ?? byte("blueRange") ?? 24,
            mono: monoVal,
            monoWidth: byte("bgLevelKeyMonoWidth") ?? byte("monoRange") ?? 24
        )
    }

    /// Configures hardware `autoCropping`, `autoCroppingInscribed`, and `overScanForCropping` / `overScan`
    /// based on KVC capability queries (`availableValuesForKey:`) for the active resolution and pipeline mode.
    private func applyEpsonAutoCropAndOverScanSettings(_ params: ScanParameters, isMacDirect: Bool) {
        if params.autoCrop {
            let hwAutoCropSupported = isBoolSupported(true, forKey: ESCI2Key.autoCropping)
            if hwAutoCropSupported && !isMacDirect {
                setValidatedBool(true, forKey: ESCI2Key.autoCropping)
                if params.inscribedAutoCrop && isBoolSupported(true, forKey: ESCI2Key.autoCroppingInscribed) {
                    setValidatedBool(true, forKey: ESCI2Key.autoCroppingInscribed)
                } else {
                    setValidatedBool(false, forKey: ESCI2Key.autoCroppingInscribed)
                }
                setValidatedBool(false, forKey: ESCI2Key.overScanForCropping)
                setValidatedBool(params.overScan, forKey: ESCI2Key.overScan)
            } else if hwAutoCropSupported && isMacDirect {
                // Hardware auto-crop is supported at <=300dpi even in Mac Direct ISP
                setValidatedBool(true, forKey: ESCI2Key.autoCropping)
                setValidatedBool(false, forKey: ESCI2Key.autoCroppingInscribed)
                setValidatedBool(false, forKey: ESCI2Key.overScanForCropping)
                setValidatedBool(params.overScan, forKey: ESCI2Key.overScan)
            } else {
                // When hardware `autoCropping` is unavailable (e.g. 600dpi optical sensor mode),
                // enable `overScanForCropping` (or `overScan` fallback) so all 4 paper edges—including
                // the leading top edge and tilted corners—are framed by clean calibrated ADF backing.
                setValidatedBool(false, forKey: ESCI2Key.autoCropping)
                setValidatedBool(false, forKey: ESCI2Key.autoCroppingInscribed)
                if isBoolSupported(true, forKey: ESCI2Key.overScanForCropping) {
                    setValidatedBool(true, forKey: ESCI2Key.overScanForCropping)
                } else {
                    setValidatedBool(true, forKey: ESCI2Key.overScan)
                }
            }
        } else {
            setValidatedBool(false, forKey: ESCI2Key.autoCropping)
            setValidatedBool(false, forKey: ESCI2Key.autoCroppingInscribed)
            setValidatedBool(false, forKey: ESCI2Key.overScanForCropping)
            setValidatedBool(params.overScan, forKey: ESCI2Key.overScan)
        }
    }

    private func setValidatedFloat(_ value: Float, forKey key: String) {
        guard let scanner = scannerObj, let avail = availableValues(forKey: key) else { return }
        if let arr = avail as? [Any], arr.isEmpty { return }
        if let idxSet = avail as? IndexSet, idxSet.isEmpty { return }
        ObjCInvoke.setKeyValue(scanner, value: NSNumber(value: value), forKey: key)
    }

    private func applyGammaLUT(_ lut: NSData, on scanner: NSObject) {
        guard let supportedChannels = ObjCInvoke.object(scanner, "supportedGammaChannels") as? IndexSet,
              !supportedChannels.isEmpty else {
            return
        }
        if supportedChannels.contains(ESCI2GammaChannel.red.rawValue) {
            ObjCInvoke.setKeyValue(scanner, value: lut, forKey: ESCI2Key.gammaTableRed)
        }
        if supportedChannels.contains(ESCI2GammaChannel.green.rawValue) {
            ObjCInvoke.setKeyValue(scanner, value: lut, forKey: ESCI2Key.gammaTableGreen)
        }
        if supportedChannels.contains(ESCI2GammaChannel.blue.rawValue) {
            ObjCInvoke.setKeyValue(scanner, value: lut, forKey: ESCI2Key.gammaTableBlue)
        }
        if supportedChannels.contains(ESCI2GammaChannel.mono.rawValue) {
            ObjCInvoke.setKeyValue(scanner, value: lut, forKey: ESCI2Key.gammaTableMono)
        }
    }

    // MARK: - Scan Execution

    public func applyScanParameters(_ params: ScanParameters) {
        guard let scanner = scannerObj else { return }
        let targetDPI = max(DS785WConstants.minResolution, min(DS785WConstants.maxUpscaledResolution, params.dpi))
        requestedScanDPI = targetDPI

        // 1. Priority keys first (matching `ESCI2Scanner.priorKeys` order so `setFunctionalUnitType:` doesn't reset later keys)
        if let supportedUnits = ObjCInvoke.object(scanner, "supportedFunctionalUnitTypes") as? IndexSet,
           !supportedUnits.isEmpty {
            let unitCode = supportedUnits.contains(2) ? 2 : (supportedUnits.first ?? 2)
            ObjCInvoke.setKeyValue(scanner, value: NSNumber(value: unitCode), forKey: ESCI2Key.functionalUnitType)
        } else {
            _ = setValidatedInt(2, forKey: ESCI2Key.functionalUnitType)
        }

        let maxHwX = maxHardwareDPI(forKey: ESCI2Key.xResolution, fallback: DS785WConstants.maxSensorOpticalDPI)
        let maxHwY = maxHardwareDPI(forKey: ESCI2Key.yResolution, fallback: DS785WConstants.maxSensorOpticalDPI)
        let desiredX = max(DS785WConstants.minResolution, min(targetDPI, maxHwX))
        let desiredY = max(DS785WConstants.minResolution, min(targetDPI, maxHwY))
        if let resolvedX = Self.resolveHardwareDPI(desiredX, available: availableValues(forKey: ESCI2Key.xResolution)) {
            ObjCInvoke.setKeyValue(scanner, value: NSNumber(value: resolvedX), forKey: ESCI2Key.xResolution)
            hardwareScanXDPI = resolvedX
        } else {
            hardwareScanXDPI = setValidatedInt(desiredX, forKey: ESCI2Key.xResolution) ?? desiredX
        }
        if let resolvedY = Self.resolveHardwareDPI(desiredY, available: availableValues(forKey: ESCI2Key.yResolution)) {
            ObjCInvoke.setKeyValue(scanner, value: NSNumber(value: resolvedY), forKey: ESCI2Key.yResolution)
            hardwareScanYDPI = resolvedY
        } else {
            hardwareScanYDPI = setValidatedInt(desiredY, forKey: ESCI2Key.yResolution) ?? desiredY
        }

        let isMacDirect = (params.pipelineMode == .macDirectISP)
        let supportedCF = ObjCInvoke.object(scanner, "supportedColorFormats") as? IndexSet
        let colorFormatCode = Self.resolveColorFormatCode(for: params, supported: supportedCF)
        if let supportedCF, !supportedCF.isEmpty {
            if supportedCF.contains(colorFormatCode) {
                ObjCInvoke.setKeyValue(scanner, value: NSNumber(value: colorFormatCode), forKey: ESCI2Key.colorFormat)
            }
        } else {
            _ = setValidatedInt(colorFormatCode, forKey: ESCI2Key.colorFormat, exactOnly: true)
        }

        // Keep hardware auto-color off: DS-785W ASIC only does coarse 2-way RGB/1-bit thresholding
        // that loses grayscale diagrams. Capturing RGB24 lets Mac classify accurately into Color / Grayscale / 1-bit B&W.
        setValidatedBool(false, forKey: ESCI2Key.detectColorTypeEnabled)

        // Guard `setScanAreaInPixel:` against its three internal assertions:
        // 1) `maxScanSizeInLongLength.width > 0 && height > 0`
        // 2) `xRes > 0 && yRes > 0`
        // 3) `NSIntersectsRect(supportedArea, scanAreaInPixel)`
        let rawLongMax = ObjCInvoke.cgSize(scanner, ESCI2Key.maxScanSizeInLongLength)
        let stdMax = ObjCInvoke.cgSize(scanner, ESCI2Key.maxScanSize)
        let longMaxInches = (rawLongMax.width > 0.0 && rawLongMax.height > 0.0) ? rawLongMax : stdMax
        if hardwareScanXDPI > 0, hardwareScanYDPI > 0, longMaxInches.width > 0.0, longMaxInches.height > 0.0 {
            let maxPixelW = max(64, Int((Double(longMaxInches.width) * Double(hardwareScanXDPI)).rounded(.down)))
            let maxPixelH = max(64, Int((Double(longMaxInches.height) * Double(hardwareScanYDPI)).rounded(.down)))
            var widthPixels = Int((params.pageWidthMm / 25.4) * Double(hardwareScanXDPI))
            var heightPixels = Int((params.pageHeightMm / 25.4) * Double(hardwareScanYDPI))

            if params.autoCrop, stdMax.width > 0.0, stdMax.height > 0.0 {
                // Allow full standard ADF window (up to 8.55" x 15.0", covering 50.8mm cards/receipts through A4 & Legal 14"):
                // `paperEndDetection` stops physical feeding as soon as small sheets exit, and 2-pass `cropToPaperSheet`
                // trims any `lengthPadding` or side platen at 600dpi (`ESSWAutoSize = 1`).
                let autoCropInchesW = min(8.55, Double(stdMax.width))
                let autoCropInchesH = min(15.0, Double(stdMax.height))
                widthPixels = max(widthPixels, Int((autoCropInchesW * Double(hardwareScanXDPI)).rounded(.down)))
                heightPixels = max(heightPixels, Int((autoCropInchesH * Double(hardwareScanYDPI)).rounded(.down)))
            }

            widthPixels = max(64, min(widthPixels, maxPixelW))
            heightPixels = max(64, min(heightPixels, maxPixelH))
            let areaValue = NSValue(rect: NSRect(x: 0, y: 0, width: widthPixels, height: heightPixels))
            ObjCInvoke.setKeyValue(scanner, value: areaValue, forKey: ESCI2Key.scanAreaInPixel)
        }

        let isOneBit = (colorFormatCode & 0xFF) == 1

        if isMacDirect {
            // Bypass harsh in-scanner 8-bit sharpening/clipping (`skipImageEnhancement = true`), while keeping
            // factory-calibrated sRGB color matrix and perceptual gamma 2.2 (`UG22`, fallback `UG18`) for both
            // RAW and JPEG transfers so 8-bit captures have accurate sRGB color & natural paper brightness.
            applyEpsonAutoCropAndOverScanSettings(params, isMacDirect: true)
            setValidatedBool(true, forKey: ESCI2Key.paperEndDetection)
            let appliedImgFmt = setValidatedInt(0, forKey: ESCI2Key.imageFormat) ?? 0
            for candidateGamma in [
                ESCI2GammaMode.gamma22.rawValue,
                ESCI2GammaMode.gamma18.rawValue,
                ESCI2GammaMode.linear10.rawValue
            ] {
                if setValidatedInt(candidateGamma, forKey: ESCI2Key.gammaMode, exactOnly: true) != nil {
                    break
                }
            }
            if appliedImgFmt == 1 && !isOneBit {
                let optimalDirectQ: Int = {
                    if targetDPI > hardwareScanXDPI {
                        return max(98, min(100, params.jpegQuality))
                    }
                    if hardwareScanXDPI >= 600 {
                        return max(96, min(98, params.jpegQuality))
                    }
                    return 92
                }()
                _ = setValidatedInt(optimalDirectQ, forKey: ESCI2Key.jpegQuality)
            }
            setValidatedBool(params.duplex, forKey: ESCI2Key.duplex)
            setValidatedBool(true, forKey: ESCI2Key.skipImageEnhancement)
            setValidatedBool(false, forKey: ESCI2Key.skewCorrection)
            _ = setValidatedInt(0, forKey: ESCI2Key.brightness)
            _ = setValidatedInt(0, forKey: ESCI2Key.contrast)
            _ = setValidatedInt(0, forKey: ESCI2Key.backgroundRemoval)
            _ = setValidatedInt(0, forKey: ESCI2Key.sharpnessFilterLevel)
            setValidatedFloat(0.0, forKey: ESCI2Key.edgeFillWidthTop)
            setValidatedFloat(0.0, forKey: ESCI2Key.edgeFillWidthBottom)
            setValidatedFloat(0.0, forKey: ESCI2Key.edgeFillWidthLeft)
            setValidatedFloat(0.0, forKey: ESCI2Key.edgeFillWidthRight)
            setValidatedBool(false, forKey: ESCI2Key.detectBlankPageEnabled)
        } else {
            // Hardware ISP mode (fast JPEG/ASIC processing inside DS-785W)
            let needsHighResUpscale = (targetDPI > hardwareScanXDPI || targetDPI > hardwareScanYDPI)
            applyEpsonAutoCropAndOverScanSettings(params, isMacDirect: false)
            // Critical for end-to-end speed: stop CIS capture immediately when the sheet's trailing edge passes!
            setValidatedBool(true, forKey: ESCI2Key.paperEndDetection)
            for candidateGamma in [
                ESCI2GammaMode.gamma22.rawValue,
                ESCI2GammaMode.gamma18.rawValue,
                ESCI2GammaMode.linear10.rawValue
            ] {
                if setValidatedInt(candidateGamma, forKey: ESCI2Key.gammaMode, exactOnly: true) != nil {
                    break
                }
            }

            // 1-bit monochrome (`M001`) only supports uncompressed transfer (`imageFormat == 0`) in `ESCI2Scanner`.
            let desiredImgFmt = (!isOneBit && params.transferFormat == .hardwareJPEG) ? 1 : 0
            let appliedImgFmt = setValidatedInt(desiredImgFmt, forKey: ESCI2Key.imageFormat) ?? 0

            if appliedImgFmt == 1 && !isOneBit {
                let requestedQ = max(1, min(100, params.jpegQuality))
                let effectiveQ = needsHighResUpscale ? max(98, requestedQ) : requestedQ
                _ = setValidatedInt(effectiveQ, forKey: ESCI2Key.jpegQuality)
            }

            setValidatedBool(params.duplex, forKey: ESCI2Key.duplex)
            setValidatedBool(params.skipHardwareEnhancement, forKey: ESCI2Key.skipImageEnhancement)
            setValidatedBool(params.hardwareSkewCorrection, forKey: ESCI2Key.skewCorrection)

            _ = setValidatedInt(params.brightness, forKey: ESCI2Key.brightness)
            _ = setValidatedInt(params.contrast, forKey: ESCI2Key.contrast)
            if isOneBit {
                _ = setValidatedInt(params.threshold, forKey: ESCI2Key.threshold)
            }
            _ = setValidatedInt(params.backgroundRemoval, forKey: ESCI2Key.backgroundRemoval)
            _ = setValidatedInt(params.sharpnessLevel, forKey: ESCI2Key.sharpnessFilterLevel)
            setValidatedBool(params.skipBlankPagesHardware, forKey: ESCI2Key.detectBlankPageEnabled)
            if params.skipBlankPagesHardware {
                _ = setValidatedInt(params.blankPageHardwareLevel, forKey: ESCI2Key.detectBlankPageLevel)
            }

            if let gamma = params.customGammaValue, gamma > 0.1 {
                let lut = Self.buildGammaLUTData(gamma: gamma) as NSData
                applyGammaLUT(lut, on: scanner)
            }
        }

        if let frontLight = params.lightIntensityFront {
            _ = setValidatedInt(frontLight, forKey: ESCI2Key.lightIntensityFB)
        }
        if let backLight = params.lightIntensityBack {
            _ = setValidatedInt(backLight, forKey: ESCI2Key.lightIntensityBack)
        }

        // 3. Ultrasonic Double-Feed & Paper Protection
        switch params.doubleFeedPolicy {
        case .off:
            _ = setValidatedInt(0, forKey: ESCI2Key.doubleFeedDetection, exactOnly: true)
        case .standard:
            _ = setValidatedInt(1, forKey: ESCI2Key.doubleFeedDetection)
        case .highSensitivity:
            _ = setValidatedInt(2, forKey: ESCI2Key.doubleFeedDetection)
        case .rangedZone:
            _ = setValidatedInt(1, forKey: ESCI2Key.doubleFeedDetection)
            if ObjCInvoke.bool(scanner, "doubleFeedDetectionRangeSupported") {
                // `setDoubleFeedDetectionRangeOffset:` / `Length:` take `float` in inches (`mm / 25.4`).
                if let offsetMm = params.doubleFeedRangeOffsetMm {
                    setValidatedFloat(Float(offsetMm / 25.4), forKey: ESCI2Key.doubleFeedDetectionRangeOffset)
                }
                if let lenMm = params.doubleFeedRangeLengthMm {
                    setValidatedFloat(Float(lenMm / 25.4), forKey: ESCI2Key.doubleFeedDetectionRangeLength)
                }
            }
        }

        setValidatedBool(params.paperProtectionLevel > 0, forKey: ESCI2Key.imagePaperProtection)

        let supportedQuiet = ObjCInvoke.object(scanner, "supportedQuietModes") as? IndexSet
        if let quietCode = Self.resolveQuietModeCode(enabled: params.quietMode, supported: supportedQuiet) {
            ObjCInvoke.setKeyValue(scanner, value: NSNumber(value: quietCode), forKey: ESCI2Key.quietMode)
        }

        let laminatedCode = params.laminatedPaperMode ? 1 : 0
        _ = setValidatedInt(laminatedCode, forKey: ESCI2Key.laminatedPaperMode, exactOnly: true)

        setValidatedBool(params.cardMode, forKey: ESCI2Key.cardScanning)
        _ = setValidatedInt(max(0, params.maxPages), forKey: ESCI2Key.pagesToBeScanned)

        // 4. Direct raw KVC register overrides (validated so user overrides can never trigger NSParameterAssert/assert)
        for (key, val) in params.rawOverrides {
            _ = setValidatedInt(val, forKey: key)
        }

        // 5. Cache live per-surface calibrated ADF backing reflectance for Chebyshev chromatic sheet segmentation
        frontPlatenBG = Self.parsePlatenBGLevel(readValue(forKey: ESCI2Key.documentFeederBGLevelFront))
        backPlatenBG = Self.parsePlatenBGLevel(readValue(forKey: ESCI2Key.documentFeederBGLevelBack))
    }

    public func performScan(
        parameters: ScanParameters,
        onTransferCompleted: (() -> Void)? = nil
    ) throws -> [ScannedPage] {
        if let native = nativeSession {
            native.onRawPagePacket = onRawPagePacket
            native.onPageScanned = onPageScanned
            defer {
                native.onRawPagePacket = nil
                native.onPageScanned = nil
            }
            return try native.performScan(parameters: parameters, onTransferCompleted: onTransferCompleted)
        }
        guard let scanner = scannerObj else {
            throw DS785WBridgeError.scanFailed(message: "스캐너 세션이 열려 있지 않습니다.")
        }

        pageLock.lock()
        receivedPages.removeAll()
        receivedRawPackets.removeAll()
        receivedPacketCount = 0
        scanCompletionError = nil
        pageLock.unlock()

        applyScanParameters(parameters)

        let supportsJobMode = scanner.responds(to: NSSelectorFromString("startJobInMode:"))
        if supportsJobMode {
            _ = ObjCInvoke.int32WithUInt8(scanner, "startJobInMode:", 1)
        }
        defer {
            if supportsJobMode {
                _ = ObjCInvoke.int32WithUInt8(scanner, "stopJobInMode:", 1)
            }
        }

        let rc = ObjCInvoke.int32(scanner, "scan")
        pageLock.lock()
        let rawPackets = receivedRawPackets
        let totalCount = receivedPacketCount
        let callbackErr = scanCompletionError
        pageLock.unlock()

        if totalCount > 0 {
            // Fire BEFORE `stopJobInMode:` so the consumer writes the final PDF immediately without post-scan stall!
            onTransferCompleted?()
        }

        if rc != 0 && totalCount == 0 {
            throw DS785WBridgeError.scanFailed(message: "스캔 실행 오류 (\(DS785WBridgeError.describeEpsonCode(rc))).")
        }
        if let err = callbackErr, totalCount == 0 {
            let code = Int32(err.code)
            if code > 0 {
                throw DS785WBridgeError.scanFailed(message: "스캔 실행 오류 (\(DS785WBridgeError.describeEpsonCode(code))).")
            }
            throw DS785WBridgeError.scanFailed(message: err.localizedDescription)
        }

        if rawPackets.isEmpty {
            return []
        }

        // Decode collected packets in parallel across CPU cores when not using live `onRawPagePacket` streaming.
        let decodedBuffer = UnsafeMutablePointer<ScannedPage?>.allocate(capacity: rawPackets.count)
        decodedBuffer.initialize(repeating: nil, count: rawPackets.count)
        defer {
            decodedBuffer.deinitialize(count: rawPackets.count)
            decodedBuffer.deallocate()
        }
        DispatchQueue.concurrentPerform(iterations: rawPackets.count) { idx in
            decodedBuffer[idx] = Self.decodeRawPacket(rawPackets[idx])
        }
        var pages: [ScannedPage] = []
        pages.reserveCapacity(rawPackets.count)
        for idx in 0..<rawPackets.count {
            if let page = decodedBuffer[idx] {
                pages.append(page)
                onPageScanned?(page)
            }
        }
        return pages
    }

    public static func buildGammaLUTData(gamma: Double) -> Data {
        var bytes = [UInt8](repeating: 0, count: 256)
        let inv = 1.0 / max(0.1, gamma)
        for i in 0..<256 {
            let normalized = Double(i) / 255.0
            let corrected = pow(normalized, inv) * 255.0
            bytes[i] = UInt8(max(0, min(255, Int(corrected.rounded()))))
        }
        return Data(bytes)
    }

    // MARK: - ESScannerDelegate Objective-C Callbacks

    @objc(scanner:willScanToScannedImageHandle:)
    public func scanner(_ scanner: AnyObject, willScanToScannedImageHandle handle: AnyObject) {}

    @objc(scanner:didScanToScannedImageHandle:)
    public func scanner(_ scanner: AnyObject, didScanToScannedImageHandle handle: AnyObject) {
        // Skip hardware-detected blank page if `isAutpDetectBlankPage` (Epson's selector spelling) is set.
        if ObjCInvoke.bool(handle, "isAutpDetectBlankPage") {
            return
        }
        ObjCInvoke.voidWithUInt64(handle, "seekToOffset:", 0)
        guard let rawData = ObjCInvoke.object(handle, "readDataToEnd") as? Data, !rawData.isEmpty else {
            return
        }

        let format = ObjCInvoke.int32(handle, "imageFormat")
        let upsideDown = ObjCInvoke.bool(handle, "isUpsideDown")
        let size = ObjCInvoke.cgSize(handle, "imageSize")
        let bitsPerSample = Int(ObjCInvoke.uint64(handle, "bitsPerSample"))
        let samplesPerPixel = Int(ObjCInvoke.uint64(handle, "samplesPerPixel"))
        let reportedBytesPerRow = Int(ObjCInvoke.uint64(handle, "bytesPerRow"))
        let surfaceRaw = ObjCInvoke.int32(handle, "surfaceType")
        let surface: ScannedSurface = (surfaceRaw == 1) ? .back : .front
        let paperSerial = Int(ObjCInvoke.uint64(handle, "paperSerialNumber"))
        let isDoubleFeed = ObjCInvoke.bool(handle, "isDoubleFeed")
        let capturedDPI = max(hardwareScanXDPI, hardwareScanYDPI)
        let surfaceBG = (surface == .back ? backPlatenBG : frontPlatenBG) ?? frontPlatenBG ?? backPlatenBG

        pageLock.lock()
        receivedPacketCount += 1
        let idx = receivedPacketCount
        let streamCallback = onRawPagePacket
        let packet = RawScannedPagePacket(
            pageIndex: idx,
            paperSerial: paperSerial,
            surface: surface,
            rawData: rawData,
            imageFormat: format,
            upsideDown: upsideDown,
            width: Int(size.width),
            height: Int(size.height),
            bitsPerSample: bitsPerSample,
            samplesPerPixel: samplesPerPixel,
            reportedBytesPerRow: reportedBytesPerRow,
            dpi: capturedDPI,
            doubleFeedDetected: isDoubleFeed,
            platenBGLevel: surfaceBG
        )
        if streamCallback == nil {
            receivedRawPackets.append(packet)
        }
        pageLock.unlock()

        // Emit immediately (<1ms) without decoding on the USB/TCP transfer thread!
        streamCallback?(packet)
    }

    @objc(scanner:didCompleteScanningWithError:)
    public func scanner(_ scanner: AnyObject, didCompleteScanningWithError error: NSError?) {
        if let error {
            pageLock.lock()
            scanCompletionError = error
            pageLock.unlock()
        }
    }

    @objc(scanner:didInterruptScanningWithError:)
    public func scanner(_ scanner: AnyObject, didInterruptScanningWithError error: NSError?) {
        if let error {
            pageLock.lock()
            scanCompletionError = error
            pageLock.unlock()
        }
    }

    @objc(scanner:didEncounterDeviceCommunicationError:)
    public func scanner(_ scanner: AnyObject, didEncounterDeviceCommunicationError error: NSError?) {
        if let error {
            pageLock.lock()
            scanCompletionError = error
            pageLock.unlock()
        }
    }

    @objc(scanner:didPressButton:)
    public func scanner(_ scanner: AnyObject, didPressButton button: Int) {
        let resolved = button > 0 ? button : 1
        pageLock.lock()
        pendingDelegatePushEvents.append(.scanRequested(buttonID: resolved))
        pageLock.unlock()
        onButtonPressed?(resolved)
    }

    @objc(scannerDidRequestPushScanConnection:)
    public func scannerDidRequestPushScanConnection(_ scanner: AnyObject) {
        pageLock.lock()
        pendingDelegatePushEvents.append(.scanRequested(buttonID: 1))
        pageLock.unlock()
        onButtonPressed?(1)
    }

    @objc(scannerDidNotifyStatusChange:)
    public func scannerDidNotifyStatusChange(_ scanner: AnyObject) {
        pageLock.lock()
        pendingDelegatePushEvents.append(.statusChanged)
        pageLock.unlock()
    }

    @objc(scannerDidRequestStop:)
    public func scannerDidRequestStop(_ scanner: AnyObject) {
        pageLock.lock()
        pendingDelegatePushEvents.append(.stopRequested)
        pageLock.unlock()
    }

    @objc(scannerWillBeginContinuousScanning:)
    public func scannerWillBeginContinuousScanning(_ scanner: AnyObject) {}

    @objc(scannerDidEndContinuousScanning:)
    public func scannerDidEndContinuousScanning(_ scanner: AnyObject) {}

    @objc(scannerWillWarmUp:)
    public func scannerWillWarmUp(_ scanner: AnyObject) {}

    @objc(scannerDidWarmUp:)
    public func scannerDidWarmUp(_ scanner: AnyObject) {}

    private func maxHardwareDPI(forKey key: String, fallback: Int) -> Int {
        if let idxSet = availableValues(forKey: key) as? IndexSet, let last = idxSet.last, last > 0 {
            return min(last, DS785WConstants.maxSensorOpticalDPI)
        }
        if let nums = availableValues(forKey: key) as? [NSNumber], let maxVal = nums.map(\.intValue).max(), maxVal > 0 {
            return min(maxVal, DS785WConstants.maxSensorOpticalDPI)
        }
        return fallback
    }

    // MARK: - Helpers

    public static func decodeRawPacket(_ packet: RawScannedPagePacket) -> ScannedPage? {
        guard let cgImage = decodeRawImageBuffer(
            rawData: packet.rawData,
            format: packet.imageFormat,
            upsideDown: packet.upsideDown,
            width: packet.width,
            height: packet.height,
            bitsPerSample: packet.bitsPerSample,
            samplesPerPixel: packet.samplesPerPixel,
            reportedBytesPerRow: packet.reportedBytesPerRow
        ) else {
            return nil
        }
        return ScannedPage(
            pageIndex: packet.pageIndex,
            paperSerial: packet.paperSerial,
            surface: packet.surface,
            cgImage: cgImage,
            dpi: packet.dpi,
            doubleFeedDetected: packet.doubleFeedDetected,
            platenBGLevel: packet.platenBGLevel
        )
    }

    private static func decodeRawImageBuffer(
        rawData: Data,
        format: Int32,
        upsideDown: Bool,
        width: Int,
        height: Int,
        bitsPerSample: Int,
        samplesPerPixel: Int,
        reportedBytesPerRow: Int
    ) -> CGImage? {
        guard !rawData.isEmpty else { return nil }

        // Format 1 (or JPEG header 0xFF 0xD8): Hardware JPEG stream
        if format == 1 || (rawData.count > 2 && rawData[0] == 0xFF && rawData[1] == 0xD8) {
            let cacheOpts = [kCGImageSourceShouldCacheImmediately: true] as CFDictionary
            if let src = CGImageSourceCreateWithData(rawData as CFData, nil),
               let img = CGImageSourceCreateImageAtIndex(src, 0, cacheOpts) {
                return upsideDown ? rotate180(img) : img
            }
        }

        // Format 0: Uncompressed RAW pixel buffer
        guard width > 0, height > 0, bitsPerSample > 0, samplesPerPixel > 0 else {
            return nil
        }

        let bitsPerPixel = bitsPerSample * samplesPerPixel
        let tightBytesPerRow = (width * bitsPerPixel + 7) / 8
        let bytesPerRow: Int = {
            if reportedBytesPerRow > 0 && reportedBytesPerRow * height <= rawData.count {
                return reportedBytesPerRow
            }
            if tightBytesPerRow > 0 && tightBytesPerRow * height == rawData.count {
                return tightBytesPerRow
            }
            return max(tightBytesPerRow, reportedBytesPerRow)
        }()
        guard bytesPerRow > 0 else { return nil }

        let availableRows = rawData.count / bytesPerRow
        let effectiveHeight = min(height, availableRows)
        guard effectiveHeight > 0 else { return nil }

        let colorSpace: CGColorSpace = (samplesPerPixel >= 3)
            ? CGColorSpaceCreateDeviceRGB()
            : CGColorSpaceCreateDeviceGray()
        let bitmapInfo: CGBitmapInfo = (samplesPerPixel == 4)
            ? CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue)
            : CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue)

        guard let provider = CGDataProvider(data: rawData as CFData),
              let rawImage = CGImage(
                  width: width,
                  height: effectiveHeight,
                  bitsPerComponent: bitsPerSample,
                  bitsPerPixel: bitsPerPixel,
                  bytesPerRow: bytesPerRow,
                  space: colorSpace,
                  bitmapInfo: bitmapInfo,
                  provider: provider,
                  decode: nil,
                  shouldInterpolate: true,
                  intent: .defaultIntent
              ) else {
            return nil
        }
        return upsideDown ? Self.rotate180(rawImage) : rawImage
    }

    private static func rotate180(_ image: CGImage) -> CGImage {
        let w = image.width
        let h = image.height
        let cs = image.colorSpace ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return image
        }
        ctx.translateBy(x: CGFloat(w), y: CGFloat(h))
        ctx.rotate(by: .pi)
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage() ?? image
    }

    public static func sanitizeCapabilityValueForJSON(_ obj: Any) -> Any {
        if obj is NSNull { return NSNull() }
        if let str = obj as? String { return str }
        if let num = obj as? NSNumber {
            let d = num.doubleValue
            if d.isNaN || d.isInfinite { return 0 }
            return num
        }
        if let idxSet = obj as? IndexSet {
            // Avoid OOM/SIGSEGV on huge range sets like `bufferSize` (`4096...67108864`).
            let ranges = Array(idxSet.rangeView)
            let totalCount = ranges.reduce(0) { acc, r in
                acc &+ min(1000, r.count)
            }
            if totalCount <= 64 {
                return Array(idxSet)
            }
            return ranges.map { range -> [String: Int] in
                ["min": range.lowerBound, "max": range.upperBound - 1]
            }
        }
        if let arr = obj as? [Any] { return arr.map { sanitizeCapabilityValueForJSON($0) } }
        if let dict = obj as? [String: Any] {
            var out: [String: Any] = [:]
            for (k, v) in dict { out[k] = sanitizeCapabilityValueForJSON(v) }
            return out
        }
        if let val = obj as? NSValue {
            return val.description
        }
        if let data = obj as? Data {
            return "Data(\(data.count) bytes)"
        }
        return String(describing: obj)
    }

    private func sanitizeJSON(_ obj: Any) -> Any {
        Self.sanitizeCapabilityValueForJSON(obj)
    }
}
