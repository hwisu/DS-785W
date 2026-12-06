import SwiftUI
import AppKit
import DS785WCore

// MARK: - Image Optimization Card (Epson Scan 2 parity + Sensible Defaults + Reactive Typography)

struct ImageOptionsCard: View {
    @ObservedObject var vm: StudioViewModel
    @Environment(\.uiScale) private var ui
    @State private var showAdvanced: Bool

    init(vm: StudioViewModel, initialShowAdvanced: Bool? = nil) {
        self.vm = vm
        let expanded = initialShowAdvanced ?? vm.adjustments.hasNonDefaultAdvancedOptions
        _showAdvanced = State(initialValue: expanded)
    }

    private var adj: ImageAdjustments { vm.adjustments }
    private var grayOutput: Bool { vm.outputColorMode == .grayscale8 || vm.outputColorMode == .mono1 }
    private var pipelineMode: ProcessingPipelineMode { vm.workingPreset.scanParameters.pipelineMode }
    private var isFastMode: Bool { pipelineMode == .scannerHardware }

    var body: some View {
        InspectorCard(title: "이미지 최적화") {
            Button("권장 기본값") {
                vm.resetImageOptionsToSensibleDefault()
            }
            .buttonStyle(.link)
            .font(.system(size: ui.badgeSize, weight: .medium))
            .disabled(adj.isRecommendedDefault(for: pipelineMode))
            .help("현재 스캔 모드의 권장 기본 옵션으로 되돌립니다")
        } content: {
            DocumentTypeChips(vm: vm)

            BeforeAfterStrip(vm: vm)

            Divider()

            OptionPickerRow(vm: vm, label: "배경 제거", compare: .backgroundRemoval,
                            selection: adj.backgroundRemoval, values: ImageAdjustments.Level.allCases,
                            title: { $0 == .off ? "끔" : $0.displayName }) { v in
                vm.updateAdjustments { $0.backgroundRemoval = v }
            }
            OptionPickerRow(vm: vm, label: "텍스트 향상", compare: .textEnhancement,
                            selection: adj.textEnhancement, values: ImageAdjustments.Level.allCases,
                            title: { $0.displayName }) { v in
                vm.updateAdjustments { $0.textEnhancement = v }
            }
            OptionPickerRow(vm: vm, label: "기울기 보정", compare: .deskew,
                            selection: adj.deskew, values: ImageAdjustments.DeskewMode.allCases,
                            title: { $0.displayName }) { v in
                vm.updateAdjustments { $0.deskew = v }
            }
            .help("용지: 용지 네 변 기준으로 바로잡기 · 용지+내용: 글줄 기준까지 함께 보정")

            HStack(spacing: 10) {
                Text("자동 회전")
                    .font(.system(size: ui.labelSize))
                    .frame(width: ui.labelColumnWidth, alignment: .leading)
                Text("글자 방향을 보고 90°·180° 돌림")
                    .font(.system(size: ui.secondarySize))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Toggle("", isOn: Binding(
                    get: { adj.autoRotate },
                    set: { v in vm.updateAdjustments(markCustom: false) { $0.autoRotate = v } }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.regular)
            }
            .frame(minHeight: ui.rowMinHeight)
            .help("거꾸로 넣은 장이나 가로로 인쇄된 페이지를 바로 세웁니다. 글자가 거의 없는 면은 돌리지 않습니다.")

            DisclosureGroup(isExpanded: $showAdvanced) {
                VStack(alignment: .leading, spacing: ui.cardSpacing) {
                    OptionPickerRow(vm: vm, label: "색 제거", compare: .dropout,
                                    selection: adj.dropout, values: ImageAdjustments.ColorChannel.allCases,
                                    title: { $0.displayName }) { v in
                        vm.updateAdjustments { $0.dropout = v; if v != .none { $0.colorEnhance = .none } }
                    }
                    .disabled(!grayOutput)
                    OptionPickerRow(vm: vm, label: "색 강조", compare: .colorEnhance,
                                    selection: adj.colorEnhance, values: ImageAdjustments.ColorChannel.allCases,
                                    title: { $0.displayName }) { v in
                        vm.updateAdjustments { $0.colorEnhance = v; if v != .none { $0.dropout = .none } }
                    }
                    .disabled(!grayOutput)
                    if !grayOutput {
                        Text("색 제거·색 강조는 색상을 '회색조' 또는 '흑백'으로 선택했을 때 사용할 수 있습니다.")
                            .font(.system(size: ui.badgeSize))
                            .foregroundStyle(.secondary)
                    }

                    HStack(spacing: 10) {
                        Text("망점 제거")
                            .font(.system(size: ui.labelSize))
                            .frame(width: ui.labelColumnWidth, alignment: .leading)
                        Text("인쇄 사진의 물결무늬(모아레) 제거")
                            .font(.system(size: ui.secondarySize))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        CompareButton(vm: vm, kind: .descreening)
                        Toggle("", isOn: Binding(
                            get: { adj.descreening },
                            set: { v in vm.updateAdjustments { $0.descreening = v } }
                        ))
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.regular)
                    }
                    .frame(minHeight: ui.rowMinHeight)

                    HStack(spacing: 10) {
                        Text("펀치 구멍")
                            .font(.system(size: ui.labelSize))
                            .frame(width: ui.labelColumnWidth, alignment: .leading)
                        Text("가장자리 펀치 구멍을 종이색으로 메움")
                            .font(.system(size: ui.secondarySize))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        CompareButton(vm: vm, kind: .punchHoles)
                        Toggle("", isOn: Binding(
                            get: { adj.punchHoleRemoval },
                            set: { v in vm.updateAdjustments(markCustom: false) { $0.punchHoleRemoval = v } }
                        ))
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.regular)
                    }
                    .frame(minHeight: ui.rowMinHeight)

                    OptionPickerRow(vm: vm, label: "가장자리 채우기", compare: .edgeFill,
                                    selection: adj.edgeFill, values: ImageAdjustments.EdgeFill.allCases,
                                    title: { $0.displayName }) { v in
                        vm.updateAdjustments { $0.edgeFill = v }
                    }
                    if adj.edgeFill != .none {
                        HStack {
                            Text("채우기 폭")
                                .font(.system(size: ui.labelSize))
                                .frame(width: ui.labelColumnWidth, alignment: .leading)
                            Spacer()
                            Text(String(format: "%.0f mm", adj.edgeFillMm))
                                .font(.system(size: ui.labelSize).monospacedDigit())
                                .foregroundStyle(.secondary)
                            Stepper("", value: Binding(
                                get: { adj.edgeFillMm },
                                set: { v in vm.updateAdjustments { $0.edgeFillMm = v } }
                            ), in: 1...20, step: 1)
                            .labelsHidden()
                        }
                    }

                    if vm.workingPreset.postProcessing.skipBlankPagesSoftware {
                        VStack(alignment: .leading, spacing: 3) {
                            OptionPickerRow(vm: vm, label: "빈 페이지 감도", compare: nil,
                                            selection: adj.blankSensitivity, values: ImageAdjustments.BlankSensitivity.allCases,
                                            title: { $0.displayName }) { v in
                                vm.updateAdjustments(markCustom: false) { $0.blankSensitivity = v }
                            }
                            .help("높을수록 점·얼룩만 있는 면도 빈 페이지로 보고 건너뜁니다")
                            Text(blankSensitivityGuide(adj.blankSensitivity))
                                .font(.system(size: ui.badgeSize))
                                .foregroundStyle(.secondary)
                        }
                    }

                    if vm.outputColorMode == .mono1 || vm.outputColorMode == .autoColor {
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                PlainSliderRow(
                                    label: "흑백 진하기",
                                    valueText: "\(adj.bwThreshold)",
                                    value: Binding(
                                        get: { Double(adj.bwThreshold) },
                                        set: { v in vm.updateAdjustments { $0.bwThreshold = Int(v.rounded()) } }
                                    ),
                                    range: 60...200
                                )
                                CompareButton(vm: vm, kind: .bwThreshold)
                            }
                            Text("낮을수록 배경 잡티가 줄고, 높을수록 흐린 연필·영수증 글씨가 진해집니다.")
                                .font(.system(size: ui.badgeSize))
                                .foregroundStyle(.secondary)
                        }
                    }

                    Divider()
                    ToneSliders(vm: vm)
                }
                .padding(.top, 10)
            } label: {
                HStack(spacing: 6) {
                    Text("고급 옵션 (색 제거·망점·펀치 구멍·가장자리·밝기/대비)")
                        .font(.system(size: ui.labelSize, weight: .medium))
                    if adj.hasNonDefaultAdvancedOptions {
                        Text("적용 중")
                            .font(.system(size: ui.badgeSize, weight: .semibold))
                            .foregroundStyle(Color.accentColor)
                    }
                }
            }
            .onChange(of: adj.hasNonDefaultAdvancedOptions) { active in
                if active { showAdvanced = true }
            }

            if isFastMode && adj.requiresMacProcessing {
                Label("고속 모드: 선택한 보정은 Mac에서 처리됩니다 (페이지당 약 0.05~0.2초 추가).", systemImage: "info.circle")
                    .font(.system(size: ui.badgeSize))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func blankSensitivityGuide(_ sensitivity: ImageAdjustments.BlankSensitivity) -> String {
        switch sensitivity {
        case .low:
            return "낮음: 거의 완전히 하얀 면만 건너뜁니다 (흐린 메모·연필 글씨 보호)."
        case .standard:
            return "보통(권장): 뒷면 비침이나 작은 점만 있는 빈 뒷면을 자동으로 제거합니다."
        case .high:
            return "높음: 얼룩·테두리 그림자·아주 적은 글씨만 있는 면까지 적극적으로 건너뜁니다."
        }
    }
}

// MARK: Document type quick presets

struct DocumentTypeChips: View {
    @ObservedObject var vm: StudioViewModel
    @Environment(\.uiScale) private var ui
    private let types: [ImageAdjustments.DocumentType] = [.original, .text, .mixed, .photo, .form]

    private var recommendedType: ImageAdjustments.DocumentType {
        vm.workingPreset.scanParameters.pipelineMode == .scannerHardware ? .original : .text
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                ForEach(types, id: \.self) { type in
                    let selected = vm.adjustments.documentType == type
                    let isRecommended = (type == recommendedType)
                    Button {
                        vm.applyDocumentType(type)
                    } label: {
                        Text(isRecommended ? "\(type.displayName)·권장" : type.displayName)
                            .font(.system(size: ui.secondarySize, weight: selected ? .semibold : .regular))
                            .lineLimit(1)
                            .minimumScaleFactor(0.82)
                            .padding(.horizontal, 8)
                            .padding(.vertical, max(7, (7 * ui.scale).rounded()))
                            .frame(maxWidth: .infinity)
                            .foregroundStyle(selected ? Color.white : Color.primary)
                            .background(
                                RoundedRectangle(cornerRadius: 7)
                                    .fill(selected ? Color.accentColor : Color.secondary.opacity(0.14))
                            )
                    }
                    .buttonStyle(.plain)
                    .help(type.summary)
                }
            }
            Text(vm.adjustments.documentType.summary)
                .font(.system(size: ui.secondarySize))
                .foregroundStyle(.secondary)
                .lineLimit(2)
        }
    }
}

// MARK: Live before / after

struct BeforeAfterStrip: View {
    @ObservedObject var vm: StudioViewModel
    @Environment(\.uiScale) private var ui

    private var aspectRatio: CGFloat {
        guard let rect = vm.previewFocus.canonicalRect else {
            return CGFloat(OptionPreviewRenderer.sampleWidth) / CGFloat(OptionPreviewRenderer.sampleHeight)
        }
        return rect.width / rect.height
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("예시 원고 전/후 비교")
                    .font(.system(size: ui.secondarySize, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 4)
                Picker("", selection: $vm.previewFocus) {
                    ForEach(PreviewFocusRegion.allCases) { region in
                        Text(region.displayName).tag(region)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.regular)
                .frame(maxWidth: max(260, (280 * ui.scale).rounded()))
                Button("크게 보기") { vm.showPreviewSheet = true }
                    .buttonStyle(.link)
                    .font(.system(size: ui.secondarySize, weight: .medium))
            }

            HStack(spacing: 10) {
                previewTile(vm.previewBefore, caption: "전 · 센서 원본", showWhiteFrame: true)
                Image(systemName: "arrow.right")
                    .font(.system(size: ui.labelSize, weight: .semibold))
                    .foregroundStyle(.secondary)
                previewTile(vm.previewAfter, caption: "후 · 현재 설정", showWhiteFrame: true)
            }
            .contentShape(Rectangle())
            .onTapGesture { vm.showPreviewSheet = true }

            if let metrics = vm.previewMetrics {
                PreviewMetricBadgeRow(badges: metrics.summaryBadges)
            }

            Text("흰 테두리 = 순백(#FFFFFF) 기준 · 실제 스캔 엔진으로 측정한 전/후 변화량")
                .font(.system(size: ui.badgeSize))
                .foregroundStyle(.tertiary)
        }
    }

    private func previewTile(_ image: CGImage?, caption: String, showWhiteFrame: Bool) -> some View {
        let cropped = image.map { OptionPreviewRenderer.crop($0, focus: vm.previewFocus) }
        return VStack(spacing: 4) {
            Group {
                if let cropped {
                    Image(decorative: cropped, scale: 1)
                        .resizable()
                        .interpolation(vm.previewFocus == .fullPage ? .high : .none)
                        .aspectRatio(contentMode: .fit)
                        .padding(showWhiteFrame ? 3 : 0)
                        .background(Color.white)
                        .clipShape(RoundedRectangle(cornerRadius: 5))
                        .overlay(
                            RoundedRectangle(cornerRadius: 5)
                                .strokeBorder(showWhiteFrame ? Color.white : Color.secondary.opacity(0.25), lineWidth: showWhiteFrame ? 2 : 1)
                        )
                } else {
                    RoundedRectangle(cornerRadius: 5)
                        .fill(Color.secondary.opacity(0.1))
                        .aspectRatio(aspectRatio, contentMode: .fit)
                        .overlay(ProgressView().controlSize(.small))
                }
            }
            .frame(maxHeight: ui.previewMaxHeight)
            Text(caption)
                .font(.system(size: ui.badgeSize))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
    }
}

struct PreviewMetricBadgeRow: View {
    @Environment(\.uiScale) private var ui
    let badges: [String]

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(badges, id: \.self) { badge in
                    Text(badge)
                        .font(.system(size: ui.badgeSize, weight: .medium).monospacedDigit())
                        .foregroundStyle(.primary)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(
                            Capsule()
                                .fill(Color.secondary.opacity(0.15))
                        )
                }
            }
        }
    }
}

struct LargePreviewSheet: View {
    @ObservedObject var vm: StudioViewModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        GeometryReader { geo in
            let s = UIScaleMetrics(width: geo.size.width, height: geo.size.height)
            VStack(spacing: 14) {
                HStack(spacing: 12) {
                    Text("전/후 비교 · \(vm.adjustments.documentType.displayName)")
                        .font(.system(size: s.modeTitleSize, weight: .semibold))
                    Spacer()
                    Picker("보기 영역", selection: $vm.previewFocus) {
                        ForEach(PreviewFocusRegion.allCases) { region in
                            Text(region.displayName).tag(region)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .controlSize(.regular)
                    .frame(width: 340)
                    Button("닫기") { dismiss() }
                        .controlSize(.large)
                        .keyboardShortcut(.cancelAction)
                }
                HStack(spacing: 16) {
                    large(vm.previewBefore, "전 · 센서 원본", scale: s)
                    large(vm.previewAfter, "후 · 현재 설정", scale: s)
                }
                if let m = vm.previewMetrics {
                    HStack(spacing: 12) {
                        metricCard("종이 밝기", "\(m.beforePaperLuma) → \(m.afterPaperLuma)", detail: m.paperToneStatus, scale: s)
                        metricCard("뒷면 비침", m.bleedReductionPercent >= 5 ? "-\(m.bleedReductionPercent)%" : "변화 적음", detail: "이면 글자 대비 감소율", scale: s)
                        metricCard("글자 윤곽", "\(m.textContrastChangePercent >= 0 ? "+" : "")\(m.textContrastChangePercent)%", detail: "문자 경계 선명도 변화", scale: s)
                        metricCard("회색 도표 음영", m.colorMode == .mono1 ? "1비트 이진화" : (m.diagramBoxDelta >= 8 ? "유지 (명암차 \(m.diagramBoxDelta))" : "밝게 정리됨"), detail: "교재 회색 박스 보존 여부", scale: s)
                    }
                }
                Text("흰색 외곽 테두리는 순백(#FFFFFF) 기준선입니다. 1:1 확대 보기에서 글자 선명도·뒷면 비침·회색 도표·망점 변화를 픽셀 단위로 확인할 수 있습니다.")
                    .font(.system(size: s.secondarySize))
                    .foregroundStyle(.secondary)
            }
            .padding(20)
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .frame(minWidth: 980, idealWidth: 1240, minHeight: 620, idealHeight: 700)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private func large(_ image: CGImage?, _ caption: String, scale s: UIScaleMetrics) -> some View {
        let cropped = image.map { OptionPreviewRenderer.crop($0, focus: vm.previewFocus) }
        return VStack(spacing: 6) {
            Group {
                if let cropped {
                    Image(decorative: cropped, scale: 1)
                        .resizable()
                        .interpolation(vm.previewFocus == .fullPage ? .high : .none)
                        .aspectRatio(contentMode: .fit)
                        .padding(4)
                        .background(Color.white)
                        .border(Color.white, width: 2)
                } else {
                    ProgressView()
                }
            }
            Text(caption)
                .font(.system(size: s.labelSize))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func metricCard(_ title: String, _ value: String, detail: String, scale s: UIScaleMetrics) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.system(size: s.badgeSize)).foregroundStyle(.secondary)
            Text(value).font(.system(size: s.labelSize, weight: .semibold).monospacedDigit())
            Text(detail).font(.system(size: s.badgeSize)).foregroundStyle(.tertiary).lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.11)))
    }
}

// MARK: Generic option row with segmented picker + compare button

struct OptionPickerRow<Value: Hashable>: View {
    @ObservedObject var vm: StudioViewModel
    @Environment(\.uiScale) private var ui
    let label: String
    let compare: CompareKind?
    let selection: Value
    let values: [Value]
    let title: (Value) -> String
    let onSelect: (Value) -> Void

    var body: some View {
        HStack(spacing: 8) {
            Text(label)
                .font(.system(size: ui.labelSize))
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .frame(width: ui.labelColumnWidth, alignment: .leading)
            Picker("", selection: Binding(get: { selection }, set: { onSelect($0) })) {
                ForEach(values, id: \.self) { v in
                    Text(title(v)).tag(v)
                }
            }
            .pickerStyle(.segmented)
            .controlSize(ui.primaryControlSize)
            .labelsHidden()
            if let compare {
                CompareButton(vm: vm, kind: compare)
            } else {
                Color.clear.frame(width: 26, height: 1)
            }
        }
        .frame(minHeight: ui.rowMinHeight)
    }
}

// MARK: Side-by-side comparison of every value of one option

enum CompareKind: String, Identifiable {
    case backgroundRemoval, textEnhancement, deskew, dropout, colorEnhance, descreening, edgeFill, bwThreshold, punchHoles, gamma, colorMode
    var id: String { rawValue }

    var title: String {
        switch self {
        case .punchHoles: return "펀치 구멍 제거"
        case .backgroundRemoval: return "배경 제거"
        case .textEnhancement: return "텍스트 향상"
        case .deskew: return "기울기 보정"
        case .dropout: return "색 제거 (드롭아웃)"
        case .colorEnhance: return "색 강조"
        case .descreening: return "망점 제거"
        case .edgeFill: return "가장자리 채우기"
        case .bwThreshold: return "흑백 진하기 (임계값)"
        case .gamma: return "감마 (중간톤 밝기)"
        case .colorMode: return "색상 모드"
        }
    }

    var explanation: String {
        switch self {
        case .punchHoles: return "가장자리 30mm 안의 둥근 펀치 구멍(지름 4~10mm)을 찾아 주변 종이색으로 채웁니다. 도장·글자는 건드리지 않습니다."
        case .backgroundRemoval: return "누런 종이·조명 얼룩·뒷면 비침을 흰 배경으로 정리합니다."
        case .textEnhancement: return "흐린 글자 윤곽을 선명하게 합니다. 높음은 작은 글씨에 유리하지만 사진 노이즈가 늘 수 있습니다."
        case .deskew: return "비뚤어지게 들어간 종이를 똑바로 세웁니다. '용지'는 종이 테두리 기준, '용지+내용'은 인쇄된 글줄 방향까지 함께 바로잡습니다."
        case .dropout: return "선택한 색(빨간 서식 칸·도장 등)을 지우고 나머지 글씨만 남깁니다. 회색조·흑백 전용."
        case .colorEnhance: return "선택한 색을 진하게 남깁니다 (빨간 펜 첨삭·도장 강조). 회색조·흑백 전용."
        case .descreening: return "인쇄물 사진의 망점이 만드는 물결무늬를 없앱니다. 글자가 약간 부드러워집니다."
        case .edgeFill: return "가장자리의 그림자·구멍 자국을 단색으로 덮습니다."
        case .bwThreshold: return "흰 배경과 검은 글씨를 가르는 기준값입니다. 낮을수록 배경 잡티가 줄고, 높을수록 흐린 연필·영수증 글씨가 진해집니다."
        case .gamma: return "가장 밝은 흰색과 가장 어두운 검은색은 유지하면서 중간톤(회색 음영·연필 글씨·사진 명암)만 밝히거나 어둡게 조절합니다."
        case .colorMode: return "문서 성격에 맞는 색상 저장 방식입니다. '자동'은 페이지마다 컬러·회색조·흑백을 스스로 구분해 용량과 화질을 모두 잡습니다."
        }
    }

    var recommendedFocus: PreviewFocusRegion {
        switch self {
        case .textEnhancement, .bwThreshold:
            return .textAndBleed
        case .descreening, .gamma:
            return .diagramAndHalftone
        case .backgroundRemoval, .deskew, .dropout, .colorEnhance, .edgeFill, .punchHoles, .colorMode:
            return .fullPage
        }
    }

    var supportsFocusCrop: Bool {
        self != .deskew
    }

    /// Short per-candidate guidance + measured pixel effect line shown below each comparison tile.
    func levelHint(label: String, metrics: OptionPreviewMetrics?) -> String {
        switch self {
        case .backgroundRemoval:
            switch label {
            case "끔":
                let luma = metrics.map { "종이 \($0.afterPaperLuma)" } ?? "원본 유지"
                return "\(luma) · 종이·도표 색 그대로"
            case "표준":
                let bleed = metrics.map { "비침 -\(max(0, $0.bleedReductionPercent))%" } ?? ""
                return "순백 + 회색 도표 유지 · \(bleed)"
            default:
                let bleed = metrics.map { "비침 -\(max(0, $0.bleedReductionPercent))%" } ?? ""
                return "심한 뒷면 비침·변색 강력 제거 · \(bleed)"
            }
        case .textEnhancement:
            let sharp = metrics.map { "윤곽 \($0.textContrastChangePercent >= 0 ? "+" : "")\($0.textContrastChangePercent)%" } ?? ""
            switch label {
            case "끔": return "기본 윤곽 (\(sharp))"
            case "표준": return "책·일반 문서 권장 (\(sharp))"
            default: return "작은 각주·흐린 글씨 강화 (\(sharp))"
            }
        case .deskew:
            switch label {
            case "끔": return "원본 기울기 그대로 유지"
            case "용지": return "종이 테두리 기준으로 수평 맞춤"
            default: return "종이 테두리 + 인쇄된 글줄까지 정밀 보정"
            }
        case .descreening:
            let drop = metrics.map { "망점 거칠기 -\(max(0, $0.halftoneReductionPercent))%" } ?? ""
            return label == "켬" ? "물결무늬 완화 (\(drop))" : "원본 디테일 유지"
        case .punchHoles:
            return label == "켬" ? "가장자리 펀치 구멍 자동 복원" : "원본 그대로 유지"
        case .dropout:
            return label == "없음" ? "모든 색 회색조 변환" : "\(label) 서식선·도장 제거"
        case .colorEnhance:
            return label == "없음" ? "일반 휘도 변환" : "\(label) 펜·도장 진하게 강조"
        case .edgeFill:
            return label == "없음" ? "테두리 원본 유지" : "가장자리 \(label)으로 정리"
        case .bwThreshold:
            return "진하기 \(label) (높을수록 흐린 글씨 진하게)"
        case .gamma:
            switch label {
            case "0.75": return "중간톤 어둡게 · 흐린 연필·도표 진하게"
            case "1.00": return "표준 중간톤 (원본 균형)"
            default: return "중간톤 밝게 · 어두운 사진·그림자 환하게"
            }
        case .colorMode:
            switch label {
            case "자동": return "페이지별 컬러·회색·흑백 자동 분리 (권장)"
            case "컬러": return "도장·형광펜·사진 색 그대로 보존"
            case "회색조": return "흑백 농담·도표 음영 유지 (용량 절약)"
            default: return "순수 흑백 문서 · 파일 용량 최소화"
            }
        }
    }

    static let colorModeChoices: [(label: String, mode: ScanColorMode)] = [
        ("자동", .autoColor),
        ("컬러", .color24),
        ("회색조", .grayscale8),
        ("흑백", .mono1)
    ]

    /// Candidate settings: one per option value, all other options unchanged.
    func candidates(from base: ImageAdjustments) -> [(String, ImageAdjustments)] {
        func with(_ m: (inout ImageAdjustments) -> Void) -> ImageAdjustments {
            var a = base
            m(&a)
            a.documentType = .custom
            return a
        }
        switch self {
        case .punchHoles:
            return [("끔", with { $0.punchHoleRemoval = false }), ("켬", with { $0.punchHoleRemoval = true })]
        case .backgroundRemoval:
            return ImageAdjustments.Level.allCases.map { v in (v.displayName, with { $0.backgroundRemoval = v }) }
        case .textEnhancement:
            return ImageAdjustments.Level.allCases.map { v in (v.displayName, with { $0.textEnhancement = v }) }
        case .deskew:
            return ImageAdjustments.DeskewMode.allCases.map { v in (v.displayName, with { $0.deskew = v }) }
        case .dropout:
            return ImageAdjustments.ColorChannel.allCases.map { v in (v.displayName, with { $0.dropout = v; $0.colorEnhance = .none }) }
        case .colorEnhance:
            return ImageAdjustments.ColorChannel.allCases.map { v in (v.displayName, with { $0.colorEnhance = v; $0.dropout = .none }) }
        case .descreening:
            return [("끔", with { $0.descreening = false }), ("켬", with { $0.descreening = true })]
        case .edgeFill:
            return ImageAdjustments.EdgeFill.allCases.map { v in (v.displayName, with { $0.edgeFill = v }) }
        case .bwThreshold:
            return [96, 128, 160].map { t in ("\(t)", with { $0.bwThreshold = t }) }
        case .gamma:
            return [0.75, 1.00, 1.45].map { g in (String(format: "%.2f", g), with { $0.gamma = g }) }
        case .colorMode:
            return Self.colorModeChoices.map { ($0.label, base) }
        }
    }
}

struct CompareButton: View {
    @ObservedObject var vm: StudioViewModel
    @Environment(\.uiScale) private var ui
    let kind: CompareKind
    @State private var show = false

    var body: some View {
        Button {
            show = true
        } label: {
            Image(systemName: "eye")
                .font(.system(size: ui.secondarySize))
        }
        .buttonStyle(.borderless)
        .frame(width: 26)
        .help("\(kind.title): 값별 전/후 비교")
        .popover(isPresented: $show, arrowEdge: .trailing) {
            OptionComparePopover(vm: vm, kind: kind, dismiss: { show = false })
        }
    }
}

struct OptionComparePopover: View {
    @ObservedObject var vm: StudioViewModel
    @Environment(\.uiScale) private var ui
    let kind: CompareKind
    let dismiss: () -> Void
    @State private var variants: [(image: CGImage, metrics: OptionPreviewMetrics)] = []
    @State private var focus: PreviewFocusRegion

    init(vm: StudioViewModel, kind: CompareKind, dismiss: @escaping () -> Void) {
        self.vm = vm
        self.kind = kind
        self.dismiss = dismiss
        _focus = State(initialValue: kind.recommendedFocus)
    }

    var body: some View {
        let candidates = kind.candidates(from: vm.adjustments)
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Text(kind.title).font(.system(size: ui.modeTitleSize, weight: .semibold))
                Spacer()
                if kind.supportsFocusCrop {
                    Picker("영역", selection: $focus) {
                        ForEach(PreviewFocusRegion.allCases) { r in
                            Text(r.displayName).tag(r)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .controlSize(.regular)
                    .frame(width: 280)
                }
            }
            Text(kind.explanation)
                .font(.system(size: ui.secondarySize))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(alignment: .top, spacing: 12) {
                ForEach(Array(candidates.enumerated()), id: \.offset) { idx, item in
                    let isCurrent: Bool = {
                        if kind == .colorMode, idx < CompareKind.colorModeChoices.count {
                            return CompareKind.colorModeChoices[idx].mode == vm.outputColorMode
                        }
                        return item.1.normalizedForCompare == vm.adjustments.normalizedForCompare
                    }()
                    let variant = idx < variants.count ? variants[idx] : nil
                    let activeFocus: PreviewFocusRegion = kind.supportsFocusCrop ? focus : .fullPage
                    let cropped = variant.map { OptionPreviewRenderer.crop($0.image, focus: activeFocus) }
                    let tileWidth: CGFloat = candidates.count >= 4 ? 210 : 260
                    let tileHeight: CGFloat = candidates.count >= 4 ? 148 : 176
                    Button {
                        if kind == .colorMode, idx < CompareKind.colorModeChoices.count {
                            vm.setColorMode(CompareKind.colorModeChoices[idx].mode)
                        } else {
                            vm.updateAdjustments { $0 = item.1 }
                        }
                        dismiss()
                    } label: {
                        VStack(spacing: 6) {
                            Group {
                                if let cropped {
                                    Image(decorative: cropped, scale: 1)
                                        .resizable()
                                        .interpolation(activeFocus == .fullPage ? .high : .none)
                                        .aspectRatio(contentMode: .fit)
                                        .padding(3)
                                        .background(Color.white)
                                        .clipShape(RoundedRectangle(cornerRadius: 5))
                                } else {
                                    RoundedRectangle(cornerRadius: 5)
                                        .fill(Color.secondary.opacity(0.1))
                                        .overlay(ProgressView().controlSize(.small))
                                }
                            }
                            .frame(width: tileWidth, height: tileHeight)
                            .overlay(
                                RoundedRectangle(cornerRadius: 5)
                                    .stroke(isCurrent ? Color.accentColor : Color.white, lineWidth: isCurrent ? 2.5 : 1.5)
                            )
                            Text(isCurrent ? "\(item.0) · 현재" : item.0)
                                .font(.system(size: ui.labelSize, weight: isCurrent ? .semibold : .regular))
                            Text(kind.levelHint(label: item.0, metrics: variant?.metrics))
                                .font(.system(size: ui.badgeSize).monospacedDigit())
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                                .frame(width: tileWidth - 4)
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
            Text("흰 테두리 = 순백(#FFFFFF) 기준 · 이미지를 누르면 해당 값으로 적용됩니다.")
                .font(.system(size: ui.badgeSize))
                .foregroundStyle(.tertiary)
        }
        .padding(16)
        .task {
            switch kind {
            case .deskew:
                let baseAdj = vm.adjustments
                let mode = vm.outputColorMode
                let pipe = vm.workingPreset.scanParameters.pipelineMode
                variants = await Task.detached(priority: .userInitiated) {
                    let rendered = OptionPreviewRenderer.render(baseAdj, colorMode: mode, pipelineMode: pipe)
                    let before = OptionPreviewRenderer.renderOriginal(colorMode: mode)
                    let m = OptionPreviewRenderer.measureMetrics(before: before, after: rendered, adjustments: baseAdj, colorMode: mode, pipelineMode: pipe)
                    return [
                        (OptionPreviewRenderer.renderSkewedSample(angleDegrees: 3.4, innerTiltDegrees: 0.0, source: rendered), m),
                        (OptionPreviewRenderer.renderSkewedSample(angleDegrees: 0.0, innerTiltDegrees: 1.6, source: rendered), m),
                        (OptionPreviewRenderer.renderSkewedSample(angleDegrees: 0.0, innerTiltDegrees: 0.0, source: rendered), m)
                    ]
                }.value
            case .colorMode:
                let baseAdj = vm.adjustments
                let pipe = vm.workingPreset.scanParameters.pipelineMode
                variants = await Task.detached(priority: .userInitiated) {
                    CompareKind.colorModeChoices.map { choice in
                        let before = OptionPreviewRenderer.renderOriginal(colorMode: choice.mode)
                        let after = OptionPreviewRenderer.render(baseAdj, colorMode: choice.mode, pipelineMode: pipe)
                        let metrics = OptionPreviewRenderer.measureMetrics(before: before, after: after, adjustments: baseAdj, colorMode: choice.mode, pipelineMode: pipe)
                        return (after, metrics)
                    }
                }.value
            default:
                variants = await vm.renderVariants(candidates.map(\.1))
            }
        }
    }
}

private extension ImageAdjustments {
    /// Equality ignoring the document-type label (used to highlight the current value).
    var normalizedForCompare: ImageAdjustments {
        var a = self
        a.documentType = .custom
        return a
    }
}

// MARK: Brightness / contrast / gamma

/// Compact slider row without tick marks (values are rounded in the binding).
struct PlainSliderRow: View {
    @Environment(\.uiScale) private var ui
    let label: String
    let valueText: String
    @Binding var value: Double
    let range: ClosedRange<Double>

    var body: some View {
        HStack(spacing: 10) {
            Text(label)
                .font(.system(size: ui.labelSize))
                .frame(width: ui.labelColumnWidth, alignment: .leading)
            Slider(value: $value, in: range)
                .labelsHidden()
                .controlSize(.regular)
            Text(valueText)
                .font(.system(size: ui.secondarySize).monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 44, alignment: .trailing)
        }
        .frame(minHeight: ui.rowMinHeight)
    }
}

struct ToneSliders: View {
    @ObservedObject var vm: StudioViewModel
    @Environment(\.uiScale) private var ui

    var body: some View {
        let adj = vm.adjustments
        VStack(alignment: .leading, spacing: ui.cardSpacing) {
            HStack {
                Text("밝기 · 대비 · 감마")
                    .font(.system(size: ui.labelSize, weight: .semibold))
                Spacer()
                Button("초기화") { vm.resetToneAdjustments() }
                    .controlSize(.regular)
                    .disabled(!adj.hasToneCurve)
            }
            HStack(spacing: 6) {
                PlainSliderRow(
                    label: "밝기",
                    valueText: adj.brightness > 0 ? "+\(adj.brightness)" : "\(adj.brightness)",
                    value: Binding(get: { Double(adj.brightness) }, set: { v in vm.updateAdjustments { $0.brightness = Int((v / 5).rounded() * 5) } }),
                    range: -100...100
                )
                Color.clear.frame(width: 26, height: 1)
            }
            HStack(spacing: 6) {
                PlainSliderRow(
                    label: "대비",
                    valueText: adj.contrast > 0 ? "+\(adj.contrast)" : "\(adj.contrast)",
                    value: Binding(get: { Double(adj.contrast) }, set: { v in vm.updateAdjustments { $0.contrast = Int((v / 5).rounded() * 5) } }),
                    range: -100...100
                )
                Color.clear.frame(width: 26, height: 1)
            }
            HStack(spacing: 6) {
                PlainSliderRow(
                    label: "감마 (중간톤)",
                    valueText: String(format: "%.2f", adj.gamma),
                    value: Binding(get: { adj.gamma }, set: { v in vm.updateAdjustments { $0.gamma = (v * 20).rounded() / 20 } }),
                    range: 0.5...2.5
                )
                CompareButton(vm: vm, kind: .gamma)
            }
            Text("감마는 흰색·검은색은 유지하고 중간 밝기(회색·연필·사진 명암)만 조절합니다 · 위 '전/후' 미리보기에 바로 반영됩니다.")
                .font(.system(size: ui.badgeSize))
                .foregroundStyle(.tertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
