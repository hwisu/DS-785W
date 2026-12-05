import SwiftUI
import AppKit
import DS785WCore

@main
struct DS785WStudioApp: App {
    @StateObject private var vm = StudioViewModel()

    init() {
        let args = CommandLine.arguments
        if let idx = args.firstIndex(of: "--snapshot-dir"), idx + 1 < args.count {
            let outDir = URL(fileURLWithPath: args[idx + 1], isDirectory: true)
            try? FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
            MainActor.assumeIsolated {
                let testVM = StudioViewModel()
                // Render option previews & measured metrics synchronously for snapshots (the app renders them asynchronously)
                let beforeImg = OptionPreviewRenderer.renderOriginal(colorMode: testVM.outputColorMode)
                let afterImg = OptionPreviewRenderer.render(
                    testVM.adjustments,
                    colorMode: testVM.outputColorMode,
                    pipelineMode: testVM.workingPreset.scanParameters.pipelineMode
                )
                testVM.previewBefore = beforeImg
                testVM.previewAfter = afterImg
                testVM.previewMetrics = OptionPreviewRenderer.measureMetrics(
                    before: beforeImg,
                    after: afterImg,
                    adjustments: testVM.adjustments,
                    colorMode: testVM.outputColorMode,
                    pipelineMode: testVM.workingPreset.scanParameters.pipelineMode
                )
                Self.renderSnapshot(
                    ImageOptionsCard(vm: testVM, initialShowAdvanced: true).padding(14).frame(width: 460),
                    size: NSSize(width: 460, height: 1180),
                    to: outDir.appendingPathComponent("image_options.png")
                )
                Self.renderSnapshot(
                    LargePreviewSheet(vm: testVM),
                    size: NSSize(width: 1180, height: 620),
                    to: outDir.appendingPathComponent("large_preview.png")
                )
                Self.renderSnapshot(
                    MainScannerView(vm: testVM).frame(width: 1060, height: 920),
                    size: NSSize(width: 1060, height: 920),
                    to: outDir.appendingPathComponent("main_window.png")
                )
                Self.renderSnapshot(
                    MainScannerView(vm: testVM).frame(width: 400, height: 680),
                    size: NSSize(width: 400, height: 680),
                    to: outDir.appendingPathComponent("main_window_compact.png")
                )
                testVM.progress = ScanProgress(phase: .feeding, receivedSides: 14, processedSides: 11, blankSides: 3)
                Self.renderSnapshot(
                    MainScannerView(vm: testVM, initialShowAdvanced: true).frame(width: 1060, height: 920),
                    size: NSSize(width: 1060, height: 920),
                    to: outDir.appendingPathComponent("main_scanning.png")
                )
                Self.renderSnapshot(
                    DeviceUtilitySheet(vm: testVM),
                    size: NSSize(width: 560, height: 480),
                    to: outDir.appendingPathComponent("device_sheet.png")
                )
            }
            Foundation.exit(0)
        }
    }

    @MainActor
    private static func renderSnapshot<V: View>(_ view: V, size: NSSize, to url: URL) {
        let hosting = NSHostingView(rootView: view.environment(\.colorScheme, .dark))
        hosting.appearance = NSAppearance(named: .darkAqua)
        hosting.frame = NSRect(origin: .zero, size: size)
        hosting.layoutSubtreeIfNeeded()
        guard let rep = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else { return }
        hosting.cacheDisplay(in: hosting.bounds, to: rep)
        if let data = rep.representation(using: .png, properties: [:]) {
            try? data.write(to: url)
        }
    }

    var body: some Scene {
        WindowGroup("DS-785W Studio") {
            MainScannerView(vm: vm)
                .frame(minWidth: 380, minHeight: 480)
        }
        .defaultSize(width: 1060, height: 940)
        .windowResizability(.contentMinSize)

        MenuBarExtra {
            MenuBarContent(vm: vm)
        } label: {
            Image(systemName: vm.isPaperLoaded ? "doc.viewfinder.fill" : "scanner")
        }
    }
}

// MARK: - Native MenuBar Menu

struct MenuBarContent: View {
    @ObservedObject var vm: StudioViewModel

    var body: some View {
        Text(vm.isPaperLoaded ? "DS-785W · 용지 준비됨" : "DS-785W · \(vm.statusLine)")
        Text(vm.connectionSummary)
            .font(.caption)

        Divider()

        Picker("연결 방식", selection: Binding(
            get: { vm.config.resolvedConnectionMode },
            set: { vm.setConnectionMode($0) }
        )) {
            ForEach(ScannerConnectionMode.allCases, id: \.self) { mode in
                Text(mode.displayName).tag(mode)
            }
        }

        Divider()

        ForEach(vm.config.presets) { preset in
            Button(preset.name) {
                vm.runScan(preset: preset)
            }
            .disabled(vm.isScanning)
        }

        Divider()

        Toggle("용지 감지 시 자동 스캔", isOn: Binding(
            get: { vm.config.autoScanWhenPaperLoaded },
            set: { val in
                vm.config.autoScanWhenPaperLoaded = val
                vm.saveConfig()
            }
        ))

        Divider()

        Button("종료") {
            NSApplication.shared.terminate(nil)
        }
        .keyboardShortcut("q")
    }
}

// MARK: - Main 2-Pane Window (Deterministic HStack — Zero Split Glitch)

public struct MainScannerView: View {
    @ObservedObject public var vm: StudioViewModel
    private let initialShowAdvanced: Bool

    public init(vm: StudioViewModel, initialShowAdvanced: Bool = true) {
        self.vm = vm
        self.initialShowAdvanced = initialShowAdvanced
    }

    public var body: some View {
        ScanInspectorPane(vm: vm, initialShowAdvanced: initialShowAdvanced)
            .frame(minWidth: 380, maxWidth: .infinity, maxHeight: .infinity)
            .background(WindowDefaultSizer())
        .onAppear {
            if vm.discoveredTargets.isEmpty {
                vm.refreshDiscovery()
            }
        }
        .toolbar {
            ToolbarItemGroup(placement: .automatic) {
                Button {
                    vm.refreshDiscovery()
                } label: {
                    Label("스캐너 검색", systemImage: "arrow.clockwise")
                }
                .help("USB 및 네트워크 스캐너 다시 검색")

                Button {
                    vm.showDeviceSheet = true
                } label: {
                    Label("기기 설정", systemImage: "slider.horizontal.3")
                }
                .help("소모품 카운터, 기구 오프셋, 전원 및 레지스터 설정")

                Menu {
                    Button("이미지 파일 PDF 변환…") {
                        vm.importAndProcessFiles()
                    }
                    Button("기본 설정 복원 (고속 300 / 고급 1200)") {
                        vm.resetPresetsToDefault()
                    }
                    Divider()
                    Button("작업 로그 보기…") {
                        vm.showLogPopover = true
                    }
                } label: {
                    Label("메뉴", systemImage: "ellipsis.circle")
                }
            }
        }
        .sheet(isPresented: $vm.showDeviceSheet) {
            DeviceUtilitySheet(vm: vm)
        }
        .sheet(isPresented: $vm.showPreviewSheet) {
            LargePreviewSheet(vm: vm)
        }
        .popover(isPresented: $vm.showLogPopover) {
            LogListView(logs: vm.logs)
                .frame(width: 460, height: 280)
        }
    }
}

// MARK: - Screen-Aware Default Window Sizing (Upgrades narrow saved frame once, stays freely resizable)

private struct WindowDefaultSizer: NSViewRepresentable {
    private static let layoutVersionKey = "DS785WWindowDefaultLayoutVersion"
    private static let currentLayoutVersion = 2

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async {
            applyDefaultSizeIfNeeded(for: view.window)
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        DispatchQueue.main.async {
            applyDefaultSizeIfNeeded(for: nsView.window)
        }
    }

    private func applyDefaultSizeIfNeeded(for window: NSWindow?) {
        guard let window else { return }
        window.minSize = NSSize(width: 380, height: 480)

        let defaults = UserDefaults.standard
        guard defaults.integer(forKey: Self.layoutVersionKey) < Self.currentLayoutVersion else { return }
        defaults.set(Self.currentLayoutVersion, forKey: Self.layoutVersionKey)

        guard let screen = window.screen ?? NSScreen.main else { return }
        let vf = screen.visibleFrame
        let targetW = max(380, min(1080, floor(vf.width * 0.88)))
        let targetH = max(480, min(960, floor(vf.height * 0.92)))
        let frame = NSRect(
            x: vf.minX + floor((vf.width - targetW) / 2),
            y: vf.minY + floor((vf.height - targetH) / 2),
            width: targetW,
            height: targetH
        )
        window.setFrame(frame, display: true, animate: false)
    }
}

// MARK: - Reusable Deterministic Inspector Building Blocks (Zero Overlap)

struct InspectorCard<Content: View>: View {
    let title: String
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.leading, 2)

            VStack(alignment: .leading, spacing: 8) {
                content()
            }
            .padding(11)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 8)
                    .fill(Color(nsColor: .controlBackgroundColor))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .stroke(Color(nsColor: .separatorColor).opacity(0.6), lineWidth: 1)
            )
        }
    }
}

struct InspectorRow<Control: View>: View {
    let label: String
    @ViewBuilder let control: () -> Control

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            Text(label)
                .font(.callout)
                .frame(width: 84, alignment: .leading)
                .lineLimit(1)

            control()
                .labelsHidden()
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .frame(minHeight: 24)
    }
}

struct InspectorToggleRow: View {
    let label: String
    @Binding var isOn: Bool

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            Text(label)
                .font(.callout)
                .lineLimit(1)
            Spacer(minLength: 8)
            Toggle("", isOn: $isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
        }
        .frame(minHeight: 22)
    }
}

struct InspectorSliderRow: View {
    let label: String
    let valueText: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(label)
                    .font(.callout)
                    .lineLimit(1)
                Spacer()
                Text(valueText)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Slider(value: $value, in: range, step: step)
                .labelsHidden()
        }
    }
}

// MARK: - Left Pane: 2-Mode Switcher + Streamlined Fixed-Default Settings + Scan Button

struct ScanInspectorPane: View {
    @ObservedObject var vm: StudioViewModel
    private let initialShowAdvanced: Bool

    init(vm: StudioViewModel, initialShowAdvanced: Bool = false) {
        self.vm = vm
        self.initialShowAdvanced = initialShowAdvanced
    }

    var body: some View {
        VStack(spacing: 0) {
            ProfileSwitcherHeader(vm: vm)

            Divider()

            GeometryReader { geo in
                ScrollView(.vertical) {
                    if geo.size.width >= 760 {
                        HStack(alignment: .top, spacing: 14) {
                            VStack(alignment: .leading, spacing: 14) {
                                scanOptionsCard
                                pdfSaveCard
                                RecentScansCard(vm: vm)
                            }
                            .frame(minWidth: 340, idealWidth: 420, maxWidth: 460)

                            ImageOptionsCard(vm: vm, initialShowAdvanced: initialShowAdvanced)
                                .frame(minWidth: 380, maxWidth: .infinity)
                        }
                        .padding(14)
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                    } else {
                        VStack(alignment: .leading, spacing: 14) {
                            scanOptionsCard
                            ImageOptionsCard(vm: vm, initialShowAdvanced: initialShowAdvanced)
                            pdfSaveCard
                            RecentScansCard(vm: vm)
                        }
                        .padding(14)
                        .frame(maxWidth: .infinity)
                    }
                }
            }

            Divider()

            // Live progress: sides received from the scanner vs. sides processed
            if let progress = vm.progress {
                ScanProgressPanel(progress: progress, isScanning: vm.isScanning) {
                    if let url = vm.lastOutputURL { vm.openFile(url) }
                }
                Divider()
            }

            // Bottom Scan Action Bar
            HStack(spacing: 10) {
                if vm.isScanning && vm.progress == nil {
                    ProgressView()
                        .controlSize(.small)
                }
                Text(vm.statusLine)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                Spacer()

                Button("스캔") {
                    vm.runScan()
                }
                .keyboardShortcut("r", modifiers: .command)
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(vm.isScanning)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(Color(nsColor: .windowBackgroundColor))
        }
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var scanOptionsCard: some View {
        InspectorCard(title: "스캔 옵션") {
            InspectorRow(label: "연결 방식") {
                Picker("", selection: Binding(
                    get: { vm.config.resolvedConnectionMode },
                    set: { vm.setConnectionMode($0) }
                )) {
                    Text("자동").tag(ScannerConnectionMode.auto)
                    Text("USB").tag(ScannerConnectionMode.usb)
                    Text("Wi-Fi").tag(ScannerConnectionMode.wifi)
                }
                .pickerStyle(.segmented)
                .fixedSize()
            }

            InspectorRow(label: "스캐너") {
                HStack(spacing: 6) {
                    Image(systemName: vm.connectionSummary.contains("USB") ? "cable.connector" : "wifi")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Circle()
                        .fill(vm.isPaperLoaded ? Color.green : Color.secondary.opacity(0.45))
                        .frame(width: 7, height: 7)
                    Text(vm.connectionSummary)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }

            Divider()

            InspectorRow(label: "급지 면") {
                Picker("", selection: Binding(
                    get: { vm.workingPreset.scanParameters.duplex },
                    set: {
                        vm.workingPreset.scanParameters.duplex = $0
                        vm.persistWorkingPresetSilently()
                    }
                )) {
                    Text("양면").tag(true)
                    Text("단면").tag(false)
                }
                .pickerStyle(.segmented)
            }

            InspectorRow(label: "색상") {
                Picker("", selection: Binding(
                    get: {
                        vm.workingPreset.scanParameters.colorMode == .autoColor
                            ? .color24
                            : vm.workingPreset.scanParameters.colorMode
                    },
                    set: {
                        vm.workingPreset.scanParameters.colorMode = $0
                        vm.persistWorkingPresetSilently()
                        vm.refreshPreview()
                    }
                )) {
                    Text("컬러").tag(ScanColorMode.color24)
                    Text("회색조").tag(ScanColorMode.grayscale8)
                    Text("흑백").tag(ScanColorMode.mono1)
                }
                .pickerStyle(.segmented)
            }

            Divider()

            InspectorToggleRow(
                label: "빈 뒷면 자동 건너뛰기",
                isOn: Binding(
                    get: { vm.workingPreset.postProcessing.skipBlankPagesSoftware },
                    set: {
                        vm.workingPreset.postProcessing.skipBlankPagesSoftware = $0
                        vm.persistWorkingPresetSilently()
                    }
                )
            )

            InspectorToggleRow(
                label: "텍스트 검색 인식 (OCR)",
                isOn: Binding(
                    get: { vm.workingPreset.postProcessing.enableVisionOCR },
                    set: {
                        vm.workingPreset.postProcessing.enableVisionOCR = $0
                        vm.persistWorkingPresetSilently()
                    }
                )
            )

            InspectorToggleRow(
                label: "두꺼운 봉투·영수증 (이중급지 감지 끔)",
                isOn: Binding(
                    get: { vm.workingPreset.scanParameters.doubleFeedPolicy == .off },
                    set: {
                        vm.workingPreset.scanParameters.doubleFeedPolicy = $0 ? .off : .standard
                        vm.persistWorkingPresetSilently()
                    }
                )
            )
        }
    }

    private var pdfSaveCard: some View {
        InspectorCard(title: "PDF 저장") {
            InspectorRow(label: "파일 형식") {
                Text("PDF (.pdf 고정)")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            InspectorRow(label: "저장 폴더") {
                HStack(spacing: 6) {
                    Text(vm.workingPreset.outputRule.outputDirectory)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Button("변경…") {
                        vm.chooseOutputFolder()
                    }
                    .controlSize(.small)
                }
            }

            InspectorToggleRow(
                label: "스캔 완료 후 Finder에서 열기",
                isOn: Binding(
                    get: { vm.workingPreset.outputRule.openInFinderAfterSave },
                    set: {
                        vm.workingPreset.outputRule.openInFinderAfterSave = $0
                        for idx in vm.config.presets.indices {
                            vm.config.presets[idx].outputRule.openInFinderAfterSave = $0
                        }
                        vm.persistWorkingPresetSilently()
                    }
                )
            )
        }
    }
}

// MARK: - Top 2-Mode Selector (`300 dpi 고속` vs `1200 dpi 고급`)

struct ProfileSwitcherHeader: View {
    @ObservedObject var vm: StudioViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("스캔 모드")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)

            HStack(spacing: 8) {
                ForEach(vm.config.presets) { preset in
                    let isSelected = (preset.id == vm.selectedPresetID)
                    Button {
                        vm.selectProfile(id: preset.id)
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: preset.symbolName)
                                .font(.callout.weight(.semibold))
                            Text(preset.name)
                                .font(.callout.weight(isSelected ? .semibold : .medium))
                                .lineLimit(1)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .padding(.horizontal, 10)
                        .foregroundStyle(isSelected ? Color.white : Color.primary)
                        .background(
                            RoundedRectangle(cornerRadius: 8)
                                .fill(isSelected ? Color.accentColor : Color(nsColor: .controlBackgroundColor))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 8)
                                .stroke(isSelected ? Color.clear : Color(nsColor: .separatorColor).opacity(0.7), lineWidth: 1)
                        )
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }

            Text(vm.workingPreset.summary)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(Color(nsColor: .windowBackgroundColor))
    }
}

struct ProfileNamePromptSheet: View {
    let title: String
    let placeholder: String
    @Binding var name: String
    let confirmLabel: String
    let onConfirm: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title)
                .font(.headline)

            TextField(placeholder, text: $name)
                .textFieldStyle(.roundedBorder)
                .onSubmit {
                    onConfirm()
                }

            HStack {
                Spacer()
                Button("취소") {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)

                Button(confirmLabel) {
                    onConfirm()
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(18)
        .frame(width: 340)
        .background(Color(nsColor: .windowBackgroundColor))
    }
}

// MARK: - Live Scan Progress & Recent Scans

struct ScanProgressPanel: View {
    let progress: ScanProgress
    let isScanning: Bool
    let onOpen: () -> Void

    private var tint: Color {
        switch progress.phase {
        case .done: return .green
        case .failed: return .red
        default: return .accentColor
        }
    }

    private var phaseIcon: String {
        switch progress.phase {
        case .connecting: return "antenna.radiowaves.left.and.right"
        case .feeding: return "doc.on.doc"
        case .finishing: return "gearshape.2"
        case .writing: return "square.and.arrow.down"
        case .done: return "checkmark.circle.fill"
        case .failed: return "exclamationmark.triangle.fill"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Image(systemName: phaseIcon)
                    .foregroundStyle(tint)
                Text(progress.phase.displayName)
                    .font(.callout.weight(.semibold))
                Spacer()
                if progress.phase == .done, progress.outputPath != nil {
                    Button("PDF 열기", action: onOpen)
                        .controlSize(.small)
                }
            }

            if let fraction = progress.fractionProcessed {
                ProgressView(value: fraction)
                    .tint(tint)
            } else if isScanning {
                ProgressView()
                    .progressViewStyle(.linear)
            }

            if progress.phase == .connecting && isScanning {
                Text("스캐너 응답 대기 중… 최대 \(Int(DS785WController.connectTimeoutSeconds))초 후 응답이 없으면 오류로 알려드립니다.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 14) {
                countLabel("수신", progress.receivedSides, "tray.and.arrow.down")
                countLabel("처리", progress.processedSides, "checkmark")
                if progress.blankSides > 0 {
                    countLabel("빈 면 제거", progress.blankSides, "eye.slash")
                }
                Spacer()
                if progress.processedSides > 0 {
                    Text("저장 \(progress.keptSides)쪽")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.6))
    }

    private func countLabel(_ title: String, _ value: Int, _ icon: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text("\(title) \(value)면")
                .font(.caption.monospacedDigit())
        }
    }
}

struct RecentScansCard: View {
    @ObservedObject var vm: StudioViewModel

    var body: some View {
        InspectorCard(title: "최근 스캔") {
            let entries = Array(vm.config.recentHistory.prefix(6))
            if entries.isEmpty {
                Text("아직 저장된 스캔이 없습니다. 급지대에 원고를 넣고 ⌘R 또는 '스캔'을 누르세요.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                ForEach(entries) { entry in
                    let url = URL(fileURLWithPath: entry.outputPath)
                    let exists = FileManager.default.fileExists(atPath: entry.outputPath)
                    HStack(spacing: 8) {
                        Image(systemName: "doc.richtext")
                            .foregroundStyle(exists ? Color.accentColor : Color.secondary)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(url.lastPathComponent)
                                .font(.callout)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Text("\(entry.presetName) · \(entry.pageCount)쪽 · \(entry.timestamp.formatted(date: .abbreviated, time: .shortened))")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 6)
                        Button {
                            vm.revealInFinder(url)
                        } label: {
                            Image(systemName: "folder")
                        }
                        .buttonStyle(.borderless)
                        .help("Finder에서 보기")
                        .disabled(!exists)
                    }
                    .contentShape(Rectangle())
                    .onTapGesture {
                        vm.openFile(url)
                    }
                    .opacity(exists ? 1.0 : 0.5)
                    .help(exists ? "클릭하여 미리보기 앱으로 열기" : "파일이 이동되었거나 삭제됨")
                }
            }
        }
    }
}

// MARK: - Clean Device Settings Sheet (Two-Row Header + Deterministic Cards)

public struct DeviceUtilitySheet: View {
    @ObservedObject public var vm: StudioViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var selectedTab: Int = 0

    private let sheetTabs = ["연결·자동화", "소모품·유지보수", "기구·전원", "레지스터"]

    public init(vm: StudioViewModel) {
        self.vm = vm
    }

    public var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 12) {
                HStack {
                    Text("DS-785W 기기 설정")
                        .font(.headline)
                        .foregroundStyle(.primary)
                    Spacer()
                    Button("완료") {
                        vm.saveConfig()
                        dismiss()
                    }
                    .keyboardShortcut(.defaultAction)
                }

                HStack(spacing: 4) {
                    ForEach(sheetTabs.indices, id: \.self) { idx in
                        let active = (selectedTab == idx)
                        Button {
                            selectedTab = idx
                        } label: {
                            Text(sheetTabs[idx])
                                .font(.callout.weight(active ? .semibold : .regular))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 6)
                                .foregroundStyle(active ? Color.white : Color.primary)
                                .background(
                                    RoundedRectangle(cornerRadius: 6)
                                        .fill(active ? Color.accentColor : Color.clear)
                                )
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(3)
                .background(
                    RoundedRectangle(cornerRadius: 8)
                        .fill(Color(nsColor: .controlBackgroundColor))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .stroke(Color(nsColor: .separatorColor).opacity(0.6), lineWidth: 1)
                )
            }
            .padding(14)

            Divider()

            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 16) {
                    switch selectedTab {
                    case 0:
                        InspectorCard(title: "연결 방식 (USB · Wi-Fi)") {
                            InspectorRow(label: "연결 모드") {
                                Picker("", selection: Binding(
                                    get: { vm.config.resolvedConnectionMode },
                                    set: { vm.setConnectionMode($0) }
                                )) {
                                    ForEach(ScannerConnectionMode.allCases, id: \.self) { mode in
                                        Text(mode.displayName).tag(mode)
                                    }
                                }
                                .pickerStyle(.segmented)
                            }

                            if !vm.discoveredTargets.isEmpty {
                                Divider()
                                VStack(alignment: .leading, spacing: 6) {
                                    Text("검색된 기기 (\(vm.discoveredTargets.count)대) — 클릭하여 전환")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                    ForEach(vm.discoveredTargets, id: \.self) { target in
                                        let isCurrent = (vm.connectionSummary == target.displayName)
                                        Button {
                                            vm.selectDiscoveredTarget(target)
                                        } label: {
                                            HStack(spacing: 8) {
                                                Image(systemName: target.isUSB ? "cable.connector" : "wifi")
                                                    .foregroundStyle(isCurrent ? Color.accentColor : .secondary)
                                                Text(target.displayName)
                                                    .font(.callout.weight(isCurrent ? .semibold : .regular))
                                                    .foregroundStyle(.primary)
                                                Spacer()
                                                if isCurrent {
                                                    Text("선택됨")
                                                        .font(.caption2.weight(.semibold))
                                                        .foregroundStyle(Color.accentColor)
                                                }
                                            }
                                            .padding(.horizontal, 8)
                                            .padding(.vertical, 5)
                                            .background(
                                                RoundedRectangle(cornerRadius: 6)
                                                    .fill(isCurrent ? Color.accentColor.opacity(0.14) : Color.secondary.opacity(0.07))
                                            )
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                            }

                            Divider()

                            InspectorRow(label: "Wi-Fi IP") {
                                TextField("비워두면 자동 검색 (USB 연결에는 영향 없음)", text: $vm.config.preferredScannerIP)
                                    .textFieldStyle(.roundedBorder)
                                    .onSubmit {
                                        vm.saveConfig()
                                        vm.updateConnectionSummary()
                                    }
                            }
                            HStack {
                                Text(vm.connectionSummary)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Button("USB · Wi-Fi 다시 검색") {
                                    vm.refreshDiscovery()
                                }
                                .controlSize(.small)
                            }
                        }

                        InspectorCard(title: "자동 실행 및 본체 버튼") {
                            InspectorToggleRow(label: "급지대에 용지를 놓으면 자동 스캔", isOn: $vm.config.autoScanWhenPaperLoaded)

                            InspectorRow(label: "자동 프로필") {
                                Picker("", selection: $vm.config.defaultPresetID) {
                                    ForEach(vm.config.presets) { p in
                                        Text(p.name).tag(p.id)
                                    }
                                }
                                .pickerStyle(.menu)
                            }

                            InspectorToggleRow(label: "본체 Push Scan 버튼 수신", isOn: $vm.config.listenPushScanButtons)

                            InspectorRow(label: "현재 버튼") {
                                Picker("", selection: Binding(
                                    get: { vm.workingPreset.assignedButtonID ?? 0 },
                                    set: { vm.workingPreset.assignedButtonID = ($0 == 0) ? nil : $0 }
                                )) {
                                    Text("할당 없음").tag(0)
                                    ForEach(1...30, id: \.self) { n in
                                        Text("버튼 \(n)").tag(n)
                                    }
                                }
                                .pickerStyle(.menu)
                            }
                        }

                    case 1:
                        InspectorCard(title: "소모품 및 누적 카운터") {
                            if let s = vm.healthSnapshot {
                                InfoKeyValueRow(key: "펌웨어 / 일련번호", value: "\(s.firmwareVersion) / \(s.serialNumber)")
                                InfoKeyValueRow(key: "총 스캔 매수", value: "\(s.totalScans)매 (양면 \(s.duplexScans) · 단면 \(s.simplexScans))")
                                if s.rollerKitCount > 0 && s.pickupRollerCount == 0 {
                                    InfoKeyValueRow(key: "롤러 어셈블리 키트", value: "\(s.rollerKitCount) / \(s.rollerKitLifeLimit) (\(String(format: "%.1f%%", s.rollerUsageRatio * 100)))")
                                } else {
                                    InfoKeyValueRow(key: "픽업 롤러", value: "\(s.pickupRollerCount) / \(s.pickupRollerLifeLimit)")
                                    InfoKeyValueRow(key: "분리 롤러", value: "\(s.retardRollerCount) / \(s.retardRollerLifeLimit)")
                                }
                                InfoKeyValueRow(key: "용지 걸림 / 이중급지", value: "\(s.paperJamCount)회 / \(s.ultraSonicDoubleFeedCount)회")
                            } else {
                                Text("연결된 스캐너에서 아직 상태를 읽지 않았습니다.")
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                            }
                            HStack {
                                Spacer()
                                Button("상태 다시 읽기") {
                                    vm.refreshHardwareHealth()
                                }
                            }
                        }

                        InspectorCard(title: "기기 유지보수") {
                            HStack(spacing: 10) {
                                Button("롤러 클리닝 실행") {
                                    vm.triggerMaintenance(clean: true, calibrate: false)
                                }
                                Button("CIS 센서 캘리브레이션 실행") {
                                    vm.triggerMaintenance(clean: false, calibrate: true)
                                }
                                Spacer()
                            }
                        }

                    case 2:
                        InspectorCard(title: "급지 시작 위치·배율 영점 보정") {
                            StepperRow(label: "전면 상단 오프셋", value: $vm.topFront, range: -30...30)
                            StepperRow(label: "후면 상단 오프셋", value: $vm.topBack, range: -30...30)
                            StepperRow(label: "전면 이송 배율", value: $vm.driveFront, range: -30...30)
                            StepperRow(label: "후면 이송 배율", value: $vm.driveBack, range: -30...30)
                        }

                        InspectorCard(title: "전원 및 오염 센서") {
                            StepperRow(label: "절전 대기 시간 (분)", value: $vm.sleepMinutes, range: 1...240)
                            StepperRow(label: "자동 전원 꺼짐 (분)", value: $vm.powerOffMinutes, range: 0...480, step: 15)
                            InspectorToggleRow(label: "전원 연결 시 자동 켜짐", isOn: $vm.directPowerOn)
                            InspectorRow(label: "유리 오염") {
                                Picker("", selection: $vm.glassSensitivity) {
                                    Text("감지 끔").tag(0)
                                    Text("표준").tag(1)
                                    Text("민감").tag(2)
                                }
                                .pickerStyle(.segmented)
                            }
                            HStack {
                                Spacer()
                                Button("기기에 적용") {
                                    vm.applyDeviceSettings()
                                }
                                .buttonStyle(.borderedProminent)
                            }
                        }

                    default:
                        InspectorCard(title: "ESCI2Scanner 레지스터 직접 읽기·쓰기") {
                            InspectorRow(label: "레지스터") {
                                Picker("", selection: $vm.customRegisterKey) {
                                    ForEach(vm.allESCI2Keys, id: \.self) { k in
                                        Text(ESCI2RegisterGuide.displayName(for: k)).tag(k)
                                    }
                                }
                                .pickerStyle(.menu)
                            }
                            RegisterGuidePanel(key: vm.customRegisterKey)
                            InspectorRow(label: "정수 값") {
                                HStack(spacing: 6) {
                                    TextField("값", text: $vm.customRegisterValueInput)
                                        .textFieldStyle(.roundedBorder)
                                        .frame(width: 90)
                                    Button("읽기") { vm.inspectRegister() }
                                    Button("쓰기") { vm.writeCustomRegister() }
                                        .buttonStyle(.borderedProminent)
                                }
                            }
                            if !vm.inspectedRegisterSummary.isEmpty {
                                Text(vm.inspectedRegisterSummary)
                                    .font(.caption.monospaced())
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .onAppear { vm.loadRegisterKeysIfNeeded() }
                    }
                }
                .padding(16)
            }
        }
        .frame(width: 560, height: 480)
        .background(Color(nsColor: .windowBackgroundColor))
    }
}

struct RegisterGuidePanel: View {
    let key: String

    var body: some View {
        if let info = ESCI2RegisterGuide.info(for: key) {
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text(info.title)
                        .font(.callout.weight(.semibold))
                    Spacer()
                    Text(info.access.rawValue)
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(Color.secondary.opacity(0.15)))
                }
                Text(info.summary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                InfoKeyValueRow(key: "값 의미", value: info.valueGuide)
                InfoKeyValueRow(key: "앱 기본값", value: info.appDefault)
            }
            .padding(10)
            .background(
                RoundedRectangle(cornerRadius: 8)
                    .fill(Color.secondary.opacity(0.07))
            )
        } else {
            Text("설명이 등록되지 않은 레지스터입니다. '읽기'로 현재값·허용 범위를 확인하세요.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}

struct InfoKeyValueRow: View {
    let key: String
    let value: String

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(key)
                .font(.callout)
                .foregroundStyle(.secondary)
            Spacer(minLength: 12)
            Text(value)
                .font(.callout.monospacedDigit())
                .multilineTextAlignment(.trailing)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct StepperRow: View {
    let label: String
    @Binding var value: Int
    let range: ClosedRange<Int>
    var step: Int = 1

    var body: some View {
        HStack {
            Text(label)
                .font(.callout)
            Spacer()
            Text("\(value)")
                .font(.callout.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(minWidth: 36, alignment: .trailing)
            Stepper("", value: $value, in: range, step: step)
                .labelsHidden()
        }
    }
}

struct LogListView: View {
    let logs: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("작업 로그")
                .font(.headline)
            Divider()
            if logs.isEmpty {
                Text("기록된 로그가 없습니다.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 4) {
                        ForEach(Array(logs.enumerated()), id: \.offset) { _, line in
                            Text(line)
                                .font(.caption.monospaced())
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
            }
        }
        .padding(12)
        .background(Color(nsColor: .windowBackgroundColor))
    }
}
