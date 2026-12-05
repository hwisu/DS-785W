import Foundation
import AppKit

/// High-level facade coordinating discovery, exclusive `ESCI2Session`, `ESCLClient` fallback,
/// `VisionProPipeline` post-processing/Korean OCR, AFM paper-watch, and Push Scan button routing.
public final class DS785WController: @unchecked Sendable {
    public static let shared = DS785WController()

    public let store: ScanPresetStore
    public let pipeline = VisionProPipeline()

    private var watchTimer: DispatchSourceTimer?
    private var lastPaperLoadedState = false
    private var isBusyScanning = false
    private let stateLock = NSLock()
    /// Dedicated non-cooperative GCD queue for blocking Objective-C `ESCI2Scanner` I/O so Swift Concurrency
    /// worker threads remain 100% free to run parallel Metal ISP & Apple Vision OCR while paper is feeding.
    private let hardwareScanQueue = DispatchQueue(label: "com.local.ds785w.hardware-scan", qos: .userInitiated)
    private var warmSession: ESCI2Session?
    private var warmTarget: ScannerConnectionTarget?
    private var warmIdleTimer: DispatchWorkItem?

    public var onLogMessage: ((String) -> Void)?
    /// Live progress for every scan (app button, push button, or auto-scan). Called from background threads.
    public var onScanProgress: ((ScanProgress) -> Void)?
    public var onPaperDetectedStateChange: ((Bool) -> Void)?
    public var onPushButtonTriggered: ((Int, ScanPreset) -> Void)?

    public init(store: ScanPresetStore = .shared) {
        self.store = store
        registerPushScanNotificationObservers()
        registerAppLifecycleWarmSessionObservers()
    }

    // MARK: - Warm Hardware Session Management (0ms Cold-Start Delay While App Is Active)

    private func registerAppLifecycleWarmSessionObservers() {
        let nc = NotificationCenter.default
        nc.addObserver(
            forName: NSApplication.didResignActiveNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            // Release scanner as soon as user switches away so Epson Scan 2 / other apps never contend.
            self?.releaseWarmSessionIfIdle()
        }
        nc.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            self?.releaseWarmSessionIfIdle()
        }
    }

    public func prewarmSession(target: ScannerConnectionTarget) {
        guard target != .auto else { return }
        hardwareScanQueue.async { [weak self] in
            guard let self else { return }
            let busy = self.stateLock.withLock { self.isBusyScanning }
            guard !busy else { return }
            if let existing = self.warmSession, self.warmTarget == target, existing.isSessionOpenAndCaptured {
                self.scheduleWarmIdleExpiryOnQueue()
                return
            }
            _ = try? self.acquireOrOpenWarmSessionOnQueue(for: target)
        }
    }

    public func releaseWarmSessionIfIdle() {
        hardwareScanQueue.async { [weak self] in
            guard let self else { return }
            let busy = self.stateLock.withLock { self.isBusyScanning }
            guard !busy else { return }
            self.closeWarmSessionOnQueue()
        }
    }

    private func acquireOrOpenWarmSessionOnQueue(for candidate: ScannerConnectionTarget) throws -> (session: ESCI2Session, reusedWarm: Bool) {
        if let existing = warmSession, warmTarget == candidate, existing.isSessionOpenAndCaptured {
            scheduleWarmIdleExpiryOnQueue()
            return (existing, true)
        }
        closeWarmSessionOnQueue()
        ScannerMonitorCoordinator.acquireMonitorLease(for: candidate)
        do {
            let session = try ESCI2Session(target: candidate)
            try session.open(capture: true)
            warmSession = session
            warmTarget = candidate
            scheduleWarmIdleExpiryOnQueue()
            return (session, false)
        } catch {
            ScannerMonitorCoordinator.releaseMonitorLease(for: candidate)
            throw error
        }
    }

    private func scheduleWarmIdleExpiryOnQueue(seconds: Double = 90.0) {
        warmIdleTimer?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            let busy = self.stateLock.withLock { self.isBusyScanning }
            if !busy {
                self.closeWarmSessionOnQueue()
            }
        }
        warmIdleTimer = item
        hardwareScanQueue.asyncAfter(deadline: .now() + seconds, execute: item)
    }

    private func closeWarmSessionOnQueue() {
        warmIdleTimer?.cancel()
        warmIdleTimer = nil
        if let session = warmSession {
            session.onRawPagePacket = nil
            session.onPageScanned = nil
            session.close()
            warmSession = nil
        }
        if let target = warmTarget {
            ScannerMonitorCoordinator.releaseMonitorLease(for: target)
            warmTarget = nil
        }
    }

    // MARK: - Target Resolution & Multi-Transport Fallback

    private static func appendUniqueTarget(_ target: ScannerConnectionTarget, into list: inout [ScannerConnectionTarget]) {
        switch target {
        case .auto:
            return
        case let .usb(loc, _):
            if list.contains(where: {
                if case let .usb(existingLoc, _) = $0 { return existingLoc == loc }
                return false
            }) {
                return
            }
            list.append(target)
        case let .network(host, esciPort, esclPort, name):
            let clean = HybridDiscovery.sanitizeHost(host)
            guard !clean.isEmpty else { return }
            let lower = clean.lowercased()
            if list.contains(where: {
                if case let .network(existingHost, _, _, _) = $0 {
                    return HybridDiscovery.sanitizeHost(existingHost).lowercased() == lower
                }
                return false
            }) {
                return
            }
            list.append(.network(host: clean, esciPort: esciPort, esclPort: esclPort, name: name))
        case .virtualScanner:
            if !list.contains(target) {
                list.append(target)
            }
        }
    }

    public func candidateTargets(override: ScannerConnectionTarget? = nil) async throws -> [ScannerConnectionTarget] {
        if let override, override != .auto {
            return [override]
        }
        let cfg = store.load()
        let knownIP = HybridDiscovery.sanitizeHost(cfg.preferredScannerIP)

        switch cfg.resolvedConnectionMode {
        case .usb:
            let usbs = HybridDiscovery.discoverUSB()
            guard !usbs.isEmpty else {
                throw DS785WBridgeError.usbScannerNotFound
            }
            return usbs

        case .wifi:
            var list: [ScannerConnectionTarget] = []
            if case .network = cfg.preferredConnection {
                Self.appendUniqueTarget(cfg.preferredConnection, into: &list)
            }
            if !knownIP.isEmpty {
                Self.appendUniqueTarget(
                    .network(host: knownIP, esciPort: DS785WConstants.esciNetworkPort, esclPort: 80),
                    into: &list
                )
            }
            let wifiTargets = await HybridDiscovery.discoverWiFi(
                timeoutSeconds: list.isEmpty ? 2.0 : 1.0,
                knownHost: knownIP.isEmpty ? nil : knownIP
            )
            for target in wifiTargets {
                Self.appendUniqueTarget(target, into: &list)
            }
            guard !list.isEmpty else {
                throw DS785WBridgeError.wifiScannerNotFound
            }
            return list

        case .auto:
            var list: [ScannerConnectionTarget] = []
            if cfg.preferredConnection != .auto {
                Self.appendUniqueTarget(cfg.preferredConnection, into: &list)
            }
            for usb in HybridDiscovery.discoverUSB() {
                Self.appendUniqueTarget(usb, into: &list)
            }
            if !knownIP.isEmpty {
                Self.appendUniqueTarget(
                    .network(host: knownIP, esciPort: DS785WConstants.esciNetworkPort, esclPort: 80),
                    into: &list
                )
            }
            for regHost in HybridDiscovery.registeredEpsonScan2Hosts() {
                Self.appendUniqueTarget(
                    .network(host: regHost, esciPort: DS785WConstants.esciNetworkPort, esclPort: 80),
                    into: &list
                )
            }
            if list.isEmpty {
                let wifiTargets = await HybridDiscovery.discoverWiFi(
                    timeoutSeconds: 2.0,
                    knownHost: knownIP.isEmpty ? nil : knownIP
                )
                for target in wifiTargets {
                    Self.appendUniqueTarget(target, into: &list)
                }
            }
            guard !list.isEmpty else {
                throw DS785WBridgeError.noScannerFound
            }
            return list
        }
    }

    public func resolveTarget(override: ScannerConnectionTarget? = nil) async throws -> ScannerConnectionTarget {
        try await candidateTargets(override: override)[0]
    }

    private static func isRetryableTransportError(_ error: Error) -> Bool {
        switch error {
        case DS785WBridgeError.interfaceOpenFailed:
            return true
        case let DS785WBridgeError.scannerOpenFailed(code):
            return [101, 202, 203, 300, 304].contains(code)
        case let DS785WBridgeError.scannerCaptureFailed(code):
            return [101, 202, 203, 300, 304].contains(code)
        default:
            return false
        }
    }

    private func withSessionFallback<T>(
        override: ScannerConnectionTarget? = nil,
        onTargetSelected: ((ScannerConnectionTarget) -> Void)? = nil,
        _ operation: @escaping (ScannerConnectionTarget) throws -> T
    ) async throws -> (ScannerConnectionTarget, T) {
        var candidates = try await candidateTargets(override: override)
        let allowDynamicWiFiFallback = (override == nil || override == .auto) && store.load().resolvedConnectionMode == .auto
        var didDiscoverDynamicWiFi = false
        var idx = 0
        var lastError: Error?

        while idx < candidates.count {
            let candidate = candidates[idx]
            do {
                onTargetSelected?(candidate)
                let value: T = try await withCheckedThrowingContinuation { cont in
                    hardwareScanQueue.async { [weak self] in
                        self?.closeWarmSessionOnQueue()
                        do {
                            let res = try ScannerMonitorCoordinator.withExclusiveSession(for: candidate) {
                                try operation(candidate)
                            }
                            cont.resume(returning: res)
                        } catch {
                            cont.resume(throwing: error)
                        }
                    }
                }
                return (candidate, value)
            } catch {
                lastError = error
                let canRetry = Self.isRetryableTransportError(error)
                if canRetry,
                   idx + 1 == candidates.count,
                   allowDynamicWiFiFallback,
                   !didDiscoverDynamicWiFi,
                   !candidates.contains(where: \.isNetwork) {
                    didDiscoverDynamicWiFi = true
                    let discovered = await HybridDiscovery.discoverWiFi(timeoutSeconds: 1.8, knownHost: nil)
                    for net in discovered {
                        Self.appendUniqueTarget(net, into: &candidates)
                    }
                }
                if canRetry, idx + 1 < candidates.count {
                    let next = candidates[idx + 1]
                    onLogMessage?("통신 포트 경합/지연 (\(candidate.displayName)) -> 대체 경로 전환: \(next.displayName)")
                    idx += 1
                    continue
                }
                throw error
            }
        }
        throw lastError ?? DS785WBridgeError.noScannerFound
    }

    // MARK: - Health, Capabilities & Hardware Tuning

    public func fetchHealthSnapshot(target: ScannerConnectionTarget? = nil) async throws -> (ScannerConnectionTarget, ScannerHealthSnapshot) {
        try await withSessionFallback(override: target) { activeTarget in
            let session = try ESCI2Session(target: activeTarget)
            try session.open(capture: false)
            defer { session.close() }
            return session.readHealthSnapshot()
        }
    }

    public func dumpAllCapabilities(target: ScannerConnectionTarget? = nil) async throws -> [String: Any] {
        let (_, caps) = try await withSessionFallback(override: target) { activeTarget in
            let session = try ESCI2Session(target: activeTarget)
            try session.open(capture: false)
            defer { session.close() }
            return session.dumpAllCapabilitiesJSON()
        }
        return caps
    }

    public func readRegister(key: String, target: ScannerConnectionTarget? = nil) async throws -> (value: Any?, defaultValue: Any?, available: Any?) {
        let (_, result) = try await withSessionFallback(override: target) { activeTarget in
            let session = try ESCI2Session(target: activeTarget)
            try session.open(capture: false)
            defer { session.close() }
            return (
                session.readValue(forKey: key),
                session.defaultValue(forKey: key),
                session.availableValues(forKey: key)
            )
        }
        return result
    }

    public func writeRegister(key: String, intValue: Int, maintenance: Bool = false, target: ScannerConnectionTarget? = nil) async throws {
        _ = try await withSessionFallback(override: target) { activeTarget in
            let session = try ESCI2Session(target: activeTarget)
            try session.open(capture: true)
            defer { session.close() }
            session.writeValue(NSNumber(value: intValue), forKey: key, commitMaintenance: maintenance)
        }
    }

    public func applyMechanicalOffsets(
        topFront: Int,
        topBack: Int,
        driveFront: Int,
        driveBack: Int,
        target: ScannerConnectionTarget? = nil
    ) async throws {
        _ = try await withSessionFallback(override: target) { activeTarget in
            let session = try ESCI2Session(target: activeTarget)
            try session.open(capture: true)
            defer { session.close() }
            session.writeValue(NSNumber(value: topFront), forKey: ESCI2Key.documentTopCorrectionFront, commitMaintenance: true)
            session.writeValue(NSNumber(value: topBack), forKey: ESCI2Key.documentTopCorrectionBack, commitMaintenance: true)
            session.writeValue(NSNumber(value: driveFront), forKey: ESCI2Key.documentDriveCorrectionFront, commitMaintenance: true)
            session.writeValue(NSNumber(value: driveBack), forKey: ESCI2Key.documentDriveCorrectionBack, commitMaintenance: true)
        }
    }

    public func applyPowerSettings(
        sleepMinutes: Int,
        powerOffMinutes: Int,
        directPowerOn: Bool,
        glassSensitivity: Int,
        target: ScannerConnectionTarget? = nil
    ) async throws {
        _ = try await withSessionFallback(override: target) { activeTarget in
            let session = try ESCI2Session(target: activeTarget)
            try session.open(capture: true)
            defer { session.close() }
            session.writeValue(NSNumber(value: sleepMinutes), forKey: ESCI2Key.powerSaveTime, commitMaintenance: true)
            session.writeValue(NSNumber(value: powerOffMinutes), forKey: ESCI2Key.powerOffTime, commitMaintenance: true)
            session.writeValue(NSNumber(value: directPowerOn ? 1 : 0), forKey: ESCI2Key.directPowerOn, commitMaintenance: true)
            session.writeValue(NSNumber(value: glassSensitivity), forKey: ESCI2Key.sensorGlassDirtSensitivity, commitMaintenance: true)
        }
    }

    public func performMaintenance(cleaning: Bool, calibration: Bool, target: ScannerConnectionTarget? = nil) async throws {
        _ = try await withSessionFallback(override: target) { activeTarget in
            let session = try ESCI2Session(target: activeTarget)
            try session.open(capture: true)
            defer { session.close() }
            if cleaning { try session.runHardwareCleaning() }
            if calibration { try session.runHardwareCalibration() }
        }
    }

    // MARK: - Full Scan + PostProcessing + Korean Vision OCR Execution

    public func executePreset(
        _ requestedPreset: ScanPreset,
        targetOverride: ScannerConnectionTarget? = nil,
        preferESCLDriverless: Bool = false,
        onStatus: ((String) -> Void)? = nil
    ) async throws -> PipelineOutputSummary {
        // Translate user-facing image options into scanner registers + pipeline settings
        let preset = requestedPreset.resolvedForExecution()
        let alreadyBusy = stateLock.withLock { () -> Bool in
            if isBusyScanning { return true }
            isBusyScanning = true
            return false
        }
        if alreadyBusy {
            throw DS785WBridgeError.scanFailed(message: "이미 진행 중인 스캔 작업이 있습니다.")
        }
        defer {
            stateLock.withLock { isBusyScanning = false }
        }

        let tracker = ScanProgressTracker(onChange: onScanProgress)
        tracker.update { $0 = ScanProgress(phase: .connecting) }

        let summary: PipelineOutputSummary
        do {
            summary = try await runPresetScan(
                preset,
                targetOverride: targetOverride,
                preferESCLDriverless: preferESCLDriverless,
                tracker: tracker,
                onStatus: onStatus
            )
        } catch {
            tracker.update { $0.phase = .failed }
            throw error
        }
        tracker.update {
            $0.phase = .done
            $0.outputPath = summary.primaryOutputPath
        }

        store.appendHistory(
            ScanHistoryEntry(
                presetName: preset.name,
                pageCount: summary.keptPageCount,
                outputPath: summary.primaryOutputPath,
                recognizedTitle: summary.extractedTitle
            )
        )

        if preset.outputRule.openInFinderAfterSave, let firstURL = summary.savedURLs.first {
            DispatchQueue.main.async {
                NSWorkspace.shared.activateFileViewerSelecting([firstURL])
            }
        }

        onStatus?("완료: \(summary.keptPageCount)페이지 저장됨 -> \((summary.primaryOutputPath as NSString).lastPathComponent)")
        return summary
    }

    private func runPresetScan(
        _ preset: ScanPreset,
        targetOverride: ScannerConnectionTarget?,
        preferESCLDriverless: Bool,
        tracker: ScanProgressTracker,
        onStatus: ((String) -> Void)?
    ) async throws -> PipelineOutputSummary {
        let summary: PipelineOutputSummary
        if preferESCLDriverless {
            let resolved = try await resolveTarget(override: targetOverride)
            if case let .network(host, _, esclPort, _) = resolved {
                onStatus?("스캐너 연결됨: \(resolved.displayName)")
                onStatus?("eSCL 드라이버리스 스트림으로 고속 스캔 중...")
                tracker.update { $0.phase = .feeding }
                let client = ESCLClient(host: host, port: esclPort ?? 80, useHTTPS: esclPort == 443)
                let scannedPages = try await client.performDriverlessScan(parameters: preset.scanParameters)
                guard !scannedPages.isEmpty else {
                    throw DS785WBridgeError.scanFailed(message: "수신된 페이지가 없습니다. 급지대(ADF)에 용지를 넣어주세요.")
                }
                tracker.update {
                    $0.receivedSides = scannedPages.count
                    $0.phase = .finishing
                }
                summary = try pipeline.processAndSave(
                    pages: scannedPages,
                    presetName: preset.name,
                    scanParameters: preset.scanParameters,
                    options: preset.postProcessing,
                    routing: preset.outputRule,
                    onProgress: onStatus,
                    onPageEvent: { tracker.handle($0) }
                )
            } else {
                summary = try await streamESCI2ScanAndProcess(
                    preset: preset,
                    targetOverride: targetOverride,
                    tracker: tracker,
                    onStatus: onStatus
                )
            }
        } else {
            summary = try await streamESCI2ScanAndProcess(
                preset: preset,
                targetOverride: targetOverride,
                tracker: tracker,
                onStatus: onStatus
            )
        }
        return summary
    }

    /// Producer-consumer streaming scan: runs blocking `ESCI2Scanner` I/O on `hardwareScanQueue` and pushes raw page
    /// packets in `<1ms` into an `AsyncThrowingStream` so Metal ISP + single-pass Vision OCR run concurrently while sheets feed.
    private func streamESCI2ScanAndProcess(
        preset: ScanPreset,
        targetOverride: ScannerConnectionTarget?,
        tracker: ScanProgressTracker,
        onStatus: ((String) -> Void)?
    ) async throws -> PipelineOutputSummary {
        var initialCandidates = try await candidateTargets(override: targetOverride)
        let allowDynamicWiFiFallback = (targetOverride == nil || targetOverride == .auto)
            && store.load().resolvedConnectionMode == .auto
        if allowDynamicWiFiFallback && !initialCandidates.contains(where: \.isNetwork) {
            for host in HybridDiscovery.registeredEpsonScan2Hosts() {
                Self.appendUniqueTarget(
                    .network(host: host, esciPort: DS785WConstants.esciNetworkPort, esclPort: 80),
                    into: &initialCandidates
                )
            }
        }
        let candidates = initialCandidates

        let (packetStream, continuation) = AsyncThrowingStream<RawScannedPagePacket, Error>.makeStream()

        // Connect watchdog: Epson's blocking `open` (or a prewarm still holding `hardwareScanQueue`) can stall when
        // the scanner is asleep, held by another host, or unreachable. Fail visibly instead of "연결 중" forever,
        // and make sure a late successful open never starts feeding paper after the UI gave up.
        let watchdog = ConnectWatchdog()
        let connectTimeout = Self.connectTimeoutSeconds
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + connectTimeout) { [weak self] in
            guard watchdog.timeOutIfNotStarted() else { return }
            self?.onLogMessage?("스캐너 연결 시간 초과 (\(Int(connectTimeout))초)")
            continuation.finish(throwing: DS785WBridgeError.scanFailed(
                message: "스캐너가 \(Int(connectTimeout))초 동안 응답하지 않습니다. 스캐너 전원·절전 상태와 USB/Wi-Fi 연결을 확인하고, 다른 프로그램이 스캐너를 사용 중이면 종료한 뒤 다시 시도하세요."
            ))
        }

        hardwareScanQueue.async { [weak self] in
            guard let self else {
                continuation.finish(throwing: DS785WBridgeError.noScannerFound)
                return
            }
            guard !watchdog.isTimedOut else { return }
            var idx = 0
            var lastError: Error?

            while idx < candidates.count {
                let candidate = candidates[idx]
                var didYieldAnyPacket = false
                var didFinishStream = false
                var usedWarmSession = false
                do {
                    let acquired = try self.acquireOrOpenWarmSessionOnQueue(for: candidate)
                    let session = acquired.session
                    usedWarmSession = acquired.reusedWarm
                    guard watchdog.markStarted() else {
                        // UI already reported a timeout: release the device and never feed paper.
                        self.closeWarmSessionOnQueue()
                        return
                    }
                    onStatus?("스캔 진행 중: \(candidate.displayName) (\(preset.scanParameters.dpi)dpi, \(preset.scanParameters.duplex ? "양면" : "단면"))...")

                    session.onRawPagePacket = { packet in
                        didYieldAnyPacket = true
                        tracker.sideReceived()
                        onStatus?("원고 수신: \(packet.pageIndex)면 (\(packet.surface == .front ? "앞면" : "뒷면"))")
                        continuation.yield(packet)
                    }
                    defer {
                        session.onRawPagePacket = nil
                    }

                    _ = try session.performScan(
                        parameters: preset.scanParameters,
                        onTransferCompleted: {
                            // Finish stream BEFORE `stopJobInMode:` so the final PDF completes & opens immediately!
                            didFinishStream = true
                            tracker.update { if $0.phase == .feeding || $0.phase == .connecting { $0.phase = .finishing } }
                            continuation.finish()
                        }
                    )
                    self.scheduleWarmIdleExpiryOnQueue()
                    if !didFinishStream {
                        continuation.finish()
                    }
                    return
                } catch {
                    lastError = error
                    self.closeWarmSessionOnQueue()
                    if watchdog.isTimedOut { return }
                    if usedWarmSession && !didYieldAnyPacket && !didFinishStream {
                        // Stale warm session (e.g. scanner woke from sleep) -> retry fresh on same candidate immediately!
                        continue
                    }
                    if !didYieldAnyPacket && !didFinishStream,
                       Self.isRetryableTransportError(error),
                       idx + 1 < candidates.count {
                        let next = candidates[idx + 1]
                        self.onLogMessage?("통신 포트 경합/지연 (\(candidate.displayName)) -> 대체 경로 전환: \(next.displayName)")
                        idx += 1
                        continue
                    }
                    if !didFinishStream {
                        watchdog.markFinished()
                        continuation.finish(throwing: error)
                    }
                    return
                }
            }

            watchdog.markFinished()
            continuation.finish(throwing: lastError ?? DS785WBridgeError.noScannerFound)
        }

        do {
            return try await pipeline.processStreamAndSave(
                packetStream: packetStream,
                presetName: preset.name,
                scanParameters: preset.scanParameters,
                options: preset.postProcessing,
                routing: preset.outputRule,
                onProgress: onStatus,
                onPageEvent: { tracker.handle($0) }
            )
        } catch let esciError {
            // If ESC/I-2 TCP 1865 could not connect on a Wi-Fi target, automatically fall back to standard eSCL (AirScan).
            if Self.isRetryableTransportError(esciError),
               let netCandidate = candidates.first(where: { $0.isNetwork }),
               case let .network(host, _, esclPort, _) = netCandidate {
                let port: UInt16 = esclPort ?? 80
                if await HybridDiscovery.isTCPPortOpen(host: host, port: port, timeout: 1.5) {
                    onLogMessage?("ESC/I-2 포트 연결 실패 -> 표준 eSCL(AirScan) 자동 전환 (\(host):\(port))")
                    onStatus?("표준 eSCL(AirScan) 방식으로 스캔 중...")
                    tracker.update { $0.phase = .feeding }
                    let client = ESCLClient(host: host, port: port, useHTTPS: port == 443)
                    let scannedPages = try await client.performDriverlessScan(parameters: preset.scanParameters)
                    guard !scannedPages.isEmpty else {
                        throw DS785WBridgeError.scanFailed(message: "수신된 페이지가 없습니다. 급지대(ADF)에 용지를 넣어주세요.")
                    }
                    tracker.update {
                        $0.receivedSides = scannedPages.count
                        $0.phase = .finishing
                    }
                    return try pipeline.processAndSave(
                        pages: scannedPages,
                        presetName: preset.name,
                        scanParameters: preset.scanParameters,
                        options: preset.postProcessing,
                        routing: preset.outputRule,
                        onProgress: onStatus,
                        onPageEvent: { tracker.handle($0) }
                    )
                }
            }
            throw esciError
        }
    }

    // MARK: - Zero-Lock Paper Loaded Watcher (AFM over eSCL / ESC/I-2) & Push Scan Router

    /// Upper bound for reaching an open scanner session (covers Wi-Fi wake-from-sleep, which can take ~15-20 s).
    public static let connectTimeoutSeconds: Double = 35.0

    /// Thread-safe one-shot state shared by the hardware queue and the connect timeout timer.
    final class ConnectWatchdog: @unchecked Sendable {
        private enum State { case pending, started, finished, timedOut }
        private let lock = NSLock()
        private var state = State.pending

        /// Idempotent: `true` once the session is open (also on stale-session retries), `false` if already timed out.
        func markStarted() -> Bool {
            lock.lock()
            defer { lock.unlock() }
            if state == .pending { state = .started }
            return state != .timedOut
        }

        func markFinished() {
            lock.lock()
            if state == .pending { state = .finished }
            lock.unlock()
        }

        /// Transitions to timed-out only if the session never opened and no result was delivered.
        func timeOutIfNotStarted() -> Bool {
            lock.lock()
            defer { lock.unlock() }
            guard state == .pending else { return false }
            state = .timedOut
            return true
        }

        var isTimedOut: Bool {
            lock.lock()
            defer { lock.unlock() }
            return state == .timedOut
        }
    }

    public func startPaperLoadedWatcher(
        hostOverride: String? = nil,
        intervalSeconds: Double = 2.5,
        autoTriggerScan: Bool = false
    ) {
        stopPaperLoadedWatcher()
        let timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
        timer.schedule(deadline: .now() + 0.5, repeating: max(1.0, intervalSeconds))
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            Task {
                await self.pollPaperLoadedOnce(hostOverride: hostOverride, autoTriggerScan: autoTriggerScan)
            }
        }
        watchTimer = timer
        timer.resume()
    }

    public func stopPaperLoadedWatcher() {
        watchTimer?.cancel()
        watchTimer = nil
    }

    private func pollPaperLoadedOnce(hostOverride: String?, autoTriggerScan: Bool) async {
        let busy = stateLock.withLock { isBusyScanning }
        guard !busy else { return }

        let cfg = store.load()
        let mode = cfg.resolvedConnectionMode

        var loadedResult: Bool?
        var isIdle = true
        var scanTarget: ScannerConnectionTarget?

        // 1. Try Wi-Fi eSCL zero-lock status first when in Wi-Fi mode (or Auto mode with a configured host)
        if mode != .usb {
            let host: String? = {
                if let hostOverride, !hostOverride.isEmpty { return HybridDiscovery.sanitizeHost(hostOverride) }
                let cleanPref = HybridDiscovery.sanitizeHost(cfg.preferredScannerIP)
                if !cleanPref.isEmpty { return cleanPref }
                if case let .network(h, _, _, _) = cfg.preferredConnection { return h }
                return HybridDiscovery.registeredEpsonScan2Hosts().first
            }()
            if let host, !host.isEmpty {
                let client = ESCLClient(host: host, port: 80, useHTTPS: false)
                if let status = try? await client.fetchStatus() {
                    loadedResult = status.isPaperLoaded
                    isIdle = status.isIdle
                    if mode == .wifi {
                        scanTarget = .network(host: host, esciPort: DS785WConstants.esciNetworkPort, esclPort: 80)
                    }
                }
            }
        }

        // 2. USB Inquiry/Warm STAT poll (works natively with zero Epson software when USB DS-785W is attached)
        if loadedResult == nil, mode != .wifi, let usbTarget = HybridDiscovery.discoverUSB().first {
            let usbLoaded: Bool? = await withCheckedContinuation { cont in
                hardwareScanQueue.async { [weak self] in
                    guard let self else { cont.resume(returning: nil); return }
                    let currentlyBusy = self.stateLock.withLock { self.isBusyScanning }
                    guard !currentlyBusy else { cont.resume(returning: nil); return }
                    if let warm = self.warmSession, self.warmTarget == usbTarget, warm.isSessionOpenAndCaptured {
                        cont.resume(returning: warm.pollDocumentLoaded())
                        return
                    }
                    let polled = ScannerMonitorCoordinator.withExclusiveSession(for: usbTarget) { () -> Bool? in
                        guard let session = try? ESCI2Session(target: usbTarget),
                              (try? session.open(capture: false)) != nil else { return nil }
                        defer { session.close() }
                        return session.pollDocumentLoaded()
                    }
                    cont.resume(returning: polled)
                }
            }
            if let usbLoaded {
                loadedResult = usbLoaded
                isIdle = true
                scanTarget = usbTarget
            }
        }

        guard let loaded = loadedResult else { return }
        let transitionedToLoaded = loaded && !lastPaperLoadedState
        lastPaperLoadedState = loaded

        DispatchQueue.main.async {
            self.onPaperDetectedStateChange?(loaded)
        }

        if transitionedToLoaded && autoTriggerScan && isIdle {
            let preset = cfg.presets.first(where: { $0.id == cfg.defaultPresetID }) ?? cfg.presets.first ?? ScanPreset.builtInDefaults[0]
            onLogMessage?("급지대 용지 감지됨 -> '\(preset.name)' 자동 스캔 시작")
            _ = try? await executePreset(
                preset,
                targetOverride: scanTarget,
                onStatus: { [weak self] msg in self?.onLogMessage?(msg) }
            )
        }
    }

    private func registerPushScanNotificationObservers() {
        let center = DistributedNotificationCenter.default()
        let candidateNames = [
            "com.epson.scannermonitor.pushButtonPressed",
            "com.epson.scan.buttonManager",
            "com.ds785w.studio.triggerButton"
        ]
        for name in candidateNames {
            center.addObserver(
                forName: Notification.Name(name),
                object: nil,
                queue: .main
            ) { [weak self] note in
                guard let self else { return }
                let buttonNum = (note.userInfo?["BUTTON_NUMBER"] as? Int)
                    ?? (note.userInfo?["buttonID"] as? Int)
                    ?? 1
                self.handlePushScanButton(buttonNum)
            }
        }
    }

    public func handlePushScanButton(_ buttonID: Int) {
        let cfg = store.load()
        guard cfg.listenPushScanButtons else { return }
        guard let preset = cfg.presets.first(where: { $0.assignedButtonID == buttonID })
                ?? (buttonID == 1 ? cfg.presets.first : nil) else {
            return
        }
        onPushButtonTriggered?(buttonID, preset)
        Task { [weak self] in
            guard let self else { return }
            _ = try? await self.executePreset(preset) { [weak self] msg in
                self?.onLogMessage?("[버튼 #\(buttonID)] \(msg)")
            }
        }
    }
}
