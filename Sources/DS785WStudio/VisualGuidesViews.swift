import AppKit
import DS785WCore
import SwiftUI

/// Interactive before/after schematic for the "기구·전원" tab showing how top-offset (±0.1mm)
/// and motor drive magnification (-40...+40) shift the scan start line and vertical aspect ratio.
struct MechanicalOffsetVisualPreview: View {
    let topFront: Int
    let topBack: Int
    let driveFront: Int

    private func signedMM(_ steps: Int) -> String {
        let mm = Double(steps) * 0.1
        if steps == 0 { return "0.0 mm" }
        return String(format: "%+.1f mm", mm)
    }

    private var summaryLine: String {
        var parts: [String] = []
        if topFront == 0 && topBack == 0 {
            parts.append("상단 시작 위치: 공장 기준 (0.0 mm)")
        } else {
            let dir = topFront < 0 ? "위로 당김" : (topFront > 0 ? "아래로 내림" : "기준")
            parts.append("전면 \(signedMM(topFront)) (\(dir)) · 후면 \(signedMM(topBack))")
        }
        if driveFront == 0 {
            parts.append("세로 길이: 표준 100%")
        } else {
            let pct = String(format: "%+.1f%%", Double(driveFront) * 0.05)
            let dir = driveFront > 0 ? "세로 길게" : "세로 짧게"
            parts.append("세로 배율 \(pct) (\(dir))")
        }
        return parts.joined(separator: "  |  ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "ruler")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text("보정 전·후 위치 미리보기")
                    .font(.caption.weight(.semibold))
                Spacer()
                Text("1칸 = 0.1 mm")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 10) {
                schematicCard(title: "기준 (0)", topSteps: 0, driveSteps: 0, highlight: false)
                Image(systemName: "arrow.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                schematicCard(title: "현재 보정 후", topSteps: topFront, driveSteps: driveFront, highlight: topFront != 0 || driveFront != 0)
            }

            Text(summaryLine)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(10)
        .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 8))
    }

    private func schematicCard(title: String, topSteps: Int, driveSteps: Int, highlight: Bool) -> some View {
        // Exaggerate visual displacement slightly so ±5..±30 steps are immediately legible in a compact card.
        let topShiftY = CGFloat(max(-30, min(30, topSteps))) * 0.32
        let verticalScale = 1.0 + CGFloat(max(-40, min(40, driveSteps))) * 0.0045

        return VStack(spacing: 4) {
            ZStack(alignment: .top) {
                // Dark scanner backing
                RoundedRectangle(cornerRadius: 5)
                    .fill(Color(nsColor: .windowBackgroundColor).opacity(0.9))
                    .overlay(
                        RoundedRectangle(cornerRadius: 5)
                            .strokeBorder(highlight ? Color.accentColor.opacity(0.6) : Color.secondary.opacity(0.25), lineWidth: 1)
                    )

                // White document sheet
                ZStack(alignment: .topLeading) {
                    RoundedRectangle(cornerRadius: 3)
                        .fill(Color.white)
                        .shadow(color: .black.opacity(0.08), radius: 2, y: 1)

                    VStack(alignment: .leading, spacing: 4) {
                        RoundedRectangle(cornerRadius: 1.5)
                            .fill(Color(white: 0.20))
                            .frame(width: 56, height: 4)
                        RoundedRectangle(cornerRadius: 1.5)
                            .fill(Color(white: 0.48))
                            .frame(width: 78, height: 2.5)
                        RoundedRectangle(cornerRadius: 1.5)
                            .fill(Color(white: 0.62))
                            .frame(width: 66, height: 2.5)

                        HStack(spacing: 8) {
                            // Reference circle that stretches/compresses vertically with drive magnification
                            ZStack {
                                Circle()
                                    .stroke(Color.secondary.opacity(0.35), style: StrokeStyle(lineWidth: 1, dash: [2, 2]))
                                    .frame(width: 24, height: 24)
                                Ellipse()
                                    .stroke(highlight && driveSteps != 0 ? Color.accentColor : Color(white: 0.30), lineWidth: 1.5)
                                    .frame(width: 24, height: max(16, min(32, 24 * verticalScale)))
                            }
                            VStack(alignment: .leading, spacing: 3) {
                                RoundedRectangle(cornerRadius: 1)
                                    .fill(Color(white: 0.55))
                                    .frame(width: 34, height: 2.5)
                                RoundedRectangle(cornerRadius: 1)
                                    .fill(Color(white: 0.68))
                                    .frame(width: 28, height: 2.5)
                            }
                        }
                        .padding(.top, 3)
                    }
                    .padding(.horizontal, 8)
                    .padding(.top, 11)
                    .offset(y: -topShiftY)
                    .clipped()
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 7)

                // Horizontal scan-start guide line
                HStack(spacing: 2) {
                    Rectangle()
                        .fill(highlight && topSteps != 0 ? Color.orange : Color.accentColor.opacity(0.75))
                        .frame(height: 1.5)
                }
                .padding(.horizontal, 8)
                .offset(y: max(6, min(28, 16 + topShiftY)))
            }
            .frame(height: 82)

            Text(title)
                .font(.caption2.weight(.medium))
                .foregroundStyle(highlight ? .primary : .secondary)
        }
        .frame(maxWidth: .infinity)
    }
}

/// Side-by-side visual hint illustrating why sensor glass dust creates vertical streaks on every page.
struct GlassDirtVisualHint: View {
    let sensitivity: Int

    private var sensitivityNote: String {
        switch sensitivity {
        case 0:
            return "감지 끔: 유리에 먼지가 있어도 경고를 띄우지 않습니다."
        case 2:
            return "민감: 아주 작은 먼지나 수정테이프 자국도 빠르게 감지해 세로줄을 예방합니다."
        default:
            return "표준(권장): 문서에 뚜렷한 세로줄이 생길 정도의 먼지를 감지해 알려줍니다."
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 10) {
                miniPage(hasStreak: true, label: "유리 오염 시 (세로줄 발생)")
                Image(systemName: "arrow.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                miniPage(hasStreak: false, label: "안경닦이 천으로 청소 후")
            }
            Text(sensitivityNote)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(9)
        .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 8))
    }

    private func miniPage(hasStreak: Bool, label: String) -> some View {
        VStack(spacing: 4) {
            ZStack {
                RoundedRectangle(cornerRadius: 4)
                    .fill(Color.white)
                    .overlay(
                        RoundedRectangle(cornerRadius: 4)
                            .strokeBorder(Color.secondary.opacity(0.28), lineWidth: 1)
                    )
                VStack(alignment: .leading, spacing: 4) {
                    RoundedRectangle(cornerRadius: 1).fill(Color(white: 0.22)).frame(width: 52, height: 3.5)
                    RoundedRectangle(cornerRadius: 1).fill(Color(white: 0.55)).frame(width: 74, height: 2.5)
                    RoundedRectangle(cornerRadius: 1).fill(Color(white: 0.55)).frame(width: 68, height: 2.5)
                    RoundedRectangle(cornerRadius: 1).fill(Color(white: 0.65)).frame(width: 60, height: 2.5)
                    RoundedRectangle(cornerRadius: 1).fill(Color(white: 0.65)).frame(width: 70, height: 2.5)
                }
                .padding(.horizontal, 10)

                if hasStreak {
                    // Dust speck at top sensor bar + vertical dark line down the entire page
                    HStack {
                        Spacer()
                        VStack(spacing: 0) {
                            Circle()
                                .fill(Color.red.opacity(0.85))
                                .frame(width: 5, height: 5)
                            Rectangle()
                                .fill(Color(white: 0.18).opacity(0.75))
                                .frame(width: 1.6)
                        }
                        Spacer().frame(width: 24)
                    }
                }
            }
            .frame(height: 58)

            Text(label)
                .font(.caption2)
                .foregroundStyle(hasStreak ? Color.orange : .secondary)
        }
        .frame(maxWidth: .infinity)
    }
}

/// Before/after visual card displayed inside the "레지스터" tab for visually explainable hardware registers.
struct RegisterVisualPreviewCard: View {
    let key: String
    let kind: ESCI2RegisterInfo.VisualKind
    let currentInput: String

    private var parsedInput: Int {
        Int(currentInput.trimmingCharacters(in: .whitespaces)) ?? defaultValueForKind
    }

    private var defaultValueForKind: Int {
        switch kind {
        case .resolutionDPI: return 300
        case .colorFormat: return 1800
        case .jpegCompression: return 92
        case .gammaCurve: return 4
        case .cropAndOverscan: return key == ESCI2Key.autoCroppingInscribed ? 0 : 1
        case .skewCorrection: return 1
        case .topOffset: return 0
        case .driveMagnification: return 0
        case .doubleFeedAndProtection: return 1
        case .glassDirtStreak: return 1
        case .none: return 0
        }
    }

    var body: some View {
        switch kind {
        case .none:
            EmptyView()

        case .gammaCurve, .jpegCompression, .colorFormat, .resolutionDPI:
            if let pair = OptionPreviewRenderer.renderRegisterPixelPreview(kind: kind, inputValue: parsedInput) {
                pixelPairCard(
                    title: "전·후 화질 미리보기",
                    before: pair.before,
                    beforeLabel: pair.beforeLabel,
                    after: pair.after,
                    afterLabel: pair.afterLabel
                )
            }

        case .skewCorrection:
            let skewed = OptionPreviewRenderer.renderSkewedSample(angleDegrees: 3.4)
            let straight = OptionPreviewRenderer.renderSkewedSample(angleDegrees: 0.0)
            pixelPairCard(
                title: "기울기 보정 전·후 비교",
                before: skewed,
                beforeLabel: "보정 끔 (0 · 비뚤어진 급지)",
                after: straight,
                afterLabel: "보정 켬 (1 · 수평 맞춤)"
            )

        case .cropAndOverscan:
            cropSchematicCard

        case .topOffset:
            let steps = max(-30, min(30, parsedInput))
            MechanicalOffsetVisualPreview(topFront: steps, topBack: 0, driveFront: 0)

        case .driveMagnification:
            let steps = max(-40, min(40, parsedInput))
            MechanicalOffsetVisualPreview(topFront: 0, topBack: 0, driveFront: steps)

        case .doubleFeedAndProtection:
            doubleFeedSchematicCard

        case .glassDirtStreak:
            GlassDirtVisualHint(sensitivity: parsedInput)
        }
    }

    private func pixelPairCard(
        title: String,
        before: CGImage,
        beforeLabel: String,
        after: CGImage,
        afterLabel: String
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 5) {
                Image(systemName: "eye")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Text(title)
                    .font(.caption.weight(.semibold))
            }

            HStack(spacing: 8) {
                imageTile(before, label: beforeLabel, highlight: false)
                Image(systemName: "arrow.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                imageTile(after, label: afterLabel, highlight: true)
            }
        }
        .padding(9)
        .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 8))
    }

    private func imageTile(_ cg: CGImage, label: String, highlight: Bool) -> some View {
        VStack(spacing: 4) {
            Image(nsImage: NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height)))
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .frame(maxHeight: 96)
                .clipShape(RoundedRectangle(cornerRadius: 4))
                .overlay(
                    RoundedRectangle(cornerRadius: 4)
                        .strokeBorder(highlight ? Color.accentColor.opacity(0.75) : Color.secondary.opacity(0.32), lineWidth: 1.2)
                )

            Text(label)
                .font(.caption2)
                .foregroundStyle(highlight ? .primary : .secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
        }
        .frame(maxWidth: .infinity)
    }

    private var cropSchematicCard: some View {
        let isInscribed = key == ESCI2Key.autoCroppingInscribed
        let insetPx = isInscribed ? CGFloat(max(-12, min(12, -parsedInput))) * 0.45 : 0

        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 5) {
                Image(systemName: "crop")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Text(isInscribed ? "안쪽 여백(마진) 전·후 비교" : "자동 재단 / 오버스캔 전·후 비교")
                    .font(.caption.weight(.semibold))
            }

            HStack(spacing: 8) {
                // Before: uncropped dark backing around tilted paper
                VStack(spacing: 4) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 4)
                            .fill(Color(white: 0.22))
                        RoundedRectangle(cornerRadius: 2)
                            .fill(Color.white)
                            .frame(width: 72, height: 52)
                            .overlay(
                                VStack(alignment: .leading, spacing: 3) {
                                    RoundedRectangle(cornerRadius: 1).fill(Color(white: 0.25)).frame(width: 38, height: 3)
                                    RoundedRectangle(cornerRadius: 1).fill(Color(white: 0.55)).frame(width: 52, height: 2)
                                    RoundedRectangle(cornerRadius: 1).fill(Color(white: 0.55)).frame(width: 46, height: 2)
                                }
                            )
                            .rotationEffect(.degrees(-2.5))
                    }
                    .frame(height: 70)
                    Text(isInscribed ? "여유 경계 (테두리 실선 남음)" : "재단 끔 / 오버스캔 (배경 포함)")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                .frame(maxWidth: .infinity)

                Image(systemName: "arrow.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)

                // After: neatly cropped sheet
                VStack(spacing: 4) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 4)
                            .fill(Color.white)
                            .overlay(
                                RoundedRectangle(cornerRadius: 4)
                                    .strokeBorder(Color.accentColor.opacity(0.65), lineWidth: 1)
                            )
                        VStack(alignment: .leading, spacing: 4) {
                            RoundedRectangle(cornerRadius: 1).fill(Color(white: 0.22)).frame(width: 56, height: 3.5)
                            RoundedRectangle(cornerRadius: 1).fill(Color(white: 0.52)).frame(width: 82, height: 2.5)
                            RoundedRectangle(cornerRadius: 1).fill(Color(white: 0.52)).frame(width: 74, height: 2.5)
                            RoundedRectangle(cornerRadius: 1).fill(Color(white: 0.64)).frame(width: 66, height: 2.5)
                        }
                        if isInscribed && insetPx > 0.5 {
                            RoundedRectangle(cornerRadius: 2)
                                .stroke(Color.orange, style: StrokeStyle(lineWidth: 1.2, dash: [3, 2]))
                                .padding(max(3, min(12, insetPx + 4)))
                        }
                    }
                    .frame(height: 70)
                    Text(isInscribed ? "안쪽 재단 적용 (테두리 깔끔)" : "자동 재단 켬 (종이만 깔끔히)")
                        .font(.caption2)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                .frame(maxWidth: .infinity)
            }
        }
        .padding(9)
        .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 8))
    }

    private var doubleFeedSchematicCard: some View {
        let isProtection = key == ESCI2Key.adfPaperProtection
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 5) {
                Image(systemName: "shield.lefthalf.filled")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Text(isProtection ? "원고 보호 동작 비교" : "이중급지 감지 동작 비교")
                    .font(.caption.weight(.semibold))
            }

            HStack(spacing: 8) {
                // Protected / ON
                VStack(spacing: 4) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 4)
                            .fill(Color(nsColor: .windowBackgroundColor).opacity(0.85))
                            .overlay(
                                RoundedRectangle(cornerRadius: 4)
                                    .strokeBorder(Color.accentColor.opacity(0.5), lineWidth: 1)
                            )
                        HStack(spacing: 8) {
                            ZStack {
                                RoundedRectangle(cornerRadius: 2)
                                    .fill(Color.white)
                                    .overlay(RoundedRectangle(cornerRadius: 2).stroke(Color.secondary.opacity(0.5)))
                                    .frame(width: 34, height: 42)
                                    .offset(x: -3, y: -2)
                                RoundedRectangle(cornerRadius: 2)
                                    .fill(Color.white)
                                    .overlay(RoundedRectangle(cornerRadius: 2).stroke(Color.accentColor))
                                    .frame(width: 34, height: 42)
                                    .offset(x: 3, y: 2)
                            }
                            VStack(spacing: 2) {
                                Image(systemName: isProtection ? "hand.raised.fill" : "waveform.path.ecg")
                                    .font(.callout)
                                    .foregroundStyle(.orange)
                                Text("즉시 멈춤")
                                    .font(.system(size: 9, weight: .semibold))
                                    .foregroundStyle(.orange)
                            }
                        }
                    }
                    .frame(height: 62)
                    Text(isProtection ? "켬 (1 · 구김·스테이플 보호)" : "표준 (1 · 두 장 겹침 방지)")
                        .font(.caption2)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                .frame(maxWidth: .infinity)

                // OFF / Envelope pass-through
                VStack(spacing: 4) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 4)
                            .fill(Color(nsColor: .windowBackgroundColor).opacity(0.85))
                            .overlay(
                                RoundedRectangle(cornerRadius: 4)
                                    .strokeBorder(Color.secondary.opacity(0.28), lineWidth: 1)
                            )
                        HStack(spacing: 8) {
                            Image(systemName: "envelope.fill")
                                .font(.title3)
                                .foregroundStyle(.secondary)
                            VStack(spacing: 2) {
                                Image(systemName: "arrow.right.circle.fill")
                                    .font(.callout)
                                    .foregroundStyle(.green)
                                Text("그대로 통과")
                                    .font(.system(size: 9, weight: .semibold))
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    .frame(height: 62)
                    Text(isProtection ? "끔 (0 · 일반 고속 급지)" : "끔 (0 · 두꺼운 봉투·라벨용)")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                .frame(maxWidth: .infinity)
            }
        }
        .padding(9)
        .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 8))
    }
}
