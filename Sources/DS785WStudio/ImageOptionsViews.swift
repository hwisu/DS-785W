import SwiftUI
import AppKit
import DS785WCore

// MARK: - Image Optimization Card (Epson Scan 2 options, compact)

struct ImageOptionsCard: View {
    @ObservedObject var vm: StudioViewModel
    @State private var showAdvanced: Bool

    init(vm: StudioViewModel, initialShowAdvanced: Bool = true) {
        self.vm = vm
        _showAdvanced = State(initialValue: initialShowAdvanced)
    }

    private var adj: ImageAdjustments { vm.adjustments }
    private var grayOutput: Bool { vm.outputColorMode == .grayscale8 || vm.outputColorMode == .mono1 }
    private var isFastMode: Bool { vm.workingPreset.scanParameters.pipelineMode == .scannerHardware }

    var body: some View {
        InspectorCard(title: "이미지 최적화") {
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
            OptionPickerRow(vm: vm, label: "기울기 보정", compare: nil,
                            selection: adj.deskew, values: ImageAdjustments.DeskewMode.allCases,
                            title: { $0.displayName }) { v in
                vm.updateAdjustments { $0.deskew = v }
            }
            .help("용지: 용지 네 변 기준으로 바로잡기 · 용지+내용: 글줄 기준까지 함께 보정")

            HStack(spacing: 8) {
                Text("자동 회전")
                    .font(.callout)
                    .frame(width: 84, alignment: .leading)
                Text("글자 방향을 보고 90°·180° 돌림")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Toggle("", isOn: Binding(
                    get: { adj.autoRotate },
                    set: { v in vm.updateAdjustments(markCustom: false) { $0.autoRotate = v } }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
            }
            .help("거꾸로 넣은 장이나 가로로 인쇄된 페이지를 바로 세웁니다. 글자가 거의 없는 면은 돌리지 않습니다.")

            DisclosureGroup(isExpanded: $showAdvanced) {
                VStack(alignment: .leading, spacing: 8) {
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
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }

                    HStack(spacing: 8) {
                        Text("망점 제거")
                            .font(.callout)
                            .frame(width: 84, alignment: .leading)
                        Text("인쇄 사진의 물결무늬(모아레) 제거")
                            .font(.caption)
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
                        .controlSize(.small)
                    }

                    HStack(spacing: 8) {
                        Text("펀치 구멍")
                            .font(.callout)
                            .frame(width: 84, alignment: .leading)
                        Text("가장자리 펀치 구멍을 종이색으로 메움")
                            .font(.caption)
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
                        .controlSize(.small)
                    }

                    OptionPickerRow(vm: vm, label: "가장자리 채우기", compare: .edgeFill,
                                    selection: adj.edgeFill, values: ImageAdjustments.EdgeFill.allCases,
                                    title: { $0.displayName }) { v in
                        vm.updateAdjustments { $0.edgeFill = v }
                    }
                    if adj.edgeFill != .none {
                        HStack {
                            Text("채우기 폭")
                                .font(.callout)
                                .frame(width: 84, alignment: .leading)
                            Spacer()
                            Text(String(format: "%.0f mm", adj.edgeFillMm))
                                .font(.callout.monospacedDigit())
                                .foregroundStyle(.secondary)
                            Stepper("", value: Binding(
                                get: { adj.edgeFillMm },
                                set: { v in vm.updateAdjustments { $0.edgeFillMm = v } }
                            ), in: 1...20, step: 1)
                            .labelsHidden()
                        }
                    }

                    if vm.workingPreset.postProcessing.skipBlankPagesSoftware {
                        OptionPickerRow(vm: vm, label: "빈 페이지 감도", compare: nil,
                                        selection: adj.blankSensitivity, values: ImageAdjustments.BlankSensitivity.allCases,
                                        title: { $0.displayName }) { v in
                            vm.updateAdjustments(markCustom: false) { $0.blankSensitivity = v }
                        }
                        .help("높을수록 점·얼룩만 있는 면도 빈 페이지로 보고 건너뜁니다")
                    }

                    if vm.outputColorMode == .mono1 {
                        HStack(spacing: 6) {
                            PlainSliderRow(
                                label: "흑백 임계값",
                                valueText: "\(adj.bwThreshold)",
                                value: Binding(
                                    get: { Double(adj.bwThreshold) },
                                    set: { v in vm.updateAdjustments { $0.bwThreshold = Int(v.rounded()) } }
                                ),
                                range: 60...200
                            )
                            CompareButton(vm: vm, kind: .bwThreshold)
                        }
                    }

                    Divider()
                    ToneSliders(vm: vm)
                }
                .padding(.top, 8)
            } label: {
                Text("고급 옵션 (색 제거·망점·펀치 구멍·가장자리·밝기/대비)")
                    .font(.callout)
            }

            if isFastMode && adj.requiresMacProcessing {
                Label("고속 모드: 선택한 보정은 Mac에서 처리됩니다 (페이지당 약 0.05~0.2초 추가).", systemImage: "info.circle")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

// MARK: Document type quick presets

struct DocumentTypeChips: View {
    @ObservedObject var vm: StudioViewModel
    private let types: [ImageAdjustments.DocumentType] = [.original, .text, .mixed, .photo, .form]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 5) {
                ForEach(types, id: \.self) { type in
                    let selected = vm.adjustments.documentType == type
                    Button {
                        vm.applyDocumentType(type)
                    } label: {
                        Text(type.displayName)
                            .font(.caption.weight(selected ? .semibold : .regular))
                            .lineLimit(1)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .frame(maxWidth: .infinity)
                            .foregroundStyle(selected ? Color.white : Color.primary)
                            .background(
                                RoundedRectangle(cornerRadius: 6)
                                    .fill(selected ? Color.accentColor : Color.secondary.opacity(0.12))
                            )
                    }
                    .buttonStyle(.plain)
                    .help(type.summary)
                }
            }
            Text(vm.adjustments.documentType.summary)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(2)
        }
    }
}

// MARK: Live before / after

struct BeforeAfterStrip: View {
    @ObservedObject var vm: StudioViewModel

    private var aspectRatio: CGFloat {
        guard let rect = vm.previewFocus.canonicalRect else {
            return CGFloat(OptionPreviewRenderer.sampleWidth) / CGFloat(OptionPreviewRenderer.sampleHeight)
        }
        return rect.width / rect.height
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text("예시 원고 전/후 비교")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 4)
                Picker("", selection: $vm.previewFocus) {
                    ForEach(PreviewFocusRegion.allCases) { region in
                        Text(region.displayName).tag(region)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.mini)
                .frame(maxWidth: 255)
                Button("크게 보기") { vm.showPreviewSheet = true }
                    .buttonStyle(.link)
                    .font(.caption)
            }

            HStack(spacing: 8) {
                previewTile(vm.previewBefore, caption: "전 · 센서 원본", showWhiteFrame: true)
                Image(systemName: "arrow.right")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                previewTile(vm.previewAfter, caption: "후 · 현재 설정", showWhiteFrame: true)
            }
            .contentShape(Rectangle())
            .onTapGesture { vm.showPreviewSheet = true }

            if let metrics = vm.previewMetrics {
                PreviewMetricBadgeRow(badges: metrics.summaryBadges)
            }

            Text("흰 테두리 = 순백(#FFFFFF) 기준 · 실제 스캔 엔진으로 측정한 전/후 변화량")
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
    }

    private func previewTile(_ image: CGImage?, caption: String, showWhiteFrame: Bool) -> some View {
        let cropped = image.map { OptionPreviewRenderer.crop($0, focus: vm.previewFocus) }
        return VStack(spacing: 3) {
            Group {
                if let cropped {
                    Image(decorative: cropped, scale: 1)
                        .resizable()
                        .interpolation(vm.previewFocus == .fullPage ? .high : .none)
                        .aspectRatio(contentMode: .fit)
                        .padding(showWhiteFrame ? 3 : 0)
                        .background(Color.white)
                        .clipShape(RoundedRectangle(cornerRadius: 4))
                        .overlay(
                            RoundedRectangle(cornerRadius: 4)
                                .strokeBorder(showWhiteFrame ? Color.white : Color.secondary.opacity(0.25), lineWidth: showWhiteFrame ? 2 : 1)
                        )
                } else {
                    RoundedRectangle(cornerRadius: 4)
                        .fill(Color.secondary.opacity(0.1))
                        .aspectRatio(aspectRatio, contentMode: .fit)
                        .overlay(ProgressView().controlSize(.small))
                }
            }
            .frame(maxHeight: 164)
            Text(caption)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
    }
}

struct PreviewMetricBadgeRow: View {
    let badges: [String]

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 5) {
                ForEach(badges, id: \.self) { badge in
                    Text(badge)
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.primary)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(
                            Capsule()
                                .fill(Color.secondary.opacity(0.14))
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
        VStack(spacing: 12) {
            HStack(spacing: 10) {
                Text("전/후 비교 · \(vm.adjustments.documentType.displayName)")
                    .font(.headline)
                Spacer()
                Picker("보기 영역", selection: $vm.previewFocus) {
                    ForEach(PreviewFocusRegion.allCases) { region in
                        Text(region.displayName).tag(region)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 280)
                Button("닫기") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            HStack(spacing: 14) {
                large(vm.previewBefore, "전 · 센서 원본")
                large(vm.previewAfter, "후 · 현재 설정")
            }
            if let m = vm.previewMetrics {
                HStack(spacing: 12) {
                    metricCard("종이 밝기", "\(m.beforePaperLuma) → \(m.afterPaperLuma)", detail: m.paperToneStatus)
                    metricCard("뒷면 비침", m.bleedReductionPercent >= 5 ? "-\(m.bleedReductionPercent)%" : "변화 적음", detail: "이면 글자 대비 감소율")
                    metricCard("글자 윤곽", "\(m.textContrastChangePercent >= 0 ? "+" : "")\(m.textContrastChangePercent)%", detail: "문자 경계 선명도 변화")
                    metricCard("회색 도표 음영", m.colorMode == .mono1 ? "1비트 이진화" : (m.diagramBoxDelta >= 8 ? "유지 (명암차 \(m.diagramBoxDelta))" : "밝게 정리됨"), detail: "교재 회색 박스 보존 여부")
                }
            }
            Text("흰색 외곽 테두리는 순백(#FFFFFF) 기준선입니다. 1:1 확대 보기에서 글자 선명도·뒷면 비침·회색 도표·망점 변화를 픽셀 단위로 확인할 수 있습니다.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(18)
        .frame(width: 1180, height: 620)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private func large(_ image: CGImage?, _ caption: String) -> some View {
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
            Text(caption).font(.callout).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func metricCard(_ title: String, _ value: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption2).foregroundStyle(.secondary)
            Text(value).font(.callout.weight(.semibold).monospacedDigit())
            Text(detail).font(.caption2).foregroundStyle(.tertiary).lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(RoundedRectangle(cornerRadius: 7).fill(Color.secondary.opacity(0.10)))
    }
}

// MARK: Generic option row with segmented picker + compare button

struct OptionPickerRow<Value: Hashable>: View {
    @ObservedObject var vm: StudioViewModel
    let label: String
    let compare: CompareKind?
    let selection: Value
    let values: [Value]
    let title: (Value) -> String
    let onSelect: (Value) -> Void

    var body: some View {
        HStack(spacing: 6) {
            Text(label)
                .font(.callout)
                .lineLimit(1)
                .frame(width: 84, alignment: .leading)
            Picker("", selection: Binding(get: { selection }, set: { onSelect($0) })) {
                ForEach(values, id: \.self) { v in
                    Text(title(v)).tag(v)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            if let compare {
                CompareButton(vm: vm, kind: compare)
            } else {
                Color.clear.frame(width: 22, height: 1)
            }
        }
        .frame(minHeight: 24)
    }
}

// MARK: Side-by-side comparison of every value of one option

enum CompareKind: String, Identifiable {
    case backgroundRemoval, textEnhancement, dropout, colorEnhance, descreening, edgeFill, bwThreshold, punchHoles
    var id: String { rawValue }

    var title: String {
        switch self {
        case .punchHoles: return "펀치 구멍 제거"
        case .backgroundRemoval: return "배경 제거"
        case .textEnhancement: return "텍스트 향상"
        case .dropout: return "색 제거 (드롭아웃)"
        case .colorEnhance: return "색 강조"
        case .descreening: return "망점 제거"
        case .edgeFill: return "가장자리 채우기"
        case .bwThreshold: return "흑백 임계값"
        }
    }

    var explanation: String {
        switch self {
        case .punchHoles: return "가장자리 30mm 안의 둥근 펀치 구멍(지름 4~10mm)을 찾아 주변 종이색으로 채웁니다. 도장·글자는 건드리지 않습니다."
        case .backgroundRemoval: return "누런 종이·조명 얼룩·뒷면 비침을 흰 배경으로 정리합니다."
        case .textEnhancement: return "흐린 글자 윤곽을 선명하게 합니다. 높음은 작은 글씨에 유리하지만 사진 노이즈가 늘 수 있습니다."
        case .dropout: return "선택한 색(빨간 서식 칸·도장 등)을 지우고 나머지 글씨만 남깁니다. 회색조·흑백 전용."
        case .colorEnhance: return "선택한 색을 진하게 남깁니다 (빨간 펜 첨삭·도장 강조). 회색조·흑백 전용."
        case .descreening: return "인쇄물 사진의 망점이 만드는 물결무늬를 없앱니다. 글자가 약간 부드러워집니다."
        case .edgeFill: return "가장자리의 그림자·구멍 자국을 단색으로 덮습니다."
        case .bwThreshold: return "낮을수록 흐린 글자가 사라지고, 높을수록 배경 얼룩까지 검게 남습니다."
        }
    }

    var recommendedFocus: PreviewFocusRegion {
        switch self {
        case .textEnhancement, .bwThreshold:
            return .textAndBleed
        case .descreening:
            return .diagramAndHalftone
        case .backgroundRemoval, .dropout, .colorEnhance, .edgeFill, .punchHoles:
            return .fullPage
        }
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
            return "임계값 \(label) (높을수록 진하게)"
        }
    }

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
        }
    }
}

struct CompareButton: View {
    @ObservedObject var vm: StudioViewModel
    let kind: CompareKind
    @State private var show = false

    var body: some View {
        Button {
            show = true
        } label: {
            Image(systemName: "eye")
                .font(.caption)
        }
        .buttonStyle(.borderless)
        .frame(width: 22)
        .help("\(kind.title): 값별 전/후 비교")
        .popover(isPresented: $show, arrowEdge: .trailing) {
            OptionComparePopover(vm: vm, kind: kind, dismiss: { show = false })
        }
    }
}

struct OptionComparePopover: View {
    @ObservedObject var vm: StudioViewModel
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
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text(kind.title).font(.headline)
                Spacer()
                Picker("영역", selection: $focus) {
                    ForEach(PreviewFocusRegion.allCases) { r in
                        Text(r.displayName).tag(r)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.mini)
                .frame(width: 245)
            }
            Text(kind.explanation)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(alignment: .top, spacing: 10) {
                ForEach(Array(candidates.enumerated()), id: \.offset) { idx, item in
                    let isCurrent = item.1.normalizedForCompare == vm.adjustments.normalizedForCompare
                    let variant = idx < variants.count ? variants[idx] : nil
                    let cropped = variant.map { OptionPreviewRenderer.crop($0.image, focus: focus) }
                    Button {
                        vm.updateAdjustments { $0 = item.1 }
                        dismiss()
                    } label: {
                        VStack(spacing: 4) {
                            ZStack {
                                RoundedRectangle(cornerRadius: 5).fill(Color.white)
                                if let cropped {
                                    Image(decorative: cropped, scale: 1)
                                        .resizable()
                                        .interpolation(focus == .fullPage ? .high : .none)
                                        .aspectRatio(contentMode: .fit)
                                        .padding(3)
                                } else {
                                    ProgressView().controlSize(.small)
                                }
                            }
                            .frame(width: 240, height: 162)
                            .overlay(
                                RoundedRectangle(cornerRadius: 5)
                                    .stroke(isCurrent ? Color.accentColor : Color.white, lineWidth: isCurrent ? 2.5 : 1.5)
                            )
                            Text(isCurrent ? "\(item.0) · 현재" : item.0)
                                .font(.callout.weight(isCurrent ? .semibold : .regular))
                            Text(kind.levelHint(label: item.0, metrics: variant?.metrics))
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                                .frame(width: 236)
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
            Text("흰 테두리 = 순백(#FFFFFF) 기준 · 이미지를 누르면 해당 값으로 적용됩니다.")
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
        .padding(14)
        .task {
            variants = await vm.renderVariants(candidates.map(\.1))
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
    let label: String
    let valueText: String
    @Binding var value: Double
    let range: ClosedRange<Double>

    var body: some View {
        HStack(spacing: 8) {
            Text(label)
                .font(.callout)
                .frame(width: 84, alignment: .leading)
            Slider(value: $value, in: range)
                .labelsHidden()
                .controlSize(.small)
            Text(valueText)
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 34, alignment: .trailing)
        }
    }
}

struct ToneSliders: View {
    @ObservedObject var vm: StudioViewModel

    var body: some View {
        let adj = vm.adjustments
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("밝기 · 대비 · 감마")
                    .font(.callout.weight(.medium))
                Spacer()
                Button("초기화") { vm.resetToneAdjustments() }
                    .controlSize(.small)
                    .disabled(!adj.hasToneCurve)
            }
            PlainSliderRow(
                label: "밝기",
                valueText: adj.brightness > 0 ? "+\(adj.brightness)" : "\(adj.brightness)",
                value: Binding(get: { Double(adj.brightness) }, set: { v in vm.updateAdjustments { $0.brightness = Int((v / 5).rounded() * 5) } }),
                range: -100...100
            )
            PlainSliderRow(
                label: "대비",
                valueText: adj.contrast > 0 ? "+\(adj.contrast)" : "\(adj.contrast)",
                value: Binding(get: { Double(adj.contrast) }, set: { v in vm.updateAdjustments { $0.contrast = Int((v / 5).rounded() * 5) } }),
                range: -100...100
            )
            PlainSliderRow(
                label: "감마",
                valueText: String(format: "%.2f", adj.gamma),
                value: Binding(get: { adj.gamma }, set: { v in vm.updateAdjustments { $0.gamma = (v * 20).rounded() / 20 } }),
                range: 0.5...2.5
            )
            Text("위 '전/후' 미리보기에 바로 반영됩니다.")
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
    }
}
