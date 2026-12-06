import Foundation

/// Identifies which low-level scanner driver transport/protocol backend serves a `ScannerDriverSession`.
public enum ScannerDriverBackendKind: String, Codable, Sendable, Hashable {
    case nativeESCI2
    case esclAirScan
    case legacyEpsonFramework
}

/// Unified hardware driver session protocol shared across Native ESC/I-2 (USB / TCP 1865),
/// AirScan eSCL (HTTP/HTTPS), and optional legacy Epson `Scanner.framework` backends.
public protocol ScannerDriverSession: AnyObject {
    var target: ScannerConnectionTarget { get }
    var backendKind: ScannerDriverBackendKind { get }
    var isSessionOpenAndCaptured: Bool { get }
    var isVerifiedScannerIdentity: Bool { get }

    func open(capture: Bool) throws
    func close()
    func queryCapabilities() -> ScannerCapabilities
    func readHealthSnapshot() -> ScannerHealthSnapshot
    func performCapture(
        spec: HardwareCaptureSpec,
        onRawPagePacket: @escaping (RawScannedPagePacket) -> Void,
        onTransferCompleted: (() -> Void)?
    ) throws
    func performMaintenance(cleaning: Bool, calibration: Bool) throws
}

extension NativeESCI2Session: ScannerDriverSession {
    public var backendKind: ScannerDriverBackendKind { .nativeESCI2 }

    public func performCapture(
        spec: HardwareCaptureSpec,
        onRawPagePacket: @escaping (RawScannedPagePacket) -> Void,
        onTransferCompleted: (() -> Void)?
    ) throws {
        let prevCallback = self.onRawPagePacket
        self.onRawPagePacket = onRawPagePacket
        defer { self.onRawPagePacket = prevCallback }
        _ = try performScan(
            parameters: spec.toScanParameters(pipelineMode: spec.skipHardwareEnhancement ? .macDirectISP : .scannerHardware),
            onTransferCompleted: onTransferCompleted
        )
    }

    public func performMaintenance(cleaning: Bool, calibration: Bool) throws {
        if cleaning { try runHardwareCleaning() }
        if calibration { try runHardwareCalibration() }
    }
}

extension ESCI2Session: ScannerDriverSession {
    public var backendKind: ScannerDriverBackendKind {
        isUsingNativeBackend ? .nativeESCI2 : .legacyEpsonFramework
    }

    public var isVerifiedScannerIdentity: Bool {
        isVerifiedDS785WScanner
    }

    public func queryCapabilities() -> ScannerCapabilities {
        if let nativeCaps = nativeCapabilitiesSnapshot() {
            return nativeCaps
        }
        let snap = readHealthSnapshot()
        return ScannerCapabilities(
            productName: snap.productName,
            firmwareVersion: snap.firmwareVersion,
            serialNumber: snap.serialNumber,
            supportedUnits: [.adf],
            opticalResolutions: DS785WConstants.opticalResolutions,
            maxADFWidthInches: 8.50,
            maxADFHeightInches: 15.50,
            supportsDuplex: true,
            supportsHardwareJPEG: true,
            supportsUltrasonicDoubleFeed: true,
            supportsPushScan: true,
            isVerifiedHardwareIdentity: isVerifiedScannerIdentity
        )
    }

    public func performCapture(
        spec: HardwareCaptureSpec,
        onRawPagePacket: @escaping (RawScannedPagePacket) -> Void,
        onTransferCompleted: (() -> Void)?
    ) throws {
        let prevCallback = self.onRawPagePacket
        self.onRawPagePacket = onRawPagePacket
        defer { self.onRawPagePacket = prevCallback }
        _ = try performScan(
            parameters: spec.toScanParameters(pipelineMode: spec.skipHardwareEnhancement ? .macDirectISP : .scannerHardware),
            onTransferCompleted: onTransferCompleted
        )
    }

    public func performMaintenance(cleaning: Bool, calibration: Bool) throws {
        if cleaning { try runHardwareCleaning() }
        if calibration { try runHardwareCalibration() }
    }
}

/// Streaming AirScan (`eSCL`) implementation of `ScannerDriverSession` so network driverless scans
/// feed the exact same `AsyncThrowingStream<RawScannedPagePacket, Error>` pipeline as ESC/I-2 without
/// buffering full page batches in RAM.
public final class ESCLDriverSession: ScannerDriverSession, @unchecked Sendable {
    public let target: ScannerConnectionTarget
    public let client: ESCLClient
    public var backendKind: ScannerDriverBackendKind { .esclAirScan }
    public private(set) var isSessionOpenAndCaptured: Bool = false
    /// AirScan eSCL lacks ESC/I-2 `INFO #PRD` mutual framing verification; never trusted for inbound Push Scan triggers.
    public var isVerifiedScannerIdentity: Bool { false }

    public init(host: String, port: UInt16 = 80, useHTTPS: Bool = false, name: String = DS785WConstants.modelName) {
        self.target = .network(host: host, esciPort: DS785WConstants.esciNetworkPort, esclPort: port, name: name)
        self.client = ESCLClient(host: host, port: port, useHTTPS: useHTTPS)
    }

    public func open(capture: Bool) throws {
        isSessionOpenAndCaptured = true
    }

    public func close() {
        isSessionOpenAndCaptured = false
    }

    public func queryCapabilities() -> ScannerCapabilities {
        ScannerCapabilities(
            productName: target.displayName,
            supportedUnits: [.adf, .flatbed],
            opticalResolutions: [150, 200, 300, 600],
            supportsDuplex: true,
            supportsHardwareJPEG: true,
            supportsUltrasonicDoubleFeed: false,
            supportsPushScan: false,
            isVerifiedHardwareIdentity: false
        )
    }

    public func readHealthSnapshot() -> ScannerHealthSnapshot {
        ScannerHealthSnapshot(productName: target.displayName)
    }

    public func performCapture(
        spec: HardwareCaptureSpec,
        onRawPagePacket: @escaping (RawScannedPagePacket) -> Void,
        onTransferCompleted: (() -> Void)?
    ) throws {
        throw DS785WBridgeError.scanFailed(message: "ESCLDriverSession은 비동기 streamCapture(spec:...)를 사용하세요.")
    }

    /// Streams each scanned page from `/eSCL/ScanJobs/.../NextDocument` directly into `onRawPagePacket` as it arrives.
    public func streamCapture(
        spec: HardwareCaptureSpec,
        onRawPagePacket: @escaping (RawScannedPagePacket) -> Void,
        onTransferCompleted: (() -> Void)? = nil
    ) async throws -> Int {
        let count = try await client.streamDriverlessPackets(spec: spec, onRawPagePacket: onRawPagePacket)
        onTransferCompleted?()
        return count
    }

    public func performMaintenance(cleaning: Bool, calibration: Bool) throws {
        throw DS785WBridgeError.scanFailed(message: "eSCL(AirScan) 프로토콜은 하드웨어 클리닝·캘리브레이션을 지원하지 않습니다.")
    }
}
