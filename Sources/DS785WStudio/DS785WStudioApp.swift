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
                    ImageOptionsCard(vm: testVM, initialShowAdvanced: true)
                        .padding(16)
                        .environment(\.uiScale, UIScaleMetrics(width: 1220, height: 960))
                        .frame(width: 540),
                    size: NSSize(width: 540, height: 1280),
                    to: outDir.appendingPathComponent("image_options.png")
                )
                Self.renderSnapshot(
                    LargePreviewSheet(vm: testVM),
                    size: NSSize(width: 1240, height: 700),
                    to: outDir.appendingPathComponent("large_preview.png")
                )
                Self.renderSnapshot(
                    MainScannerView(vm: testVM).frame(width: 1220, height: 960),
                    size: NSSize(width: 1220, height: 960),
                    to: outDir.appendingPathComponent("main_window.png")
                )
                Self.renderSnapshot(
                    MainScannerView(vm: testVM).frame(width: 1560, height: 1080),
                    size: NSSize(width: 1560, height: 1080),
                    to: outDir.appendingPathComponent("main_window_wide.png")
                )
                Self.renderSnapshot(
                    MainScannerView(vm: testVM).frame(width: 430, height: 780),
                    size: NSSize(width: 430, height: 780),
                    to: outDir.appendingPathComponent("main_window_compact.png")
                )
                testVM.progress = ScanProgress(phase: .feeding, receivedSides: 14, processedSides: 11, blankSides: 3)
                Self.renderSnapshot(
                    MainScannerView(vm: testVM, initialShowAdvanced: true).frame(width: 1220, height: 960),
                    size: NSSize(width: 1220, height: 960),
                    to: outDir.appendingPathComponent("main_scanning.png")
                )
                Self.renderSnapshot(
                    DeviceUtilitySheet(vm: testVM),
                    size: NSSize(width: 740, height: 620),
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
                .frame(minWidth: 400, minHeight: 500)
        }
        .defaultSize(width: 1220, height: 960)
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

// MARK: - Reactive UI Typography & Layout Scale

public struct UIScaleMetrics: Equatable, Sendable {
    public let width: CGFloat
    public let height: CGFloat
    public let scale: CGFloat

    public init(width: CGFloat = 1220, height: CGFloat = 960) {
        self.width = width
        self.height = height
        let wScale = width / 960.0
        let hScale = (height / 840.0) * 1.06
        let raw = width < 800
            ? min(1.06, max(0.96, width / 430.0))
            : min(wScale, max(0.98, hScale))
        self.scale = min(1.36, max(0.96, raw))
    }

    public var isTwoColumn: Bool { width >= 800 }
    public var modeTitleSize: CGFloat { (16.5 * scale).rounded() }
    public var sectionHeaderSize: CGFloat { (13.5 * scale).rounded() }
    public var labelSize: CGFloat { (14.5 * scale).rounded() }
    public var secondarySize: CGFloat { (12.8 * scale).rounded() }
    public var badgeSize: CGFloat { (12.0 * scale).rounded() }
    public var actionButtonSize: CGFloat { (16.0 * scale).rounded() }

    public var labelColumnWidth: CGFloat { (112.0 * scale).rounded() }
    public var cardPadding: CGFloat { (14.0 * scale).rounded() }
    public var cardSpacing: CGFloat { (10.0 * scale).rounded() }
    public var panePadding: CGFloat { (16.0 * scale).rounded() }
    public var sectionSpacing: CGFloat { (16.0 * scale).rounded() }
    public var rowMinHeight: CGFloat { (30.0 * scale).rounded() }
    public var previewMaxHeight: CGFloat { max(185, min(350, (height * 0.27).rounded())) }
    public var leftColumnIdealWidth: CGFloat { max(370, min(650, floor(width * 0.42))) }
    public var leftColumnMaxWidth: CGFloat { max(430, min(680, floor(width * 0.44))) }
    public var primaryControlSize: ControlSize { scale >= 1.18 ? .large : .regular }
}

private struct UIScaleMetricsKey: EnvironmentKey {
    static let defaultValue = UIScaleMetrics()
}

extension EnvironmentValues {
    var uiScale: UIScaleMetrics {
        get { self[UIScaleMetricsKey.self] }
        set { self[UIScaleMetricsKey.self] = newValue }
    }
}

// MARK: - Main Window (Reactive Typography & 2-Column / 1-Column Layout)

public struct MainScannerView: View {
    @ObservedObject public var vm: StudioViewModel
    private let initialShowAdvanced: Bool?

    public init(vm: StudioViewModel, initialShowAdvanced: Bool? = nil) {
        self.vm = vm
        self.initialShowAdvanced = initialShowAdvanced
    }

    public var body: some View {
        GeometryReader { geo in
            let metrics = UIScaleMetrics(width: geo.size.width, height: geo.size.height)
            ScanInspectorPane(vm: vm, initialShowAdvanced: initialShowAdvanced)
                .environment(\.uiScale, metrics)
                .frame(width: geo.size.width, height: geo.size.height)
        }
        .frame(minWidth: 400, maxWidth: .infinity, maxHeight: .infinity)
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
                    Button("터미널 도구(ds785w) PATH 등록") {
                        vm.installCLIToUserPath()
                    }
                    Button("기본 설정 복원 (고속 300 / 고급 600)") {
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
                .frame(width: 540, height: 340)
        }
    }
}

// MARK: - Screen-Aware Default Window Sizing (Upgrades narrow saved frame once, stays freely resizable)

private struct WindowDefaultSizer: NSViewRepresentable {
    private static let layoutVersionKey = "DS785WWindowDefaultLayoutVersion"
    private static let currentLayoutVersion = 3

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
        window.minSize = NSSize(width: 400, height: 500)

        let defaults = UserDefaults.standard
        guard defaults.integer(forKey: Self.layoutVersionKey) < Self.currentLayoutVersion else { return }
        defaults.set(Self.currentLayoutVersion, forKey: Self.layoutVersionKey)

        guard let screen = window.screen ?? NSScreen.main else { return }
        let vf = screen.visibleFrame
        let targetW = max(400, min(1280, floor(vf.width * 0.90)))
        let targetH = max(500, min(1000, floor(vf.height * 0.92)))
        let frame = NSRect(
            x: vf.minX + floor((vf.width - targetW) / 2),
            y: vf.minY + floor((vf.height - targetH) / 2),
            width: targetW,
            height: targetH
        )
        window.setFrame(frame, display: true, animate: false)
    }
}

// MARK: - Reusable Deterministic Inspector Building Blocks (Reactive Scale, Zero Overlap)

struct InspectorCard<Content: View>: View {
    @Environment(\.uiScale) private var ui
    let title: String
    let trailing: AnyView?
    @ViewBuilder let content: () -> Content

    init(title: String, @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.trailing = nil
        self.content = content
    }

    init<Trailing: View>(title: String, @ViewBuilder trailing: () -> Trailing, @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.trailing = AnyView(trailing())
        self.content = content
    }

    var body: some View {
        VStack(alignment: .leading, spacing: max(6, (7 * ui.scale).rounded())) {
            HStack(spacing: 8) {
                Text(title)
                    .font(.system(size: ui.sectionHeaderSize, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .padding(.leading, 2)
                Spacer(minLength: 4)
                if let trailing {
                    trailing
                }
            }

            VStack(alignment: .leading, spacing: ui.cardSpacing) {
                content()
            }
            .padding(ui.cardPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 10)
                    .fill(Color(nsColor: .controlBackgroundColor))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .stroke(Color(nsColor: .separatorColor).opacity(0.6), lineWidth: 1)
            )
        }
    }
}

struct InspectorRow<Control: View>: View {
    @Environment(\.uiScale) private var ui
    let label: String
    @ViewBuilder let control: () -> Control

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            Text(label)
                .font(.system(size: ui.labelSize))
                .frame(width: ui.labelColumnWidth, alignment: .leading)
                .lineLimit(1)
                .minimumScaleFactor(0.85)

            control()
                .labelsHidden()
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .frame(minHeight: ui.rowMinHeight)
    }
}

struct InspectorToggleRow: View {
    @Environment(\.uiScale) private var ui
    let label: String
    @Binding var isOn: Bool

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            Text(label)
                .font(.system(size: ui.labelSize))
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Toggle("", isOn: $isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.regular)
        }
        .frame(minHeight: ui.rowMinHeight)
    }
}

struct InspectorSliderRow: View {
    @Environment(\.uiScale) private var ui
    let label: String
    let valueText: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(label)
                    .font(.system(size: ui.labelSize))
                    .lineLimit(1)
                Spacer()
                Text(valueText)
                    .font(.system(size: ui.secondarySize).monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Slider(value: $value, in: range, step: step)
                .labelsHidden()
        }
    }
}

// MARK: - Main Inspector Pane: 2-Mode Switcher + Streamlined Settings + Scan Button

struct ScanInspectorPane: View {
    @ObservedObject var vm: StudioViewModel
    @Environment(\.uiScale) private var ui
    private let initialShowAdvanced: Bool?

    init(vm: StudioViewModel, initialShowAdvanced: Bool? = nil) {
        self.vm = vm
        self.initialShowAdvanced = initialShowAdvanced
    }

    var body: some View {
        VStack(spacing: 0) {
            ProfileSwitcherHeader(vm: vm)

            Divider()

            ScrollView(.vertical) {
                if ui.isTwoColumn {
                    HStack(alignment: .top, spacing: ui.sectionSpacing) {
                        VStack(alignment: .leading, spacing: ui.sectionSpacing) {
                            scanOptionsCard
                            pdfSaveCard
                            RecentScansCard(vm: vm)
                        }
                        .frame(minWidth: 350, idealWidth: ui.leftColumnIdealWidth, maxWidth: ui.leftColumnMaxWidth)

                        ImageOptionsCard(vm: vm, initialShowAdvanced: initialShowAdvanced)
                            .frame(minWidth: 400, maxWidth: .infinity)
                    }
                    .padding(ui.panePadding)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                } else {
                    VStack(alignment: .leading, spacing: ui.sectionSpacing) {
                        scanOptionsCard
                        ImageOptionsCard(vm: vm, initialShowAdvanced: initialShowAdvanced)
                        pdfSaveCard
                        RecentScansCard(vm: vm)
                    }
                    .padding(ui.panePadding)
                    .frame(maxWidth: .infinity)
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
            HStack(spacing: 12) {
                if vm.isScanning && vm.progress == nil {
                    ProgressView()
                        .controlSize(.small)
                }
                Text(vm.statusLine)
                    .font(.system(size: ui.secondarySize))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                Spacer()

                Button {
                    vm.runScan()
                } label: {
                    Text("스캔")
                        .font(.system(size: ui.actionButtonSize, weight: .semibold))
                        .padding(.horizontal, max(12, (14 * ui.scale).rounded()))
                        .padding(.vertical, max(4, (5 * ui.scale).rounded()))
                }
                .keyboardShortcut("r", modifiers: .command)
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(vm.isScanning)
            }
            .padding(.horizontal, ui.panePadding)
            .padding(.vertical, max(11, (11 * ui.scale).rounded()))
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
                .controlSize(ui.primaryControlSize)
                .fixedSize()
            }

            InspectorRow(label: "스캐너") {
                HStack(spacing: 7) {
                    Image(systemName: vm.connectionSummary.contains("USB") ? "cable.connector" : "wifi")
                        .font(.system(size: ui.secondarySize))
                        .foregroundStyle(.secondary)
                    Circle()
                        .fill(vm.isPaperLoaded ? Color.green : Color.secondary.opacity(0.45))
                        .frame(width: 8, height: 8)
                    Text(vm.connectionSummary)
                        .font(.system(size: ui.labelSize))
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
                .controlSize(ui.primaryControlSize)
            }

            InspectorRow(label: "색상") {
                Picker("", selection: Binding(
                    get: { vm.workingPreset.scanParameters.colorMode },
                    set: { vm.setColorMode($0) }
                )) {
                    Text("자동").tag(ScanColorMode.autoColor)
                    Text("컬러").tag(ScanColorMode.color24)
                    Text("회색조").tag(ScanColorMode.grayscale8)
                    Text("흑백").tag(ScanColorMode.mono1)
                }
                .pickerStyle(.segmented)
                .controlSize(ui.primaryControlSize)
            }

            if vm.workingPreset.scanParameters.colorMode == .autoColor {
                Text("페이지마다 컬러(배너·도표) · 회색조(음영·사진) · 흑백(순수 글자, 무손실) 자동 분리")
                    .font(.system(size: ui.badgeSize))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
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
                label: "텍스트 검색 인식 (한/영 OCR)",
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
        let currentDir = vm.workingPreset.outputRule.outputDirectory
        let quickFolders: [(label: String, path: String)] = [
            ("문서/Scans", "~/Documents/Scans"),
            ("데스크톱", "~/Desktop"),
            ("다운로드", "~/Downloads")
        ]
        return InspectorCard(title: "PDF 저장") {
            InspectorRow(label: "파일 형식") {
                Text("검색 가능 PDF (.pdf)")
                    .font(.system(size: ui.labelSize))
                    .foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 8) {
                    Text("저장 폴더")
                        .font(.system(size: ui.labelSize))
                        .frame(width: ui.labelColumnWidth, alignment: .leading)
                    Text(currentDir)
                        .font(.system(size: ui.secondarySize))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
                HStack(spacing: 6) {
                    ForEach(quickFolders, id: \.path) { item in
                        let selected = (currentDir == item.path)
                        Button {
                            vm.setOutputDirectory(item.path)
                        } label: {
                            Text(item.label)
                                .font(.system(size: ui.badgeSize, weight: selected ? .semibold : .regular))
                                .lineLimit(1)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 5)
                                .foregroundStyle(selected ? Color.white : Color.primary)
                                .background(
                                    RoundedRectangle(cornerRadius: 6)
                                        .fill(selected ? Color.accentColor : Color.secondary.opacity(0.14))
                                )
                        }
                        .buttonStyle(.plain)
                    }
                    Spacer(minLength: 4)
                    Button("직접 선택…") {
                        vm.chooseOutputFolder()
                    }
                    .controlSize(.regular)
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

// MARK: - Top 2-Mode Selector (`300 dpi 고속` vs `600 dpi 고급`)

struct ProfileSwitcherHeader: View {
    @ObservedObject var vm: StudioViewModel
    @Environment(\.uiScale) private var ui

    var body: some View {
        VStack(alignment: .leading, spacing: max(8, (9 * ui.scale).rounded())) {
            Text("스캔 모드")
                .font(.system(size: ui.sectionHeaderSize, weight: .semibold))
                .foregroundStyle(.secondary)

            HStack(spacing: 10) {
                ForEach(vm.config.presets) { preset in
                    let isSelected = (preset.id == vm.selectedPresetID)
                    Button {
                        vm.selectProfile(id: preset.id)
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: preset.symbolName)
                                .font(.system(size: ui.modeTitleSize, weight: .semibold))
                            Text(preset.name)
                                .font(.system(size: ui.modeTitleSize, weight: isSelected ? .semibold : .medium))
                                .lineLimit(1)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, max(10, (11 * ui.scale).rounded()))
                        .padding(.horizontal, 12)
                        .foregroundStyle(isSelected ? Color.white : Color.primary)
                        .background(
                            RoundedRectangle(cornerRadius: 10)
                                .fill(isSelected ? Color.accentColor : Color(nsColor: .controlBackgroundColor))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 10)
                                .stroke(isSelected ? Color.clear : Color(nsColor: .separatorColor).opacity(0.7), lineWidth: 1)
                        )
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }

            Text(vm.workingPreset.summary)
                .font(.system(size: ui.secondarySize))
                .foregroundStyle(.secondary)
                .lineLimit(2)
        }
        .padding(.horizontal, ui.panePadding)
        .padding(.vertical, max(12, (13 * ui.scale).rounded()))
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
    @Environment(\.uiScale) private var ui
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
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: phaseIcon)
                    .font(.system(size: ui.labelSize))
                    .foregroundStyle(tint)
                Text(progress.phase.displayName)
                    .font(.system(size: ui.labelSize, weight: .semibold))
                Spacer()
                if progress.phase == .done, progress.outputPath != nil {
                    Button("PDF 열기", action: onOpen)
                        .controlSize(.regular)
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
                    .font(.system(size: ui.secondarySize))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 16) {
                countLabel("수신", progress.receivedSides, "tray.and.arrow.down")
                countLabel("처리", progress.processedSides, "checkmark")
                if progress.blankSides > 0 {
                    countLabel("빈 면 제거", progress.blankSides, "eye.slash")
                }
                Spacer()
                if progress.processedSides > 0 {
                    Text("저장 \(progress.keptSides)쪽")
                        .font(.system(size: ui.secondarySize).monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.horizontal, ui.panePadding)
        .padding(.vertical, 12)
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.6))
    }

    private func countLabel(_ title: String, _ value: Int, _ icon: String) -> some View {
        HStack(spacing: 5) {
            Image(systemName: icon)
                .font(.system(size: ui.badgeSize))
                .foregroundStyle(.secondary)
            Text("\(title) \(value)면")
                .font(.system(size: ui.secondarySize).monospacedDigit())
        }
    }
}

struct RecentScansCard: View {
    @ObservedObject var vm: StudioViewModel
    @Environment(\.uiScale) private var ui

    var body: some View {
        InspectorCard(title: "최근 스캔") {
            let entries = Array(vm.config.recentHistory.prefix(6))
            if entries.isEmpty {
                Text("아직 저장된 스캔이 없습니다. 급지대에 원고를 넣고 ⌘R 또는 '스캔'을 누르세요.")
                    .font(.system(size: ui.secondarySize))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                ForEach(entries) { entry in
                    let url = URL(fileURLWithPath: entry.outputPath)
                    let exists = FileManager.default.fileExists(atPath: entry.outputPath)
                    HStack(spacing: 10) {
                        Image(systemName: "doc.richtext")
                            .font(.system(size: ui.labelSize))
                            .foregroundStyle(exists ? Color.accentColor : Color.secondary)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(url.lastPathComponent)
                                .font(.system(size: ui.labelSize))
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Text("\(entry.presetName) · \(entry.pageCount)쪽 · \(entry.timestamp.formatted(date: .abbreviated, time: .shortened))")
                                .font(.system(size: ui.badgeSize))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 6)
                        Button {
                            vm.revealInFinder(url)
                        } label: {
                            Image(systemName: "folder")
                                .font(.system(size: ui.labelSize))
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
        GeometryReader { geo in
            let sheetScale = UIScaleMetrics(width: max(920, geo.size.width * 1.4), height: max(840, geo.size.height * 1.4))
            VStack(spacing: 0) {
                VStack(spacing: 12) {
                    HStack {
                        Text("DS-785W 기기 설정")
                            .font(.system(size: sheetScale.modeTitleSize, weight: .semibold))
                            .foregroundStyle(.primary)
                        Spacer()
                        Button("완료") {
                            vm.saveConfig()
                            dismiss()
                        }
                        .controlSize(.large)
                        .keyboardShortcut(.defaultAction)
                    }

                    HStack(spacing: 4) {
                        ForEach(sheetTabs.indices, id: \.self) { idx in
                            let active = (selectedTab == idx)
                            Button {
                                selectedTab = idx
                            } label: {
                                Text(sheetTabs[idx])
                                    .font(.system(size: sheetScale.labelSize, weight: active ? .semibold : .regular))
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 7)
                                    .foregroundStyle(active ? Color.white : Color.primary)
                                    .background(
                                        RoundedRectangle(cornerRadius: 7)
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
                .padding(16)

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
                                            .font(.system(size: sheetScale.secondarySize))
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
                                                        .font(.system(size: sheetScale.labelSize, weight: isCurrent ? .semibold : .regular))
                                                        .foregroundStyle(.primary)
                                                    Spacer()
                                                    if isCurrent {
                                                        Text("선택됨")
                                                            .font(.system(size: sheetScale.badgeSize, weight: .semibold))
                                                            .foregroundStyle(Color.accentColor)
                                                    }
                                                }
                                                .padding(.horizontal, 10)
                                                .padding(.vertical, 6)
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
                                        .font(.system(size: sheetScale.secondarySize))
                                        .foregroundStyle(.secondary)
                                    Spacer()
                                    Button("USB · Wi-Fi 다시 검색") {
                                        vm.refreshDiscovery()
                                    }
                                    .controlSize(.regular)
                                }
                            }

                            InspectorCard(title: "자동 실행") {
                                InspectorToggleRow(label: "급지대에 용지를 놓으면 자동 스캔", isOn: $vm.config.autoScanWhenPaperLoaded)

                                InspectorRow(label: "자동 프로필") {
                                    Picker("", selection: $vm.config.defaultPresetID) {
                                        ForEach(vm.config.presets) { p in
                                            Text(p.name).tag(p.id)
                                        }
                                    }
                                    .pickerStyle(.menu)
                                }

                                if FileManager.default.fileExists(atPath: DS785WConstants.scannerMonitorAppPath) {
                                    Divider()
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
                            }

                        case 1:
                            InspectorCard(title: "소모품 및 누적 카운터") {
                                if let s = vm.healthSnapshot {
                                    InfoKeyValueRow(key: "펌웨어 / 일련번호", value: "\(s.firmwareVersion) / \(s.serialNumber)")
                                    InfoKeyValueRow(key: "총 스캔 매수", value: "\(s.totalScans)매 (양면 \(s.duplexScans) · 단면 \(s.simplexScans))")
                                    if s.pickupRollerCount == 0 && s.retardRollerCount == 0 {
                                        InfoKeyValueRow(key: "롤러 어셈블리 키트", value: "\(s.rollerKitCount) / \(s.rollerKitLifeLimit) (\(String(format: "%.1f%%", s.rollerUsageRatio * 100)))")
                                    } else {
                                        InfoKeyValueRow(key: "픽업 롤러", value: "\(s.pickupRollerCount) / \(s.pickupRollerLifeLimit)")
                                        InfoKeyValueRow(key: "분리 롤러", value: "\(s.retardRollerCount) / \(s.retardRollerLifeLimit)")
                                    }
                                    InfoKeyValueRow(key: "용지 걸림 / 이중급지", value: "\(s.paperJamCount)회 / \(s.ultraSonicDoubleFeedCount)회")
                                } else {
                                    Text("연결된 스캐너에서 아직 상태를 읽지 않았습니다.")
                                        .font(.system(size: sheetScale.labelSize))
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
                                StepperRow(label: "모터 이송 배율", value: $vm.driveFront, range: -40...40)
                            }

                            InspectorCard(title: "전원 및 오염 센서") {
                                StepperRow(label: "절전 대기 시간 (분)", value: $vm.sleepMinutes, range: 1...120)
                                InspectorRow(label: "자동 전원 꺼짐") {
                                    Picker("", selection: $vm.powerOffMinutes) {
                                        Text("끄지 않음").tag(0)
                                        Text("30분").tag(30)
                                        Text("1시간 (60분)").tag(60)
                                        Text("2시간 (120분)").tag(120)
                                        Text("4시간 (240분)").tag(240)
                                        Text("8시간 (480분)").tag(480)
                                        Text("12시간 (720분)").tag(720)
                                    }
                                    .pickerStyle(.menu)
                                }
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
                            InspectorCard(title: "DS-785W ESC/I-2 레지스터 직접 읽기·쓰기") {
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
                                    let isReadOnly = ESCI2RegisterGuide.info(for: vm.customRegisterKey)?.access == .readOnly
                                    HStack(spacing: 6) {
                                        TextField("값", text: $vm.customRegisterValueInput)
                                            .textFieldStyle(.roundedBorder)
                                            .frame(width: 96)
                                            .disabled(isReadOnly)
                                        Button("읽기") { vm.inspectRegister() }
                                        Button("쓰기") { vm.writeCustomRegister() }
                                            .buttonStyle(.borderedProminent)
                                            .disabled(isReadOnly)
                                    }
                                }
                                if !vm.inspectedRegisterSummary.isEmpty {
                                    Text(vm.inspectedRegisterSummary)
                                        .font(.system(size: sheetScale.secondarySize, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .onAppear { vm.loadRegisterKeysIfNeeded() }
                        }
                    }
                    .padding(16)
                }
            }
            .environment(\.uiScale, sheetScale)
        }
        .frame(minWidth: 660, idealWidth: 740, minHeight: 540, idealHeight: 620)
        .background(Color(nsColor: .windowBackgroundColor))
    }
}

struct RegisterGuidePanel: View {
    @Environment(\.uiScale) private var ui
    let key: String

    var body: some View {
        if let info = ESCI2RegisterGuide.info(for: key) {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(info.title)
                        .font(.system(size: ui.labelSize, weight: .semibold))
                    Spacer()
                    Text(info.access.rawValue)
                        .font(.system(size: ui.badgeSize, weight: .semibold))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(Color.secondary.opacity(0.15)))
                }
                Text(info.summary)
                    .font(.system(size: ui.secondarySize))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                InfoKeyValueRow(key: "값 의미", value: info.valueGuide)
                InfoKeyValueRow(key: "앱 기본값", value: info.appDefault)
            }
            .padding(11)
            .background(
                RoundedRectangle(cornerRadius: 8)
                    .fill(Color.secondary.opacity(0.07))
            )
        } else {
            Text("설명이 등록되지 않은 레지스터입니다. '읽기'로 현재값·허용 범위를 확인하세요.")
                .font(.system(size: ui.secondarySize))
                .foregroundStyle(.secondary)
        }
    }
}

struct InfoKeyValueRow: View {
    @Environment(\.uiScale) private var ui
    let key: String
    let value: String

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(key)
                .font(.system(size: ui.labelSize))
                .foregroundStyle(.secondary)
            Spacer(minLength: 12)
            Text(value)
                .font(.system(size: ui.labelSize).monospacedDigit())
                .multilineTextAlignment(.trailing)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct StepperRow: View {
    @Environment(\.uiScale) private var ui
    let label: String
    @Binding var value: Int
    let range: ClosedRange<Int>
    var step: Int = 1

    var body: some View {
        HStack {
            Text(label)
                .font(.system(size: ui.labelSize))
            Spacer()
            Text("\(value)")
                .font(.system(size: ui.labelSize).monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(minWidth: 40, alignment: .trailing)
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
                .font(.title3.weight(.semibold))
            Divider()
            if logs.isEmpty {
                Text("기록된 로그가 없습니다.")
                    .font(.body)
                    .foregroundStyle(.secondary)
                Spacer()
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 5) {
                        ForEach(Array(logs.enumerated()), id: \.offset) { _, line in
                            Text(line)
                                .font(.system(size: 13, design: .monospaced))
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
            }
        }
        .padding(14)
        .background(Color(nsColor: .windowBackgroundColor))
    }
}
