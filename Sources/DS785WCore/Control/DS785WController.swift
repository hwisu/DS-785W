import DocumentScanPipeline
import Foundation
import ScannerDriverKit

public typealias ScanWorkflowCoordinator = DS785WController

/// Headless workflow coordinator orchestrating discovery, `ScannerDriverSession` (ESC/I-2 & streaming eSCL),
/// `VisionProPipeline` post-processing/OCR, AFM paper-watch, Push Scan button routing, and pluggable output sinks.
/// Strictly free of `AppKit`; desktop apps inject UI hooks via `configureHostEnvironment(_:)`.
public final class DS785WController: @unchecked Sendable {
    public static let shared = DS785WController()

    public let store: ScanPresetStore
    public let pipeline = VisionProPipeline()

    private var watchTimer: DispatchSourceTimer?
    private var usbPushTimer: DispatchSourceTimer?
    private var wifiPushListener: NativePushScanListener?
    private var lastPaperLoadedState = false
    private var isBusyScanning = false
    private var isNativeUSBPushWatchEnabled = false
    private var isAutoPaperTriggerEnabled = false
    private var isExplicitPushScanAllowed = false
    private var usbPollInFlight = false
    private var lastUSBStatCheckTime: CFAbsoluteTime = 0
    private var lastUSBOpenFailureTime: CFAbsoluteTime = 0
    private var lastWiFiESCLPollTime: CFAbsoluteTime = 0
    private var lastAnnouncedWiFiHost: String?
    private var activeWorkingPreset: ScanPreset?
    private let stateLock = NSLock()
    /// Dedicated non-cooperative GCD queue for blocking Objective-C `ESCI2Scanner` I/O so Swift Concurrency
    /// worker threads remain 100% free to run parallel Metal ISP & Apple Vision OCR while paper is feeding.
    private let hardwareScanQueue = DispatchQueue(label: "com.local.ds785w.hardware-scan", qos: .userInitiated)
    private var warmSession: ESCI2Session?
    private var warmTarget: ScannerConnectionTarget?
    private var warmIdleTimer: DispatchWorkItem?
    private var notificationObservers: [(NotificationCenter, NSObjectProtocol)] = []
    private var hostHooks: HostEnvironmentHooks = .defaultHeadless
    private var outputSinks: [any ScanOutputSink] = []

    public var onLogMessage: ((String) -> Void)?
    /// Live progress for every scan (app button, push button, or auto-scan). Called from background threads.
    public var onScanProgress: ((ScanProgress) -> Void)?
    public var onPaperDetectedStateChange: ((Bool) -> Void)?
    public var onPushButtonTriggered: ((Int, ScanPreset) -> Void)?

    public init(store: ScanPresetStore = .shared, hostHooks: HostEnvironmentHooks = .defaultHeadless) {
        self.store = store
        self.hostHooks = hostHooks
        ScannerMonitorCoordinator.setRunningProcessIDsProvider(hostHooks.runningProcessIDsForBundleID)
        registerPushScanNotificationObservers()
    }

    /// Injects desktop/host hooks (e.g. `NSWorkspace` Finder reveal & `NSRunningApplication` lookup) from the App layer.
    public func configureHostEnvironment(_ hooks: HostEnvironmentHooks) {
        stateLock.withLock {
            hostHooks = hooks
        }
        ScannerMonitorCoordinator.setRunningProcessIDsProvider(hooks.runningProcessIDsForBundleID)
    }

    /// Registers a pluggable post-save output sink (e.g., webhook, cloud sync, custom notification).
    public func registerOutputSink(_ sink: any ScanOutputSink) {
        stateLock.withLock {
            outputSinks.removeAll { $0.id == sink.id }
            outputSinks.append(sink)
        }
    }

    public func registeredOutputSinkIDs() -> [String] {
        stateLock.withLock { outputSinks.map(\.id) }
    }

    /// Invoked by the App layer when the desktop app resigns active focus.
    public func notifyHostDidResignActive() {
        if !shouldKeepUSBWarmInBackground() {
            releaseWarmSessionIfIdle()
        }
    }

    /// Invoked by the App layer when the desktop app is about to terminate.
    public func notifyHostWillTerminate() {
        stopNativePushScanServices()
        releaseWarmSessionIfIdle()
    }

    deinit {
        let observers = stateLock.withLock { () -> [(NotificationCenter, NSObjectProtocol)] in
            let list = notificationObservers
            notificationObservers.removeAll()
            return list
        }
        for (center, token) in observers {
            center.removeObserver(token)
        }
        stopPaperLoadedWatcher()
        stopNativePushScanServices()
    }

    /// Updates the live working preset from the Studio UI so Push Scan & Auto-Paper Scan
    /// immediately inherit the exact active/last-used mode (`300 dpi` / `600 dpi`) and options.
    public func setActiveWorkingPreset(_ preset: ScanPreset?) {
        stateLock.withLock {
            activeWorkingPreset = preset
        }
    }

    /// Resolves which `ScanPreset` should execute for Push Scan or Auto-Paper triggers:
    /// 1. Explicit user-assigned `assignedButtonID` match (when a user intentionally bound a button number),
    /// 2. Live UI `activeWorkingPreset` (exact active / last-used settings in the Studio app),
    /// 3. Persisted `defaultPresetID` in `config.json`, falling back to the first preset.
    public func resolveActivePresetForAutomation(
        explicitButtonID: Int? = nil,
        storeOverride: ScanPresetStore? = nil
    ) -> ScanPreset? {
        let cfg = (storeOverride ?? store).load()
        if let btn = explicitButtonID,
           let explicitMatch = cfg.presets.first(where: { $0.assignedButtonID == btn }) {
            return explicitMatch
        }
        if storeOverride == nil, let live = stateLock.withLock({ activeWorkingPreset }) {
            return live
        }
        return cfg.presets.first(where: { $0.id == cfg.defaultPresetID })
            ?? cfg.presets.first
    }

    // MARK: - Warm Hardware Session Management (0ms Cold-Start Delay While App Is Active)

    private func isEpsonResidentAppRunning() -> Bool {
        let pidProvider = stateLock.withLock { hostHooks.runningProcessIDsForBundleID }
        let bundleIDs = ["com.epson.scannermonitor", "com.epson.EpsonScan2"]
        return bundleIDs.contains { !pidProvider($0).isEmpty }
    }

    private func shouldKeepUSBWarmInBackground() -> Bool {
        let usbPushActive = stateLock.withLock { isNativeUSBPushWatchEnabled }
        guard usbPushActive else { return false }
        return !isEpsonResidentAppRunning()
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
        warmIdleTimer = nil
        if warmTarget?.isUSB == true && shouldKeepUSBWarmInBackground() {
            // Keep the USB session warm with SRDY #ON so DS-785W touchscreen Push Scan stays active.
            return
        }
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            let busy = self.stateLock.withLock { self.isBusyScanning }
            if !busy && !(self.warmTarget?.isUSB == true && self.shouldKeepUSBWarmInBackground()) {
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
            if !usbs.isEmpty {
                return usbs
            }
            // If USB cable was unplugged while mode remained `.usb`, automatically check Wi-Fi so scans keep working.
            let fallbackWiFi = await HybridDiscovery.discoverWiFi(
                timeoutSeconds: 1.8,
                knownHost: knownIP.isEmpty ? stateLock.withLock({ lastAnnouncedWiFiHost }) : knownIP
            )
            if !fallbackWiFi.isEmpty {
                onLogMessage?("USB 케이블 미연결 감지 -> Wi-Fi 스캐너 자동 검색 전환")
                return fallbackWiFi
            }
            throw DS785WBridgeError.usbScannerNotFound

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
            if let announced = stateLock.withLock({ lastAnnouncedWiFiHost }), !announced.isEmpty {
                Self.appendUniqueTarget(
                    .network(host: announced, esciPort: DS785WConstants.esciNetworkPort, esclPort: 80),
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
            if let announced = stateLock.withLock({ lastAnnouncedWiFiHost }), !announced.isEmpty {
                Self.appendUniqueTarget(
                    .network(host: announced, esciPort: DS785WConstants.esciNetworkPort, esclPort: 80),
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
        guard let first = try await candidateTargets(override: override).first else {
            throw DS785WBridgeError.noScannerFound
        }
        return first
    }

    private static func isRetryableTransportError(_ error: Error) -> Bool {
        DS785WBridgeError.isRetryable(error)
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
        allowESCLFallback: Bool = true,
        requireVerifiedScannerIdentity: Bool = false,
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
                allowESCLFallback: allowESCLFallback,
                requireVerifiedScannerIdentity: requireVerifiedScannerIdentity,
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

        let sinks = stateLock.withLock { outputSinks }
        for sink in sinks {
            do {
                try await sink.didWriteScanOutput(summary, routing: preset.outputRule)
            } catch {
                onLogMessage?("출력 Sink(\(sink.id)) 오류: \(error.localizedDescription)")
            }
        }

        if preset.outputRule.openInFinderAfterSave, let firstURL = summary.savedURLs.first {
            let reveal = stateLock.withLock { hostHooks.revealFilesInDesktop }
            reveal([firstURL])
        }

        onStatus?("완료: \(summary.keptPageCount)페이지 저장됨 -> \((summary.primaryOutputPath as NSString).lastPathComponent)")
        return summary
    }

    /// Streams pages from an AirScan (`eSCL`) scanner directly into `VisionProPipeline.processStreamAndSave`
    /// using the unified `ESCLDriverSession` without buffering the whole batch in memory.
    private func streamESCLScanAndProcess(
        preset: ScanPreset,
        host: String,
        port: UInt16,
        displayName: String,
        tracker: ScanProgressTracker,
        onStatus: ((String) -> Void)?
    ) async throws -> PipelineOutputSummary {
        onStatus?("스캐너 연결됨: \(displayName)")
        onStatus?("표준 eSCL(AirScan) 스트림으로 고속 스캔 중...")
        tracker.update { $0.phase = .feeding }

        let session = ESCLDriverSession(host: host, port: port, useHTTPS: port == 443, name: displayName)
        let captureSpec = HardwareCaptureSpec(from: preset.scanParameters)
        let (packetStream, continuation) = AsyncThrowingStream<RawScannedPagePacket, Error>.makeStream()

        let producerTask = Task.detached(priority: .userInitiated) {
            do {
                let emitted = try await session.streamCapture(
                    spec: captureSpec,
                    onRawPagePacket: { packet in
                        tracker.sideReceived()
                        onStatus?("원고 수신: \(packet.pageIndex)면 (\(packet.surface == .front ? "앞면" : "뒷면"))")
                        continuation.yield(packet)
                    },
                    onTransferCompleted: {
                        tracker.update { if $0.phase == .feeding || $0.phase == .connecting { $0.phase = .finishing } }
                    }
                )
                if emitted == 0 {
                    continuation.finish(throwing: DS785WBridgeError.adfPaperEmpty)
                } else {
                    continuation.finish()
                }
            } catch {
                continuation.finish(throwing: error)
            }
        }
        defer { producerTask.cancel() }

        return try await pipeline.processStreamAndSave(
            packetStream: packetStream,
            presetName: preset.name,
            scanParameters: preset.scanParameters,
            options: preset.postProcessing,
            routing: preset.outputRule,
            onProgress: onStatus,
            onPageEvent: { tracker.handle($0) }
        )
    }

    private func runPresetScan(
        _ preset: ScanPreset,
        targetOverride: ScannerConnectionTarget?,
        preferESCLDriverless: Bool,
        allowESCLFallback: Bool,
        requireVerifiedScannerIdentity: Bool,
        tracker: ScanProgressTracker,
        onStatus: ((String) -> Void)?
    ) async throws -> PipelineOutputSummary {
        if preferESCLDriverless && allowESCLFallback && !requireVerifiedScannerIdentity {
            let resolved = try await resolveTarget(override: targetOverride)
            if case let .network(host, _, esclPort, _) = resolved {
                return try await streamESCLScanAndProcess(
                    preset: preset,
                    host: host,
                    port: esclPort ?? 80,
                    displayName: resolved.displayName,
                    tracker: tracker,
                    onStatus: onStatus
                )
            }
        }
        return try await streamESCI2ScanAndProcess(
            preset: preset,
            targetOverride: targetOverride,
            allowESCLFallback: allowESCLFallback,
            requireVerifiedScannerIdentity: requireVerifiedScannerIdentity,
            tracker: tracker,
            onStatus: onStatus
        )
    }

    /// Producer-consumer streaming scan: runs blocking `ESCI2Scanner` I/O on `hardwareScanQueue` and pushes raw page
    /// packets in `<1ms` into an `AsyncThrowingStream` so Metal ISP + single-pass Vision OCR run concurrently while sheets feed.
    private func streamESCI2ScanAndProcess(
        preset: ScanPreset,
        targetOverride: ScannerConnectionTarget?,
        allowESCLFallback: Bool,
        requireVerifiedScannerIdentity: Bool,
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
            continuation.finish(throwing: DS785WBridgeError.transportTimeout(seconds: Int(connectTimeout)))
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
                    if requireVerifiedScannerIdentity && !session.isVerifiedDS785WScanner {
                        self.closeWarmSessionOnQueue()
                        watchdog.markFinished()
                        self.onLogMessage?("보안 차단: DS-785W 기기 신원(ESC/I-2 INFO #PRD) 검증 실패 (\(candidate.displayName))")
                        continuation.finish(throwing: DS785WBridgeError.unverifiedDevice(displayName: candidate.displayName))
                        return
                    }
                    if session.isVerifiedDS785WScanner, case let .network(verifiedHost, _, _, _) = candidate {
                        self.stateLock.withLock { self.lastAnnouncedWiFiHost = verifiedHost }
                    }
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
            // If ESC/I-2 TCP 1865 could not connect on a Wi-Fi target, automatically fall back to standard eSCL (AirScan)
            // ONLY for user-initiated scans — NEVER for inbound Push Scan triggers where ESC/I-2 identity verification is mandatory.
            if allowESCLFallback,
               Self.isRetryableTransportError(esciError),
               let netCandidate = candidates.first(where: { $0.isNetwork }),
               case let .network(host, _, esclPort, _) = netCandidate {
                let port: UInt16 = esclPort ?? 80
                if await HybridDiscovery.isTCPPortOpen(host: host, port: port, timeout: 1.5) {
                    onLogMessage?("ESC/I-2 포트 연결 실패 -> 표준 eSCL(AirScan) 스트림 자동 전환 (\(host):\(port))")
                    do {
                        return try await streamESCLScanAndProcess(
                            preset: preset,
                            host: host,
                            port: port,
                            displayName: netCandidate.displayName,
                            tracker: tracker,
                            onStatus: onStatus
                        )
                    } catch let fallbackError {
                        if DS785WBridgeError.isPaperEmpty(fallbackError) {
                            let statusClient = ESCLClient(host: host, port: port, useHTTPS: port == 443)
                            if let esclStatus = try? await statusClient.fetchStatus(), !esclStatus.isPaperLoaded {
                                throw DS785WBridgeError.adfPaperEmpty
                            }
                        }
                        throw esciError
                    }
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
            lock.withLock {
                if state == .pending { state = .started }
                return state != .timedOut
            }
        }

        func markFinished() {
            lock.withLock {
                if state == .pending { state = .finished }
            }
        }

        /// Transitions to timed-out only if the session never opened and no result was delivered.
        func timeOutIfNotStarted() -> Bool {
            lock.withLock {
                guard state == .pending else { return false }
                state = .timedOut
                return true
            }
        }

        var isTimedOut: Bool {
            lock.withLock { state == .timedOut }
        }
    }

    public func startPaperLoadedWatcher(
        hostOverride: String? = nil,
        intervalSeconds: Double = 2.5,
        autoTriggerScan: Bool = false
    ) {
        let timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
        timer.schedule(deadline: .now() + 0.5, repeating: max(1.0, intervalSeconds))
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            Task {
                await self.pollPaperLoadedOnce(hostOverride: hostOverride, autoTriggerScan: autoTriggerScan)
            }
        }
        let previousTimer: DispatchSourceTimer? = stateLock.withLock {
            let old = watchTimer
            watchTimer = timer
            isAutoPaperTriggerEnabled = autoTriggerScan
            return old
        }
        previousTimer?.cancel()
        timer.resume()
    }

    public func stopPaperLoadedWatcher() {
        let oldTimer: DispatchSourceTimer? = stateLock.withLock {
            let old = watchTimer
            watchTimer = nil
            isAutoPaperTriggerEnabled = false
            return old
        }
        oldTimer?.cancel()
    }

    /// Synchronizes standalone USB Push Scan (`SRDY #ON` + Interrupt IN), Wi-Fi Push Scan (UDP/TCP 2968),
    /// and ADF paper-loaded watchers cleanly with zero USB port self-contention.
    public func syncBackgroundServices(
        hostOverride: String? = nil,
        paperIntervalSeconds: Double? = nil,
        autoTriggerPaperScan: Bool? = nil,
        enablePushScan: Bool? = nil
    ) {
        let cfg = store.load()
        let mode = cfg.resolvedConnectionMode
        let cleanIP = HybridDiscovery.sanitizeHost(hostOverride ?? cfg.preferredScannerIP)
        let effectivePush = enablePushScan ?? cfg.listenPushScanButtons
        let effectiveAutoPaper = autoTriggerPaperScan ?? cfg.autoScanWhenPaperLoaded
        let effectiveInterval = paperIntervalSeconds ?? cfg.paperWatchIntervalSeconds
        let pidProvider = stateLock.withLock { hostHooks.runningProcessIDsForBundleID }
        let epsonMonitorRunning = !pidProvider("com.epson.scannermonitor").isEmpty

        stateLock.withLock {
            isAutoPaperTriggerEnabled = effectiveAutoPaper
            isExplicitPushScanAllowed = effectivePush
        }

        // 1. Standalone Wi-Fi Push Scan listener (UDP multicast 239.255.255.253:2968 + TCP 2968 SOAP)
        let wantWiFiPush = effectivePush && mode != .usb && !epsonMonitorRunning
        if wantWiFiPush {
            let allowedIP: String? = (mode == .wifi && !cleanIP.isEmpty) ? cleanIP : nil
            startWiFiPushScanListenerIfNeeded(allowedScannerIP: allowedIP)
        } else {
            stopWiFiPushScanListener()
        }

        // 2. Standalone USB Push Scan watcher (shared warmSession + SRDY #ON + USB Interrupt IN)
        let wantUSBPush = effectivePush && mode != .wifi && !epsonMonitorRunning
        if wantUSBPush {
            startUSBPushScanWatcherIfNeeded()
        } else {
            stopUSBPushScanWatcher()
        }

        // 3. Periodic paper-loaded watcher (Wi-Fi eSCL + USB fallback when USB push watcher is off)
        let needsPaperTimer = effectiveAutoPaper || (mode != .usb && !cleanIP.isEmpty)
        if needsPaperTimer {
            startPaperLoadedWatcher(
                hostOverride: cleanIP.isEmpty ? nil : cleanIP,
                intervalSeconds: effectiveInterval,
                autoTriggerScan: effectiveAutoPaper
            )
        } else {
            stopPaperLoadedWatcher()
        }
    }

    public func stopNativePushScanServices() {
        stopUSBPushScanWatcher()
        stopWiFiPushScanListener()
    }

    private func startWiFiPushScanListenerIfNeeded(allowedScannerIP: String?) {
        let needsRestart: Bool = stateLock.withLock {
            if let existing = wifiPushListener, existing.isRunning, existing.allowedScannerIP == allowedScannerIP {
                return false
            }
            return true
        }
        guard needsRestart else { return }
        stopWiFiPushScanListener()

        let listener = NativePushScanListener(
            clientName: NativePushScanListener.defaultClientName(),
            tcpPort: NativePushScanListener.defaultPort,
            udpPort: NativePushScanListener.defaultPort,
            enableMulticastUDP: true,
            allowedScannerIP: allowedScannerIP,
            enableV3JobControl: true
        )
        listener.onLog = { [weak self] msg in
            self?.onLogMessage?(msg)
        }
        // Security: Do NOT overwrite `lastAnnouncedWiFiHost` from unauthenticated UDP multicast announcements.
        // `lastAnnouncedWiFiHost` is only updated after an ESC/I-2 INFO session verifies a genuine DS-785W.
        listener.isScannerBusy = { [weak self] in
            self?.stateLock.withLock { self?.isBusyScanning ?? false } ?? false
        }
        listener.onPushScanTriggered = { [weak self] trigger in
            self?.handleWiFiPushScanTrigger(trigger)
        }

        do {
            try listener.start()
            stateLock.withLock {
                self.wifiPushListener = listener
            }
        } catch {
            onLogMessage?("Wi-Fi Push Scan 포트(2968) 바인딩 실패 (이미 사용 중일 수 있음): \(error.localizedDescription)")
        }
    }

    private func stopWiFiPushScanListener() {
        let old: NativePushScanListener? = stateLock.withLock {
            let l = wifiPushListener
            wifiPushListener = nil
            return l
        }
        old?.stop()
    }

    private func startUSBPushScanWatcherIfNeeded() {
        let alreadyRunning: Bool = stateLock.withLock {
            isNativeUSBPushWatchEnabled = true
            return usbPushTimer != nil
        }
        guard !alreadyRunning else { return }

        let timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
        timer.schedule(deadline: .now() + 0.35, repeating: 0.30)
        timer.setEventHandler { [weak self] in
            self?.scheduleUSBPushPollTick()
        }
        stateLock.withLock {
            usbPushTimer = timer
        }
        timer.resume()
        onLogMessage?("USB 터치스크린 Push Scan 직접 수신 대기 시작 (SRDY + 인터럽트)")
    }

    private func stopUSBPushScanWatcher() {
        let oldTimer: DispatchSourceTimer? = stateLock.withLock {
            isNativeUSBPushWatchEnabled = false
            let t = usbPushTimer
            usbPushTimer = nil
            return t
        }
        oldTimer?.cancel()
        hardwareScanQueue.async { [weak self] in
            guard let self else { return }
            let busy = self.stateLock.withLock { self.isBusyScanning }
            guard !busy else { return }
            if let warm = self.warmSession, self.warmTarget?.isUSB == true {
                _ = try? warm.setPanelToPushScanReady(false)
                self.scheduleWarmIdleExpiryOnQueue()
            }
        }
    }

    private func scheduleUSBPushPollTick() {
        let shouldDispatch: Bool = stateLock.withLock {
            guard isNativeUSBPushWatchEnabled, !isBusyScanning, !usbPollInFlight else { return false }
            usbPollInFlight = true
            return true
        }
        guard shouldDispatch else { return }

        hardwareScanQueue.async { [weak self] in
            guard let self else { return }
            defer {
                self.stateLock.withLock { self.usbPollInFlight = false }
            }
            self.pollUSBPushAndPaperOnQueue()
        }
    }

    private func pollUSBPushAndPaperOnQueue() {
        let (enabled, busy, autoPaper) = stateLock.withLock {
            (isNativeUSBPushWatchEnabled, isBusyScanning, isAutoPaperTriggerEnabled)
        }
        guard enabled, !busy else { return }

        guard let usbTarget = HybridDiscovery.discoverUSB().first else {
            if warmTarget?.isUSB == true {
                closeWarmSessionOnQueue()
            }
            return
        }

        let now = CFAbsoluteTimeGetCurrent()
        if warmSession == nil && (now - lastUSBOpenFailureTime) < 2.5 {
            return
        }

        let session: ESCI2Session
        do {
            let acquired = try acquireOrOpenWarmSessionOnQueue(for: usbTarget)
            session = acquired.session
            if !acquired.reusedWarm {
                try? session.setPanelToPushScanReady(true)
            }
        } catch {
            lastUSBOpenFailureTime = now
            return
        }

        let needStat = (now - lastUSBStatCheckTime) >= 2.0
        let event = session.pollPushScanEvent(interruptTimeoutMs: 100, includeStatCheck: needStat)
        if needStat || event == .statusChanged {
            lastUSBStatCheckTime = CFAbsoluteTimeGetCurrent()
            let loaded = session.cachedDocumentLoaded
            Task { [weak self] in
                await self?.handlePaperLoadedObservation(
                    loaded: loaded,
                    isIdle: true,
                    scanTarget: usbTarget,
                    autoTriggerScan: autoPaper
                )
            }
        }

        switch event {
        case let .scanRequested(buttonID):
            handlePushScanTrigger(
                buttonID: buttonID,
                duplexOverride: nil,
                targetOverride: usbTarget,
                sourceLabel: "USB 터치스크린"
            )
        case .disconnected:
            closeWarmSessionOnQueue()
            lastUSBOpenFailureTime = CFAbsoluteTimeGetCurrent()
        case .stopRequested, .statusChanged, .none:
            break
        }
    }

    private func pollPaperLoadedOnce(hostOverride: String?, autoTriggerScan: Bool) async {
        let (busy, usbWatcherActive) = stateLock.withLock { (isBusyScanning, isNativeUSBPushWatchEnabled) }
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
                if let announced = stateLock.withLock({ lastAnnouncedWiFiHost }), !announced.isEmpty { return announced }
                if case let .network(h, _, _, _) = cfg.preferredConnection { return h }
                return HybridDiscovery.registeredEpsonScan2Hosts().first
            }()
            if let host, !host.isEmpty {
                let now = CFAbsoluteTimeGetCurrent()
                let desiredInterval = AdaptiveTransferTuner.recommendedBackgroundWatchInterval(
                    baseSeconds: cfg.paperWatchIntervalSeconds,
                    metrics: NetworkLinkMetricsCache.shared.metrics(for: host)
                )
                let lastPoll = stateLock.withLock { lastWiFiESCLPollTime }
                if (now - lastPoll) >= max(1.0, desiredInterval - 0.15) {
                    stateLock.withLock { lastWiFiESCLPollTime = now }
                    let client = ESCLClient(host: host, port: 80, useHTTPS: false)
                    let t0 = CFAbsoluteTimeGetCurrent()
                    if let status = try? await client.fetchStatus() {
                        let rttMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0
                        NetworkLinkMetricsCache.shared.clearFailureStalls(for: host, observedRTTMs: rttMs)
                        loadedResult = status.isPaperLoaded
                        isIdle = status.isIdle
                        if mode == .wifi {
                            scanTarget = .network(host: host, esciPort: DS785WConstants.esciNetworkPort, esclPort: 80)
                        }
                    } else {
                        NetworkLinkMetricsCache.shared.recordFailure(for: host)
                    }
                }
            }
        }

        // 2. USB Inquiry/Warm STAT poll (skipped when `usbPushTimer` already polls USB status via 0x83 interrupt + STAT)
        if loadedResult == nil, !usbWatcherActive, mode != .wifi, let usbTarget = HybridDiscovery.discoverUSB().first {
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
        await handlePaperLoadedObservation(
            loaded: loaded,
            isIdle: isIdle,
            scanTarget: scanTarget,
            autoTriggerScan: autoTriggerScan
        )
    }

    private func handlePaperLoadedObservation(
        loaded: Bool,
        isIdle: Bool,
        scanTarget: ScannerConnectionTarget?,
        autoTriggerScan: Bool
    ) async {
        let (transitionedToLoaded, busy) = stateLock.withLock { () -> (Bool, Bool) in
            let edge = loaded && !lastPaperLoadedState
            lastPaperLoadedState = loaded
            return (edge, isBusyScanning)
        }

        DispatchQueue.main.async {
            self.onPaperDetectedStateChange?(loaded)
        }

        if transitionedToLoaded && autoTriggerScan && isIdle && !busy {
            let preset = resolveActivePresetForAutomation(explicitButtonID: nil) ?? ScanPreset.builtInDefaults[0]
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
            let token = center.addObserver(
                forName: Notification.Name(name),
                object: nil,
                queue: .main
            ) { [weak self] note in
                guard let self else { return }
                let rawButtonNum = (note.userInfo?["BUTTON_NUMBER"] as? Int)
                    ?? (note.userInfo?["buttonID"] as? Int)
                    ?? 1
                let buttonNum = max(1, min(30, rawButtonNum))
                self.handlePushScanButton(buttonNum)
            }
            stateLock.withLock {
                notificationObservers.append((center, token))
            }
        }
    }

    private func handleWiFiPushScanTrigger(_ trigger: WiFiPushScanTrigger) {
        guard LocalPrivateSubnet.isAuthorizedPeerIP(
            trigger.peerIP,
            allowedScannerIP: nil,
            subnets: LocalPrivateSubnet.activePrivateSubnets()
        ) else {
            onLogMessage?("보안 차단: 사설 서브넷 외부 Wi-Fi Push Scan 요청 거부 (\(trigger.peerIP))")
            return
        }
        let buttonID = max(1, min(30, trigger.jobNumber ?? 1))
        let target = ScannerConnectionTarget.network(
            host: trigger.peerIP,
            esciPort: DS785WConstants.esciNetworkPort,
            esclPort: 80
        )
        handlePushScanTrigger(
            buttonID: buttonID,
            duplexOverride: nil,
            targetOverride: target,
            allowESCLFallback: false,
            requireVerifiedScannerIdentity: true,
            sourceLabel: "Wi-Fi 터치스크린 (\(trigger.peerIP))"
        )
    }

    public func handlePushScanButton(_ buttonID: Int) {
        handlePushScanTrigger(
            buttonID: max(1, min(30, buttonID)),
            duplexOverride: nil,
            targetOverride: nil,
            allowESCLFallback: true,
            requireVerifiedScannerIdentity: false,
            sourceLabel: "본체 버튼 #\(buttonID)"
        )
    }

    private func handlePushScanTrigger(
        buttonID: Int,
        duplexOverride: Bool?,
        targetOverride: ScannerConnectionTarget?,
        allowESCLFallback: Bool = true,
        requireVerifiedScannerIdentity: Bool = false,
        sourceLabel: String
    ) {
        let cfg = store.load()
        let (busy, explicitAllowed) = stateLock.withLock { (isBusyScanning, isExplicitPushScanAllowed) }
        guard !busy else { return }
        guard cfg.listenPushScanButtons || explicitAllowed else { return }

        guard var preset = resolveActivePresetForAutomation(explicitButtonID: buttonID) else {
            return
        }
        if let duplexOverride {
            preset.scanParameters.duplex = duplexOverride
        }
        onLogMessage?("[\(sourceLabel)] 스캔 요청 수신 -> '\(preset.name)' 실행")
        onPushButtonTriggered?(buttonID, preset)
        let finalPreset = preset
        Task { [weak self] in
            guard let self else { return }
            do {
                _ = try await self.executePreset(
                    finalPreset,
                    targetOverride: targetOverride,
                    allowESCLFallback: allowESCLFallback,
                    requireVerifiedScannerIdentity: requireVerifiedScannerIdentity,
                    onStatus: { [weak self] msg in
                        self?.onLogMessage?("[\(sourceLabel)] \(msg)")
                    }
                )
            } catch {
                self.onLogMessage?("[\(sourceLabel)] 스캔 오류: \(error.localizedDescription)")
            }
        }
    }
}
