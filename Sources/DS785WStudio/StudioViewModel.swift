import Foundation
import SwiftUI
import AppKit
import ImageIO
import UniformTypeIdentifiers
import DS785WCore

@MainActor
public final class StudioViewModel: ObservableObject {
    @Published public var config: DS785WAppConfig
    @Published public var selectedPresetID: String
    /// Working copy of the active profile so temporary edits never overwrite a saved profile until user clicks Save.
    @Published public var workingPreset: ScanPreset

    @Published public var allESCI2Keys: [String] = []
    @Published public var discoveredTargets: [ScannerConnectionTarget] = []
    @Published public var healthSnapshot: ScannerHealthSnapshot?
    @Published public var connectionSummary: String = "자동 검색 대기"

    @Published public var isScanning: Bool = false
    @Published public var isPaperLoaded: Bool = false
    @Published public var statusLine: String = "대기 중"
    /// Live progress of the current (or last) scan; `nil` before the first scan of the session.
    @Published public var progress: ScanProgress?
    @Published public var lastOutputURL: URL?

    // Image option previews (built-in sample rendered by the real pipeline stages)
    @Published public var previewBefore: CGImage?
    @Published public var previewAfter: CGImage?
    @Published public var previewMetrics: OptionPreviewMetrics?
    @Published public var previewFocus: PreviewFocusRegion = .fullPage
    @Published public var showPreviewSheet: Bool = false
    private var previewTask: Task<Void, Never>?
    @Published public var logs: [String] = []

    @Published public var showDeviceSheet: Bool = false
    @Published public var showLogPopover: Bool = false
    @Published public var showSaveAsSheet: Bool = false
    @Published public var showRenameSheet: Bool = false
    @Published public var draftProfileName: String = ""

    // Device Settings (Epson Scan 2 Utility equivalent)
    @Published public var topFront: Int = 0
    @Published public var topBack: Int = 0
    @Published public var driveFront: Int = 0
    @Published public var driveBack: Int = 0
    @Published public var sleepMinutes: Int = 15
    @Published public var powerOffMinutes: Int = 60
    @Published public var directPowerOn: Bool = false
    @Published public var glassSensitivity: Int = 1

    // Advanced Register Access
    @Published public var customRegisterKey: String = ESCI2Key.jpegQuality
    @Published public var customRegisterValueInput: String = "96"
    @Published public var inspectedRegisterSummary: String = ""

    private let controller = DS785WController.shared

    public init() {
        let loaded = ScanPresetStore.shared.load()
        let initialPreset = loaded.presets.first(where: { $0.id == loaded.defaultPresetID })
            ?? loaded.presets.first
            ?? ScanPreset.builtInDefaults[0]

        self.config = loaded
        self.selectedPresetID = initialPreset.id
        self.workingPreset = initialPreset
        self.lastOutputURL = loaded.recentHistory
            .map { URL(fileURLWithPath: $0.outputPath) }
            .first(where: { FileManager.default.fileExists(atPath: $0.path) })

        // Register key list is loaded lazily when the register tab opens (avoids dlopen + ObjC init at launch).
        updateConnectionSummary()

        controller.onLogMessage = { [weak self] msg in
            Task { @MainActor in
                self?.appendLog(msg)
            }
        }
        controller.onScanProgress = { [weak self] snapshot in
            Task { @MainActor in
                self?.applyProgress(snapshot)
            }
        }
        controller.onPaperDetectedStateChange = { [weak self] loaded in
            Task { @MainActor in
                self?.isPaperLoaded = loaded
                if !(self?.isScanning ?? false) {
                    self?.statusLine = loaded ? "급지대 용지 감지됨" : "대기 중"
                }
            }
        }
        controller.onPushButtonTriggered = { [weak self] btn, preset in
            Task { @MainActor in
                self?.appendLog("본체 버튼 #\(btn) -> \(preset.name)")
            }
        }

        if loaded.autoScanWhenPaperLoaded || !loaded.preferredScannerIP.isEmpty {
            syncWatcherState()
        }
        refreshPreview()

        NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.prewarmActiveScannerIfReady()
            }
        }
    }

    // MARK: - Profile Selection, Dirty Tracking & Save / Save As / Revert

    public var savedSelectedPreset: ScanPreset? {
        config.presets.first(where: { $0.id == selectedPresetID })
    }

    public var hasUnsavedChanges: Bool {
        guard let saved = savedSelectedPreset else { return true }
        return saved != workingPreset
    }

    public func selectProfile(id: String) {
        persistWorkingPresetSilently()
        guard let target = config.presets.first(where: { $0.id == id }) else { return }
        selectedPresetID = id
        workingPreset = target
        config.defaultPresetID = id
        saveConfig()
        statusLine = "모드 선택됨: \(target.name)"
        refreshPreview()
    }

    // MARK: - Image Options (Epson Scan 2 parity) & Before/After Previews

    public var adjustments: ImageAdjustments {
        workingPreset.resolvedAdjustments
    }

    /// Effective output color mode for previews and option availability.
    public var outputColorMode: ScanColorMode {
        workingPreset.scanParameters.colorMode
    }

    public func setColorMode(_ mode: ScanColorMode) {
        workingPreset.scanParameters.colorMode = mode
        if (mode == .color24 || mode == .autoColor), var a = workingPreset.postProcessing.adjustments, a.hasChannelMix {
            a.dropout = .none
            a.colorEnhance = .none
            workingPreset.postProcessing.adjustments = a
        }
        persistWorkingPresetSilently()
        refreshPreview()
    }

    /// Changes one or more options; individual edits switch the document type to "직접 설정".
    public func updateAdjustments(markCustom: Bool = true, _ mutate: (inout ImageAdjustments) -> Void) {
        var a = adjustments
        mutate(&a)
        if markCustom { a.documentType = .custom }
        workingPreset.postProcessing.adjustments = a
        persistWorkingPresetSilently()
        refreshPreview()
    }

    public func applyDocumentType(_ type: ImageAdjustments.DocumentType) {
        guard type != .custom else { return }
        var a = adjustments.applying(type)
        // Dropout needs gray/B&W output: switch color to gray for the form preset
        if type == .form, (outputColorMode == .color24 || outputColorMode == .autoColor) {
            workingPreset.scanParameters.colorMode = .grayscale8
        }
        if a.hasChannelMix, (outputColorMode == .color24 || outputColorMode == .autoColor) {
            a.dropout = .none
            a.colorEnhance = .none
        }
        workingPreset.postProcessing.adjustments = a
        persistWorkingPresetSilently()
        refreshPreview()
    }

    public func resetToneAdjustments() {
        updateAdjustments {
            $0.brightness = 0
            $0.contrast = 0
            $0.gamma = 1.0
        }
    }

    /// Restores the active scan mode's recommended sensible image options (`300 고속` -> 원본, `600 고급` -> 텍스트).
    public func resetImageOptionsToSensibleDefault() {
        let mode = workingPreset.scanParameters.pipelineMode
        workingPreset.postProcessing.adjustments = ImageAdjustments.defaults(for: mode)
        persistWorkingPresetSilently()
        statusLine = "권장 기본값으로 복원됨"
        refreshPreview()
    }

    /// Re-renders the live before/after preview and measured metrics off the main thread (debounced).
    public func refreshPreview() {
        let adj = adjustments
        let mode = outputColorMode
        let pipeline = workingPreset.scanParameters.pipelineMode
        previewTask?.cancel()
        previewTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 60_000_000)
            guard !Task.isCancelled else { return }
            let (before, after, metrics) = await Task.detached(priority: .userInitiated) {
                let beforeImg = OptionPreviewRenderer.renderOriginal(colorMode: mode)
                let afterImg = OptionPreviewRenderer.render(adj, colorMode: mode, pipelineMode: pipeline)
                let measured = OptionPreviewRenderer.measureMetrics(
                    before: beforeImg,
                    after: afterImg,
                    adjustments: adj,
                    colorMode: mode,
                    pipelineMode: pipeline
                )
                return (beforeImg, afterImg, measured)
            }.value
            guard !Task.isCancelled else { return }
            self?.previewBefore = before
            self?.previewAfter = after
            self?.previewMetrics = metrics
        }
    }

    /// Renders the sample once per candidate value of an option (all other options unchanged) for side-by-side comparison.
    public func renderVariants(_ candidates: [ImageAdjustments]) async -> [(image: CGImage, metrics: OptionPreviewMetrics)] {
        let mode = outputColorMode
        let pipeline = workingPreset.scanParameters.pipelineMode
        return await Task.detached(priority: .userInitiated) {
            let beforeImg = OptionPreviewRenderer.renderOriginal(colorMode: mode)
            return candidates.map { candidate in
                let rendered = OptionPreviewRenderer.render(candidate, colorMode: mode, pipelineMode: pipeline)
                let metrics = OptionPreviewRenderer.measureMetrics(
                    before: beforeImg,
                    after: rendered,
                    adjustments: candidate,
                    colorMode: mode,
                    pipelineMode: pipeline
                )
                return (rendered, metrics)
            }
        }.value
    }

    public func persistWorkingPresetSilently() {
        workingPreset.outputRule.format = .searchablePDF
        if let idx = config.presets.firstIndex(where: { $0.id == selectedPresetID }) {
            config.presets[idx] = workingPreset
        }
        saveConfig()
    }

    public func saveCurrentProfile() {
        persistWorkingPresetSilently()
        statusLine = "'\(workingPreset.name)' 설정 저장됨"
    }

    public func beginSaveAsNewProfile() {
        draftProfileName = "\(workingPreset.name) 사본"
        showSaveAsSheet = true
    }

    public func confirmSaveAsNewProfile() {
        let trimmed = draftProfileName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let newID = "profile-\(Int(Date().timeIntervalSince1970))-\(Int.random(in: 100...999))"
        var newPreset = workingPreset
        newPreset.id = newID
        newPreset.name = trimmed
        newPreset.assignedButtonID = nil
        config.presets.append(newPreset)
        selectedPresetID = newID
        workingPreset = newPreset
        saveConfig()
        showSaveAsSheet = false
        statusLine = "새 프로필 저장됨: \(trimmed)"
    }

    public func beginRenameProfile() {
        draftProfileName = workingPreset.name
        showRenameSheet = true
    }

    public func confirmRenameProfile() {
        let trimmed = draftProfileName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        workingPreset.name = trimmed
        saveCurrentProfile()
        showRenameSheet = false
    }

    public func revertWorkingChanges() {
        guard let saved = savedSelectedPreset else { return }
        workingPreset = saved
        statusLine = "변경사항 되돌림"
        refreshPreview()
    }

    public func deleteProfile(id: String) {
        guard config.presets.count > 1,
              let idx = config.presets.firstIndex(where: { $0.id == id }) else { return }
        let removedName = config.presets[idx].name
        config.presets.remove(at: idx)
        if selectedPresetID == id {
            let next = config.presets[max(0, idx - 1)]
            selectedPresetID = next.id
            workingPreset = next
        }
        saveConfig()
        statusLine = "'\(removedName)' 삭제됨"
    }

    public func resetPresetsToDefault() {
        config.presets = ScanPreset.builtInDefaults
        let first = ScanPreset.builtInDefaults[0]
        selectedPresetID = first.id
        workingPreset = first
        config.defaultPresetID = first.id
        saveConfig()
        statusLine = "기본 프로필 복원됨"
        refreshPreview()
    }

    public func exportProfilesToFile() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "DS-785W-Profiles.json"
        panel.prompt = "내보내기"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? enc.encode(config.presets) {
            try? data.write(to: url, options: .atomic)
            statusLine = "프로필 내보내기 완료"
        }
    }

    public func importProfilesFromFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        panel.prompt = "가져오기"
        guard panel.runModal() == .OK, let url = panel.url,
              let data = try? Data(contentsOf: url),
              let imported = try? JSONDecoder().decode([ScanPreset].self, from: data),
              !imported.isEmpty else {
            return
        }
        config.presets = imported
        selectedPresetID = imported[0].id
        workingPreset = imported[0]
        saveConfig()
        statusLine = "프로필 \(imported.count)개 가져옴"
    }

    public func saveConfig() {
        ScanPresetStore.shared.save(config)
        syncWatcherState()
    }

    public func syncWatcherState() {
        let cleanIP = HybridDiscovery.sanitizeHost(config.preferredScannerIP)
        if config.autoScanWhenPaperLoaded || (config.resolvedConnectionMode != .usb && !cleanIP.isEmpty) {
            controller.startPaperLoadedWatcher(
                hostOverride: cleanIP.isEmpty ? nil : cleanIP,
                intervalSeconds: config.paperWatchIntervalSeconds,
                autoTriggerScan: config.autoScanWhenPaperLoaded
            )
        } else {
            controller.stopPaperLoadedWatcher()
        }
    }

    public func setConnectionMode(_ mode: ScannerConnectionMode) {
        config.resolvedConnectionMode = mode
        if mode != .auto {
            config.preferredConnection = .auto
        }
        saveConfig()
        updateConnectionSummary()
        refreshDiscovery()
    }

    public func selectDiscoveredTarget(_ target: ScannerConnectionTarget) {
        switch target {
        case .usb:
            config.resolvedConnectionMode = .usb
            config.preferredConnection = .auto
        case let .network(host, _, _, _):
            config.resolvedConnectionMode = .wifi
            config.preferredScannerIP = host
            config.preferredConnection = .auto
        default:
            config.resolvedConnectionMode = .auto
            config.preferredConnection = .auto
        }
        saveConfig()
        connectionSummary = target.displayName
        statusLine = "연결 대상 선택됨: \(target.displayName)"
        controller.prewarmSession(target: target)
    }

    /// Uses already-discovered targets only; the async discovery pass refreshes this, so the main thread never
    /// performs a synchronous USB/IOKit query (or the first Epson framework `dlopen`).
    public func updateConnectionSummary() {
        let cleanIP = HybridDiscovery.sanitizeHost(config.preferredScannerIP)
        switch config.resolvedConnectionMode {
        case .usb:
            if let usb = discoveredTargets.first(where: \.isUSB) {
                connectionSummary = usb.displayName
            } else {
                connectionSummary = "USB 미연결 (케이블 확인)"
            }
        case .wifi:
            if let net = discoveredTargets.first(where: \.isNetwork) {
                connectionSummary = net.displayName
            } else if !cleanIP.isEmpty {
                connectionSummary = "DS-785W [Wi-Fi \(cleanIP)]"
            } else {
                connectionSummary = "Wi-Fi 검색 대기"
            }
        case .auto:
            if let usb = discoveredTargets.first(where: \.isUSB) {
                connectionSummary = usb.displayName
            } else if let net = discoveredTargets.first(where: \.isNetwork) {
                connectionSummary = net.displayName
            } else if !cleanIP.isEmpty {
                connectionSummary = "DS-785W [Wi-Fi \(cleanIP)]"
            } else {
                connectionSummary = "자동 검색 대기"
            }
        }
    }

    // MARK: - Folder & File Actions

    public func chooseOutputFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "선택"
        panel.directoryURL = workingPreset.outputRule.resolvedDirectoryURL
        if panel.runModal() == .OK, let url = panel.url {
            let home = FileManager.default.homeDirectoryForCurrentUser.path
            let folderPath: String
            if url.path.hasPrefix(home) {
                folderPath = "~" + url.path.dropFirst(home.count)
            } else {
                folderPath = url.path
            }
            setOutputDirectory(folderPath)
        }
    }

    public func setOutputDirectory(_ folderPath: String) {
        workingPreset.outputRule.outputDirectory = folderPath
        for idx in config.presets.indices {
            config.presets[idx].outputRule.outputDirectory = folderPath
        }
        persistWorkingPresetSilently()
    }

    /// Links the bundled `ds785w` CLI binary into `~/.local/bin/ds785w` (and `/opt/homebrew/bin/ds785w` if writable).
    public func installCLIToUserPath() {
        let fm = FileManager.default
        let bundledCLI = Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/ds785w")
        let fallbackCLI = URL(fileURLWithPath: "/usr/local/bin/ds785w")
        let sourceURL: URL? = fm.isExecutableFile(atPath: bundledCLI.path)
            ? bundledCLI
            : (fm.isExecutableFile(atPath: fallbackCLI.path) ? fallbackCLI : nil)

        guard let sourceURL else {
            statusLine = "내장 ds785w CLI를 찾지 못했습니다 (sudo ./install.sh 사용)"
            return
        }

        var installedPaths: [String] = []
        let homeBin = fm.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin", isDirectory: true)
        var candidates: [URL] = [homeBin]
        let brewBin = URL(fileURLWithPath: "/opt/homebrew/bin", isDirectory: true)
        if fm.isWritableFile(atPath: brewBin.path) {
            candidates.insert(brewBin, at: 0)
        }

        for dir in candidates {
            do {
                try fm.createDirectory(at: dir, withIntermediateDirectories: true)
                let linkURL = dir.appendingPathComponent("ds785w")
                if fm.fileExists(atPath: linkURL.path) || (try? fm.attributesOfItem(atPath: linkURL.path)) != nil {
                    try fm.removeItem(at: linkURL)
                }
                try fm.createSymbolicLink(at: linkURL, withDestinationURL: sourceURL)
                installedPaths.append(linkURL.path)
            } catch {
                continue
            }
        }

        if let first = installedPaths.first {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString("ds785w --help", forType: .string)
            statusLine = "터미널 도구 등록됨: \(first)"
            appendLog("CLI PATH 등록 완료: \(installedPaths.joined(separator: ", "))")
        } else {
            statusLine = "CLI PATH 등록 실패 (터미널에서 sudo ./install.sh 실행)"
        }
    }

    public func refreshDiscovery() {
        statusLine = "스캐너 검색 중…"
        let ip = HybridDiscovery.sanitizeHost(config.preferredScannerIP)
        let mode = config.resolvedConnectionMode
        Task {
            let found = await HybridDiscovery.discoverAll(timeoutSeconds: 1.8, knownHost: ip.isEmpty ? nil : ip)
            self.discoveredTargets = found
            self.updateConnectionSummary()

            let matchedActive: ScannerConnectionTarget? = {
                switch mode {
                case .usb: return found.first(where: \.isUSB)
                case .wifi: return found.first(where: \.isNetwork)
                case .auto: return found.first
                }
            }()

            if let active = matchedActive {
                self.statusLine = "연결 준비됨"
                self.appendLog("발견됨 (\(found.count)대): 활성 -> \(active.displayName)")
                if NSApplication.shared.isActive {
                    self.controller.prewarmSession(target: active)
                }
            } else {
                switch mode {
                case .usb:
                    self.statusLine = "USB로 연결된 스캐너 없음"
                case .wifi:
                    self.statusLine = ip.isEmpty ? "Wi-Fi 스캐너를 찾을 수 없음" : "대기 중"
                case .auto:
                    self.statusLine = ip.isEmpty ? "스캐너를 찾을 수 없음" : "대기 중"
                }
            }
        }
    }

    public static let supportedPowerOffMinutes: [Int] = [0, 30, 60, 120, 240, 480, 720]

    private static func snapPowerOffMinutes(_ raw: Int) -> Int {
        supportedPowerOffMinutes.min(by: { abs($0 - raw) < abs($1 - raw) }) ?? 60
    }

    public func refreshHardwareHealth() {
        statusLine = "기기 정보 읽는 중…"
        Task {
            do {
                let (target, snap) = try await controller.fetchHealthSnapshot(target: explicitTargetOverride())
                self.healthSnapshot = snap
                self.connectionSummary = target.displayName
                self.isPaperLoaded = snap.documentLoaded
                self.topFront = max(-30, min(30, snap.topCorrectionFront))
                self.topBack = max(-30, min(30, snap.topCorrectionBack))
                self.driveFront = max(-40, min(40, snap.driveCorrectionFront))
                self.driveBack = 0
                self.sleepMinutes = max(1, min(120, snap.powerSaveMinutes))
                self.powerOffMinutes = Self.snapPowerOffMinutes(snap.powerOffMinutes)
                self.directPowerOn = false
                self.glassSensitivity = max(0, min(2, snap.sensorGlassDirtSensitivity))
                self.statusLine = "총 \(snap.totalScans)매 스캔됨"
            } catch {
                self.statusLine = error.localizedDescription
                self.appendLog(error.localizedDescription)
            }
        }
    }

    public func runScan(preset: ScanPreset? = nil) {
        guard !isScanning else { return }
        if preset == nil {
            persistWorkingPresetSilently()
        }
        var targetPreset = preset ?? workingPreset
        targetPreset.outputRule.format = .searchablePDF
        isScanning = true
        statusLine = "스캔 준비 중…"
        appendLog("스캔 시작: \(targetPreset.name) (\(targetPreset.scanParameters.dpi) dpi)")

        let overrideTarget = explicitTargetOverride()
        Task { [weak self] in
            guard let self else { return }
            defer { self.isScanning = false }
            do {
                let summary = try await self.controller.executePreset(
                    targetPreset,
                    targetOverride: overrideTarget,
                    onStatus: { [weak self] msg in
                        Task { @MainActor in
                            self?.statusLine = msg
                            self?.appendLog(msg)
                        }
                    }
                )
                self.config.recentHistory = ScanPresetStore.shared.load().recentHistory
                if let first = summary.savedURLs.first {
                    self.lastOutputURL = first
                }
                self.statusLine = "완료 (\(summary.keptPageCount)페이지)"
            } catch {
                self.statusLine = error.localizedDescription
                self.appendLog("오류: \(error.localizedDescription)")
            }
        }
    }

    public func importAndProcessFiles() {
        guard !isScanning else { return }
        let preset = workingPreset
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [.image, .png, .jpeg, .tiff]
        panel.prompt = "변환"
        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }

        let urls = panel.urls
        isScanning = true
        statusLine = "이미지 현상 및 OCR 중…"
        let tracker = ScanProgressTracker(onChange: { [weak self] snapshot in
            Task { @MainActor in self?.applyProgress(snapshot) }
        })
        tracker.update { $0 = ScanProgress(phase: .finishing, receivedSides: urls.count) }

        Task { [weak self] in
            guard let self else { return }
            defer { self.isScanning = false }
            do {
                var pages: [ScannedPage] = []
                for (i, url) in urls.enumerated() {
                    guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
                          let cg = CGImageSourceCreateImageAtIndex(src, 0, nil) else { continue }
                    let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any]
                    let dpi = (props?[kCGImagePropertyDPIWidth] as? Int) ?? min(600, preset.scanParameters.dpi)
                    pages.append(ScannedPage(pageIndex: i + 1, paperSerial: i + 1, surface: .front, cgImage: cg, dpi: dpi))
                }
                let summary = try await Task.detached(priority: .userInitiated) {
                    try VisionProPipeline().processAndSave(
                        pages: pages,
                        presetName: preset.name,
                        scanParameters: preset.scanParameters,
                        options: preset.postProcessing,
                        routing: preset.outputRule,
                        onPageEvent: { tracker.handle($0) }
                    )
                }.value
                tracker.update {
                    $0.phase = .done
                    $0.outputPath = summary.primaryOutputPath
                }

                ScanPresetStore.shared.appendHistory(
                    ScanHistoryEntry(
                        presetName: preset.name,
                        pageCount: summary.keptPageCount,
                        outputPath: summary.primaryOutputPath,
                        recognizedTitle: summary.extractedTitle
                    )
                )
                self.config.recentHistory = ScanPresetStore.shared.load().recentHistory
                if let first = summary.savedURLs.first {
                    self.lastOutputURL = first
                }
                self.statusLine = "변환 완료 (\(summary.keptPageCount)페이지)"
            } catch {
                tracker.update { $0.phase = .failed }
                self.statusLine = error.localizedDescription
                self.appendLog("오류: \(error.localizedDescription)")
            }
        }
    }

    private func applyProgress(_ snapshot: ScanProgress) {
        progress = snapshot
        if snapshot.phase == .done, let path = snapshot.outputPath {
            lastOutputURL = URL(fileURLWithPath: path)
            config.recentHistory = ScanPresetStore.shared.load().recentHistory
        }
    }

    /// Opens a saved scan in the default viewer (Preview).
    public func openFile(_ url: URL) {
        guard FileManager.default.fileExists(atPath: url.path) else {
            statusLine = "파일을 찾을 수 없음: \(url.lastPathComponent)"
            return
        }
        NSWorkspace.shared.open(url)
    }

    public func revealInFinder(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    public func applyDeviceSettings() {
        let overrideTarget = explicitTargetOverride()
        let clampedSleep = max(1, min(120, sleepMinutes))
        let snappedPowerOff = Self.snapPowerOffMinutes(powerOffMinutes)
        let clampedDrive = max(-40, min(40, driveFront))
        sleepMinutes = clampedSleep
        powerOffMinutes = snappedPowerOff
        driveFront = clampedDrive
        Task {
            do {
                try await controller.applyMechanicalOffsets(
                    topFront: max(-30, min(30, topFront)),
                    topBack: max(-30, min(30, topBack)),
                    driveFront: clampedDrive,
                    driveBack: 0,
                    target: overrideTarget
                )
                try await controller.applyPowerSettings(
                    sleepMinutes: clampedSleep,
                    powerOffMinutes: snappedPowerOff,
                    directPowerOn: false,
                    glassSensitivity: max(0, min(2, glassSensitivity)),
                    target: overrideTarget
                )
                statusLine = "기기 설정 저장됨"
            } catch {
                statusLine = error.localizedDescription
            }
        }
    }

    public func triggerMaintenance(clean: Bool, calibrate: Bool) {
        let overrideTarget = explicitTargetOverride()
        Task {
            do {
                try await controller.performMaintenance(cleaning: clean, calibration: calibrate, target: overrideTarget)
                statusLine = clean ? "클리닝 완료" : "캘리브레이션 완료"
            } catch {
                statusLine = error.localizedDescription
            }
        }
    }

    /// Loads the full ESC/I-2 register key list on first use of the register tab (works with or without Epson frameworks).
    public func loadRegisterKeysIfNeeded() {
        guard allESCI2Keys.isEmpty else { return }
        Task.detached(priority: .userInitiated) {
            let keys: [String] = {
                if EpsonFrameworkLoader.shared.isAvailable,
                   let fwKeys = try? EpsonFrameworkLoader.shared.availableCapabilitiesOffline().allKeys,
                   !fwKeys.isEmpty {
                    return fwKeys
                }
                return NativeESCI2Session.supportedRegisterKeys
            }()
            let sorted = ESCI2RegisterGuide.sortedKeys(keys)
            await MainActor.run {
                self.allESCI2Keys = sorted
                if !sorted.contains(self.customRegisterKey), let first = sorted.first {
                    self.customRegisterKey = first
                }
            }
        }
    }

    public func inspectRegister() {
        let key = customRegisterKey
        let overrideTarget = explicitTargetOverride()
        Task {
            do {
                let res = try await controller.readRegister(key: key, target: overrideTarget)
                inspectedRegisterSummary = "현재: \(ESCI2RegisterGuide.describe(value: res.value, forKey: key))\n기기 기본: \(ESCI2RegisterGuide.describe(value: res.defaultValue, forKey: key))\n허용 범위: \(ESCI2RegisterGuide.describe(value: res.available, forKey: key))"
                if let num = res.value as? NSNumber {
                    customRegisterValueInput = "\(num.intValue)"
                }
            } catch {
                inspectedRegisterSummary = error.localizedDescription
            }
        }
    }

    public func writeCustomRegister() {
        guard let intVal = Int(customRegisterValueInput) else { return }
        let key = customRegisterKey
        let access = ESCI2RegisterGuide.info(for: key)?.access
        if access == .readOnly {
            inspectedRegisterSummary = "읽기 전용 레지스터입니다."
            return
        }
        if access == .scanSetting {
            workingPreset.scanParameters.rawOverrides[key] = intVal
            persistWorkingPresetSilently()
            inspectedRegisterSummary = "스캔 설정에 저장됨: \(key) = \(intVal) (다음 스캔부터 적용)"
            return
        }
        let overrideTarget = explicitTargetOverride()
        Task {
            do {
                try await controller.writeRegister(key: key, intValue: intVal, maintenance: true, target: overrideTarget)
                inspectedRegisterSummary = "기기에 저장됨: \(key) = \(intVal)"
            } catch {
                inspectedRegisterSummary = error.localizedDescription
            }
        }
    }

    public func prewarmActiveScannerIfReady() {
        let mode = config.resolvedConnectionMode
        let candidate: ScannerConnectionTarget? = {
            switch mode {
            case .usb: return discoveredTargets.first(where: \.isUSB) ?? HybridDiscovery.discoverUSB().first
            case .wifi: return discoveredTargets.first(where: \.isNetwork)
            case .auto: return discoveredTargets.first ?? HybridDiscovery.discoverUSB().first
            }
        }()
        if let candidate {
            controller.prewarmSession(target: candidate)
        }
    }

    private func explicitTargetOverride() -> ScannerConnectionTarget? {
        let trimmed = HybridDiscovery.sanitizeHost(config.preferredScannerIP)
        if config.preferredScannerIP != trimmed {
            config.preferredScannerIP = trimmed
        }
        ScanPresetStore.shared.save(config)
        switch config.resolvedConnectionMode {
        case .usb:
            return discoveredTargets.first(where: \.isUSB) ?? HybridDiscovery.discoverUSB().first
        case .wifi:
            if !trimmed.isEmpty {
                return .network(host: trimmed, esciPort: DS785WConstants.esciNetworkPort, esclPort: 80)
            }
            return discoveredTargets.first(where: \.isNetwork)
        case .auto:
            // Delegate `.auto` target selection to `DS785WController` so USB <-> Wi-Fi fallback
            // automatically recovers from transient port contention (e.g. code 203/304).
            return nil
        }
    }

    private static let logTimeFormatter: DateFormatter = {
        let df = DateFormatter()
        df.dateFormat = "HH:mm:ss"
        return df
    }()

    private func appendLog(_ text: String) {
        logs.insert("\(Self.logTimeFormatter.string(from: Date()))  \(text)", at: 0)
        if logs.count > 150 {
            logs = Array(logs.prefix(150))
        }
    }
}
