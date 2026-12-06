import Foundation

/// Human-readable Korean guide for `ESCI2Scanner` KVC registers shown in the Studio "레지스터" tab.
/// - `plainTip`: plain-Korean practical advice ("언제 바꾸나요?").
/// - `valueGuide`: what the raw integer/bool values mean.
/// - `appDefault`: what DS-785W Studio writes before each scan (300 dpi 고속 / 600 dpi 고급).
///   "기기 값 유지" means the app never touches the register, so the scanner's own stored value applies.
public struct ESCI2RegisterInfo: Sendable, Hashable {
    public enum Access: String, Sendable {
        case scanSetting = "스캔 설정"
        case deviceSetting = "기기 저장 설정"
        case readOnly = "읽기 전용"
    }

    public enum Category: String, CaseIterable, Identifiable, Sendable, Hashable {
        case all = "전체"
        case qualityAndColor = "화질·색상"
        case cropAndGeometry = "재단·기구"
        case feedAndProtection = "급지·보호"
        case powerAndSensor = "전원·센서"
        case countersAndInfo = "카운터·정보"

        public var id: String { rawValue }
    }

    public struct ValuePreset: Sendable, Hashable, Identifiable {
        public let rawValue: Int
        public let label: String
        public let detail: String

        public var id: Int { rawValue }

        public init(rawValue: Int, label: String, detail: String) {
            self.rawValue = rawValue
            self.label = label
            self.detail = detail
        }
    }

    public enum VisualKind: String, Sendable, Hashable {
        case none
        case resolutionDPI
        case colorFormat
        case jpegCompression
        case gammaCurve
        case cropAndOverscan
        case skewCorrection
        case topOffset
        case driveMagnification
        case doubleFeedAndProtection
        case glassDirtStreak
    }

    public let key: String
    public let title: String
    public let summary: String
    public let plainTip: String
    public let valueGuide: String
    public let appDefault: String
    public let access: Access
    public let category: Category
    public let presets: [ValuePreset]
    public let visualKind: VisualKind

    public init(
        key: String,
        title: String,
        summary: String,
        plainTip: String = "",
        valueGuide: String,
        appDefault: String,
        access: Access,
        category: Category = .countersAndInfo,
        presets: [ValuePreset] = [],
        visualKind: VisualKind = .none
    ) {
        self.key = key
        self.title = title
        self.summary = summary
        self.plainTip = plainTip
        self.valueGuide = valueGuide
        self.appDefault = appDefault
        self.access = access
        self.category = category
        self.presets = presets
        self.visualKind = visualKind
    }
}

public enum ESCI2RegisterGuide {
    public static func info(for key: String) -> ESCI2RegisterInfo? {
        catalog[key]
    }

    /// Picker label: Korean title followed by the raw KVC key.
    public static func displayName(for key: String) -> String {
        if let info = catalog[key] {
            return "\(info.title) · \(key)"
        }
        return key
    }

    /// Keys with a guide entry first (in catalog order), then any remaining raw keys alphabetically.
    public static func sortedKeys(_ keys: [String]) -> [String] {
        let present = Set(keys)
        let documented = orderedKeys.filter { present.contains($0) }
        let rest = keys.filter { catalog[$0] == nil }.sorted()
        return documented + rest
    }

    /// Filters and sorts register keys by `ESCI2RegisterInfo.Category`.
    public static func filteredKeys(_ keys: [String], category: ESCI2RegisterInfo.Category) -> [String] {
        let sorted = sortedKeys(keys)
        guard category != .all else { return sorted }
        return sorted.filter { key in
            (catalog[key]?.category ?? .countersAndInfo) == category
        }
    }

    /// Decodes a raw register value into a readable string (e.g. `1800` -> `1800 (컬러 24bit)`).
    public static func describe(value: Any?, forKey key: String) -> String {
        guard let value else { return "-" }
        if let num = value as? NSNumber, let meaning = enumMeaning(key: key, raw: num.intValue) {
            return "\(num) (\(meaning))"
        }
        if let set = value as? IndexSet {
            let items = set.prefix(12).map { raw -> String in
                if let meaning = enumMeaning(key: key, raw: raw) { return "\(raw)=\(meaning)" }
                return "\(raw)"
            }
            return items.joined(separator: ", ") + (set.count > 12 ? " …" : "")
        }
        if let arr = value as? [Any] {
            let items = arr.prefix(12).map { item -> String in
                if let n = item as? NSNumber, let meaning = enumMeaning(key: key, raw: n.intValue) { return "\(n)=\(meaning)" }
                return "\(item)"
            }
            return items.joined(separator: ", ") + (arr.count > 12 ? " …" : "")
        }
        let text = "\(value)".replacingOccurrences(of: "\n", with: " ")
        return text.count > 160 ? String(text.prefix(160)) + "…" : text
    }

    private static func enumMeaning(key: String, raw: Int) -> String? {
        switch key {
        case ESCI2Key.colorFormat:
            switch raw {
            case 0x0708: return "컬러 24bit"
            case 0x0710: return "컬러 48bit"
            case 0x0701: return "컬러 3bit"
            case 0x0808: return "회색조 8bit"
            case 0x0810: return "회색조 16bit"
            case 0x0801: return "흑백 1bit"
            case 0x0108: return "빨강 단일 채널 8bit"
            case 0x0208: return "초록 단일 채널 8bit"
            case 0x0408: return "파랑 단일 채널 8bit"
            default: return nil
            }
        case ESCI2Key.imageFormat:
            return [0: "무압축 RAW", 1: "JPEG"][raw]
        case ESCI2Key.gammaMode:
            return [0x03: "감마 1.0 (선형·어두움)", 0x04: "감마 1.8 (표준)", 0x22: "감마 2.2 (밝음)"][raw]
        case ESCI2Key.quietMode:
            return [0: "기기 설정 따름", 1: "끔 (표준 속도)", 2: "켬 (저소음)"][raw]
        case ESCI2Key.doubleFeedDetection:
            return [0: "끔", 1: "표준", 2: "고감도"][raw]
        case ESCI2Key.sensorGlassDirtSensitivity:
            return [0: "감지 끔", 1: "표준", 2: "민감"][raw]
        case ESCI2Key.sensorGlassStatus:
            return [0: "정상", 1: "오염 경고 (청소 필요)"][raw]
        case ESCI2Key.backgroundRemoval:
            return [0: "끔", 1: "약하게", 2: "강하게"][raw]
        case ESCI2Key.functionalUnitType:
            return raw == 2 ? "ADF 급지대" : nil
        case ESCI2Key.pagesToBeScanned:
            return raw == 0 ? "급지대 전체" : nil
        case ESCI2Key.powerOffTime, ESCI2Key.powerOffTime2nd:
            return raw == 0 ? "끄지 않음" : nil
        default:
            if boolKeys.contains(key), raw == 0 || raw == 1 {
                return raw == 1 ? "켬" : "끔"
            }
            return nil
        }
    }

    private static let boolKeys: Set<String> = [
        ESCI2Key.autoCropping, ESCI2Key.autoCroppingInscribed, ESCI2Key.overScan, ESCI2Key.overScanForCropping,
        ESCI2Key.skewCorrection, ESCI2Key.paperEndDetection, ESCI2Key.skipImageEnhancement, ESCI2Key.duplex,
        ESCI2Key.detectBlankPageEnabled, ESCI2Key.detectColorTypeEnabled, ESCI2Key.adfPaperProtection,
        ESCI2Key.imagePaperProtection, ESCI2Key.laminatedPaperMode, ESCI2Key.cardScanning, ESCI2Key.directPowerOn,
        ESCI2Key.documentLoaded, ESCI2Key.autoFeedingMode, ESCI2Key.continuousAutoFeedingMode,
        ESCI2Key.adminLockEnabled, ESCI2Key.nonConnectPowerOff, ESCI2Key.lengthDoubleFeedDetection,
        ESCI2Key.imageDoubleFeedDetection, ESCI2Key.eDocumentMode, ESCI2Key.passportCRSheet,
        ESCI2Key.carrierSheetDetection
    ]

    private static let fast = "300 고속"
    private static let hq = "600 고급"

    private static let onOffPresets: [ESCI2RegisterInfo.ValuePreset] = [
        .init(rawValue: 0, label: "끔 (0)", detail: "기능을 비활성화합니다."),
        .init(rawValue: 1, label: "켬 (1)", detail: "기능을 활성화합니다.")
    ]

    private static let entries: [ESCI2RegisterInfo] = [
        // MARK: - 화질 · 색상
        .init(
            key: ESCI2Key.xResolution,
            title: "가로 해상도 (dpi)",
            summary: "스캐너 센서가 가로 방향으로 읽어들이는 픽셀 밀도입니다. 높을수록 작은 글씨와 세밀한 선이 선명해지지만 전송 시간이 늘어납니다.",
            plainTip: "일반 문서는 300 dpi면 충분하고, 작은 각주·사진·고화질 보관은 600 dpi가 적합합니다.",
            valueGuide: "지원 값: 50, 75, 100, 150, 200, 240, 300, 360, 400, 600 dpi",
            appDefault: "\(fast): 300 · \(hq): 600 (광학 최대)",
            access: .scanSetting,
            category: .qualityAndColor,
            presets: [
                .init(rawValue: 150, label: "150 dpi", detail: "초고속·초경량 (작은 글씨는 다소 흐림)"),
                .init(rawValue: 200, label: "200 dpi", detail: "빠른 일반 문서·팩스 수준"),
                .init(rawValue: 300, label: "300 dpi", detail: "일반 문서·OCR 표준 (권장)"),
                .init(rawValue: 600, label: "600 dpi", detail: "작은 글씨·사진·영구 보관 최고 화질")
            ],
            visualKind: .resolutionDPI
        ),
        .init(
            key: ESCI2Key.yResolution,
            title: "세로 해상도 (dpi)",
            summary: "종이가 이동하는 방향(세로)의 해상도입니다. 가로 해상도와 다르게 설정하면 이미지가 세로로 늘어나거나 납작해집니다.",
            plainTip: "특별한 이유가 없다면 항상 가로 해상도와 같은 값을 사용하세요.",
            valueGuide: "지원 값: 50~600 dpi (가로 해상도와 동일 권장)",
            appDefault: "\(fast): 300 · \(hq): 600 (광학 최대)",
            access: .scanSetting,
            category: .qualityAndColor,
            presets: [
                .init(rawValue: 150, label: "150 dpi", detail: "초고속·초경량"),
                .init(rawValue: 200, label: "200 dpi", detail: "빠른 일반 문서"),
                .init(rawValue: 300, label: "300 dpi", detail: "일반 문서 표준 (권장)"),
                .init(rawValue: 600, label: "600 dpi", detail: "최고 화질 보관")
            ],
            visualKind: .resolutionDPI
        ),
        .init(
            key: ESCI2Key.colorFormat,
            title: "색상 출력 형식",
            summary: "스캐너가 Mac으로 보낼 색상 단계를 정합니다. 단일 채널(R/G/B)은 특정 색 양식선을 지우고 싶을 때 주로 씁니다.",
            plainTip: "보통 1800(컬러 24bit)으로 받아두고, 흑백·회색 변환이나 색 지우기는 메인 화면에서 처리하는 편이 가장 안전합니다.",
            valueGuide: "1800 = 컬러 24bit, 2056 = 회색조 8bit, 264/520/1032 = 빨강/초록/파랑 단일 채널",
            appDefault: "1800 (컬러 24bit · 자동 모드에서 Mac이 페이지별 컬러/회색/흑백 분리)",
            access: .scanSetting,
            category: .qualityAndColor,
            presets: [
                .init(rawValue: 1800, label: "컬러 24bit (1800)", detail: "모든 색을 그대로 기록 (표준·권장)"),
                .init(rawValue: 2056, label: "회색조 8bit (2056)", detail: "흑백 농담만 기록해 전송량 절약"),
                .init(rawValue: 264, label: "빨강 채널 (264)", detail: "빨간 도장·양식선을 흐리게 빼고 회색조 출력"),
                .init(rawValue: 520, label: "초록 채널 (520)", detail: "초록 양식선을 빼고 회색조 출력"),
                .init(rawValue: 1032, label: "파랑 채널 (1032)", detail: "파란 필기·선을 빼고 회색조 출력")
            ],
            visualKind: .colorFormat
        ),
        .init(
            key: ESCI2Key.jpegQuality,
            title: "하드웨어 JPEG 압축 품질",
            summary: "스캐너 내부에서 이미지를 압축해 전송할 때의 화질 단계입니다. 낮을수록 파일은 작아지지만 글자 주변에 지저분한 번짐(압축 노이즈)이 생깁니다.",
            plainTip: "USB에서는 95~98로 최고 화질을 유지하고, Wi-Fi 600 dpi에서는 앱이 속도에 맞춰 86~92로 자동 조절해 끊김을 막습니다.",
            valueGuide: "1~100 (높을수록 원본 디테일 보존, 낮을수록 압축률 증가)",
            appDefault: "\(fast): 90 · \(hq): USB 98 / Wi-Fi 86~92 (속도 연동)",
            access: .scanSetting,
            category: .qualityAndColor,
            presets: [
                .init(rawValue: 60, label: "절약 (60)", detail: "용량 최소화 (글자 주변 미세 노이즈 발생)"),
                .init(rawValue: 85, label: "균형 (85)", detail: "Wi-Fi 빠른 전송과 선명도의 균형"),
                .init(rawValue: 92, label: "고화질 (92)", detail: "선명한 문서·사진 (일반 권장)"),
                .init(rawValue: 98, label: "최고 (98)", detail: "압축 손실 거의 없음 (USB 600 dpi 기본)")
            ],
            visualKind: .jpegCompression
        ),
        .init(
            key: ESCI2Key.gammaMode,
            title: "센서 밝기 곡선 (감마)",
            summary: "센서가 빛을 밝기 숫자로 바꿀 때 적용하는 곡선입니다. 선형(1.0)은 어두운 톤이 지나치게 짙어 보이고, 감마 1.8은 사람 눈에 자연스럽게 보입니다.",
            plainTip: "일반 사용에서는 항상 4 (감마 1.8)를 유지하세요. 3 (감마 1.0)은 특수 보정·계측 용도입니다.",
            valueGuide: "3 = 감마 1.0 (선형·어두움), 4 = 감마 1.8 (표준·자연스러움)",
            appDefault: "4 (감마 1.8)",
            access: .scanSetting,
            category: .qualityAndColor,
            presets: [
                .init(rawValue: 3, label: "감마 1.0 선형 (3)", detail: "중간톤이 어둡게 기록되는 원시 센서 곡선"),
                .init(rawValue: 4, label: "감마 1.8 표준 (4)", detail: "사람 눈에 자연스러운 표준 밝기 (권장)")
            ],
            visualKind: .gammaCurve
        ),
        .init(
            key: ESCI2Key.imageFormat,
            title: "스캐너 전송 형식",
            summary: "DS-785W 하드웨어가 Mac으로 이미지를 보낼 때 사용하는 통신 형식입니다.",
            plainTip: "DS-785W는 고속 전송을 위해 하드웨어 JPEG 형식만 지원합니다 (변경 불가).",
            valueGuide: "1 = 하드웨어 JPEG (DS-785W 고정)",
            appDefault: "1 (JPEG)",
            access: .readOnly,
            category: .qualityAndColor
        ),
        .init(
            key: ESCI2Key.colorMatrixMode,
            title: "공장 색 보정 행렬",
            summary: "스캐너 센서 고유의 RGB 색감을 표준 sRGB 모니터 색감으로 맞춰주는 공장 보정값입니다.",
            plainTip: "기기 출고 시 맞춰진 표준 색 보정값이 자동 적용되므로 수정할 필요가 없습니다.",
            valueGuide: "기기 공장 보정 행렬 (표준 sRGB)",
            appDefault: "기기 공장 보정 유지",
            access: .readOnly,
            category: .qualityAndColor
        ),
        .init(
            key: ESCI2Key.eDocumentMode,
            title: "기기 내부 전자문서 보정",
            summary: "스캐너 하드웨어 내부에서 일반 사무 문서용 대비·색감 보정을 미리 적용할지 정합니다.",
            plainTip: "Mac의 고화질 후처리(배경 정리·글자 선명화)와 겹치지 않도록 기본값 0(끔)을 권장합니다.",
            valueGuide: "0 = 끔 (Mac 보정 우선), 1 = 켬 (기기 내부 보정)",
            appDefault: "0 (끔, Mac 보정 우선)",
            access: .scanSetting,
            category: .qualityAndColor,
            presets: [
                .init(rawValue: 0, label: "끔 (0 · 권장)", detail: "원본에 가깝게 받아 Mac에서 정밀 보정"),
                .init(rawValue: 1, label: "켬 (1)", detail: "스캐너 내부 전자문서 보정 적용")
            ]
        ),
        .init(
            key: ESCI2Key.skipImageEnhancement,
            title: "기기 내부 화질 보정 건너뛰기",
            summary: "스캐너 펌웨어가 자동으로 수행하는 내부 이미지 가공을 생략하고 원본에 가깝게 받습니다.",
            plainTip: "Mac 후처리 파이프라인만 사용하고 싶을 때 참고하는 고급 옵션입니다.",
            valueGuide: "0 = 끔 (기기 기본 처리), 1 = 켬 (기기 보정 생략)",
            appDefault: "기기 값 유지",
            access: .scanSetting,
            category: .qualityAndColor,
            presets: onOffPresets
        ),
        .init(
            key: ESCI2Key.brightness,
            title: "기기 내부 밝기",
            summary: "스캐너 하드웨어 단계에서 전체 밝기를 조절하는 값입니다.",
            plainTip: "대부분은 메인 화면의 '밝기' 슬라이더를 쓰는 편이 실시간 미리보기를 보며 조절할 수 있어 편리합니다.",
            valueGuide: "-100 ~ +100 (0 = 표준)",
            appDefault: "기기 값 유지 (메인 화면 밝기 슬라이더 사용)",
            access: .scanSetting,
            category: .qualityAndColor,
            presets: [
                .init(rawValue: -20, label: "어둡게 (-20)", detail: "전체 톤을 한 단계 어둡게"),
                .init(rawValue: 0, label: "표준 (0)", detail: "기본 밝기"),
                .init(rawValue: 20, label: "밝게 (+20)", detail: "전체 톤을 한 단계 밝게")
            ]
        ),
        .init(
            key: ESCI2Key.contrast,
            title: "기기 내부 대비",
            summary: "스캐너 하드웨어 단계에서 밝은 부분과 어두운 부분의 차이를 조절합니다.",
            plainTip: "메인 화면의 '대비' 슬라이더에서 미리보기를 보며 조절하는 것을 권장합니다.",
            valueGuide: "-100 ~ +100 (0 = 표준)",
            appDefault: "기기 값 유지 (메인 화면 대비 슬라이더 사용)",
            access: .scanSetting,
            category: .qualityAndColor,
            presets: [
                .init(rawValue: -20, label: "부드럽게 (-20)", detail: "명암 차이를 줄임"),
                .init(rawValue: 0, label: "표준 (0)", detail: "기본 대비"),
                .init(rawValue: 20, label: "뚜렷하게 (+20)", detail: "명암 차이를 강조")
            ]
        ),
        .init(
            key: ESCI2Key.threshold,
            title: "기기 흑백 기준값",
            summary: "기기 내부에서 흑백(1bit)으로 변환할 때 흰색과 검은색을 나누는 기준 밝기입니다.",
            plainTip: "이 앱은 Mac에서 조명 편차를 보정해 더 깔끔하게 흑백 변환하므로 메인 화면의 '흑백 진하기'를 사용하세요.",
            valueGuide: "0 ~ 255 (높을수록 글씨가 진해짐, 기본 128)",
            appDefault: "기기 값 유지 (Mac 적응형 흑백 변환 사용)",
            access: .scanSetting,
            category: .qualityAndColor,
            presets: [
                .init(rawValue: 100, label: "연하게 (100)", detail: "배경 잡티를 줄이고 연하게"),
                .init(rawValue: 128, label: "표준 (128)", detail: "일반 흑백 기준"),
                .init(rawValue: 160, label: "진하게 (160)", detail: "흐린 연필·영수증 글씨를 진하게")
            ]
        ),
        .init(
            key: ESCI2Key.backgroundRemoval,
            title: "기기 내부 배경 제거",
            summary: "스캐너 하드웨어 내부에서 누런 종이 배경을 하얗게 밀어내는 기능입니다.",
            plainTip: "메인 화면의 '배경 제거'가 회색 도표를 보호하면서 더 자연스럽게 정리하므로 기기 값은 끔을 권장합니다.",
            valueGuide: "0 = 끔, 1 = 약하게, 2 = 강하게",
            appDefault: "기기 값 유지 (메인 화면 배경 제거 사용)",
            access: .scanSetting,
            category: .qualityAndColor,
            presets: [
                .init(rawValue: 0, label: "끔 (0)", detail: "기기 배경 제거 미사용"),
                .init(rawValue: 1, label: "약하게 (1)", detail: "종이 색만 살짝 밝게"),
                .init(rawValue: 2, label: "강하게 (2)", detail: "배경을 강하게 흰색으로 정리")
            ]
        ),
        .init(
            key: ESCI2Key.sharpnessFilterLevel,
            title: "기기 내부 선명도 필터",
            summary: "스캐너 하드웨어 단계에서 글자 윤곽을 강조하는 강도입니다.",
            plainTip: "메인 화면의 '글자 선명화'를 사용하는 것이 노이즈 없이 자연스럽습니다.",
            valueGuide: "0 = 끔, 1~3 = 선명도 단계",
            appDefault: "기기 값 유지 (메인 화면 글자 선명화 사용)",
            access: .scanSetting,
            category: .qualityAndColor,
            presets: [
                .init(rawValue: 0, label: "끔 (0)", detail: "선명도 필터 끔"),
                .init(rawValue: 1, label: "약 (1)", detail: "가벼운 윤곽 강조"),
                .init(rawValue: 2, label: "중 (2)", detail: "표준 윤곽 강조")
            ]
        ),
        .init(
            key: ESCI2Key.detectBlankPageEnabled,
            title: "기기 빈 페이지 감지 사용",
            summary: "스캐너 내부에서 내용이 없는 백지를 감지할지 설정합니다.",
            plainTip: "이 앱은 메인 화면의 '빈 페이지 건너뛰기'로 Mac에서 더 정확하게 판별하므로 별도 변경이 필요 없습니다.",
            valueGuide: "0 = 끔, 1 = 켬",
            appDefault: "기기 값 유지 (Mac 빈 페이지 제거 사용)",
            access: .scanSetting,
            category: .qualityAndColor,
            presets: onOffPresets
        ),
        .init(
            key: ESCI2Key.detectBlankPageLevel,
            title: "기기 빈 페이지 감지 감도",
            summary: "기기 내부 빈 페이지 판정 시 어느 정도 얼룩까지 백지로 볼지 정합니다.",
            plainTip: "메인 화면의 '빈 페이지 감도' 슬라이더를 조절하는 것이 더 직관적입니다.",
            valueGuide: "0 ~ 30 (높을수록 작은 글씨나 얼룩도 빈 페이지로 판정)",
            appDefault: "기기 값 유지",
            access: .scanSetting,
            category: .qualityAndColor,
            presets: [
                .init(rawValue: 5, label: "보수적 (5)", detail: "거의 완전히 하얀 페이지만 제거"),
                .init(rawValue: 10, label: "표준 (10)", detail: "일반 문서 권장"),
                .init(rawValue: 20, label: "민감 (20)", detail: "비침·얼룩이 있어도 백지로 제거")
            ]
        ),
        .init(
            key: ESCI2Key.detectColorTypeEnabled,
            title: "기기 자동 색상 판별",
            summary: "스캐너 내부에서 컬러 페이지와 흑백 페이지를 자동 구분할지 정합니다.",
            plainTip: "이 앱의 메인 화면 '색상 → 자동'이 페이지별 컬러·회색·흑백을 더 정확하게 분리합니다.",
            valueGuide: "0 = 끔, 1 = 켬",
            appDefault: "기기 값 유지 (메인 화면 색상 자동 모드 사용)",
            access: .scanSetting,
            category: .qualityAndColor,
            presets: onOffPresets
        ),

        // MARK: - 재단 · 기구
        .init(
            key: ESCI2Key.autoCropping,
            title: "하드웨어 자동 재단",
            summary: "스캐너가 종이 크기를 스스로 감지해 바깥쪽 어두운 배경을 잘라냅니다. 영수증·명함·A4가 섞여 있어도 각 크기에 맞춰 잘립니다.",
            plainTip: "대부분 1(켬)을 유지하세요. 아주 어두운 검은색 용지나 경계가 불분명한 원고가 잘못 잘릴 때만 0(끔)을 시도합니다.",
            valueGuide: "0 = 끔 (전체 폭 그대로 스캔), 1 = 켬 (용지 크기 자동 재단)",
            appDefault: "\(fast) / \(hq) 모두 1 (켬 · 600 dpi는 Mac 정밀 재단과 병행)",
            access: .scanSetting,
            category: .cropAndGeometry,
            presets: [
                .init(rawValue: 0, label: "끔 (0)", detail: "지정 영역 전체를 배경까지 그대로 스캔"),
                .init(rawValue: 1, label: "켬 (1 · 권장)", detail: "용지 크기를 자동 감지해 깔끔하게 재단")
            ],
            visualKind: .cropAndOverscan
        ),
        .init(
            key: ESCI2Key.autoCroppingInscribed,
            title: "자동 재단 안쪽 여백 (마진)",
            summary: "기울어진 용지를 자를 때 바깥 검은 띠가 남지 않도록 안쪽으로 몇 픽셀 더 잘라낼지(음수), 여유를 둘지(양수) 정합니다.",
            plainTip: "기본 0은 문서 끝 글자가 잘리지 않는 안전값입니다. 테두리에 검은 실선이 남을 때만 -2 ~ -4 정도로 줄여보세요.",
            valueGuide: "-20 ~ +20 (음수 = 안쪽으로 더 잘라 테두리 제거, 0 = 원래 경계 유지)",
            appDefault: "\(fast) / \(hq) 모두 0 (글자 잘림 없는 안전 경계)",
            access: .scanSetting,
            category: .cropAndGeometry,
            presets: [
                .init(rawValue: -4, label: "안쪽 -4", detail: "테두리 검은 실선을 깔끔하게 제거"),
                .init(rawValue: 0, label: "표준 (0 · 권장)", detail: "가장자리 글자 잘림 없이 원고 경계 유지"),
                .init(rawValue: 4, label: "여유 +4", detail: "용지 끝단 바깥까지 여유 있게 포함")
            ],
            visualKind: .cropAndOverscan
        ),
        .init(
            key: ESCI2Key.overScan,
            title: "오버스캔 (경계 바깥 여유 스캔)",
            summary: "종이 끝선보다 바깥 배경까지 여유 있게 넓혀서 읽어옵니다. 끝단에 딱 붙은 인쇄물이 잘리는 것을 막을 때 유용합니다.",
            plainTip: "자동 재단이 켜져 있을 때는 0(끔)이 표준입니다. 종이 테두리 바깥까지 일부러 확인하고 싶을 때만 1(켬)으로 바꿉니다.",
            valueGuide: "0 = 끔 (표준), 1 = 켬 (용지 바깥 배경 포함)",
            appDefault: "0 (자동 재단 사용 시 끔 · 필요 시 수동 켜기)",
            access: .scanSetting,
            category: .cropAndGeometry,
            presets: [
                .init(rawValue: 0, label: "끔 (0 · 권장)", detail: "용지 경계에 맞춰 효율적으로 스캔"),
                .init(rawValue: 1, label: "켬 (1)", detail: "용지 바깥 배경까지 여유 있게 캡처")
            ],
            visualKind: .cropAndOverscan
        ),
        .init(
            key: ESCI2Key.overScanForCropping,
            title: "재단용 오버스캔",
            summary: "자동 재단 시 회전·보정에 쓸 여유 테두리를 추가로 읽어들일지 설정합니다.",
            plainTip: "일반적으로는 기기 기본값을 그대로 두면 됩니다.",
            valueGuide: "0 = 끔, 1 = 켬",
            appDefault: "기기 값 유지",
            access: .scanSetting,
            category: .cropAndGeometry,
            presets: onOffPresets,
            visualKind: .cropAndOverscan
        ),
        .init(
            key: ESCI2Key.skewCorrection,
            title: "하드웨어 기울기 보정",
            summary: "종이가 비뚤어져 들어갔을 때 스캐너 하드웨어 내부에서 즉시 수평을 바로잡습니다.",
            plainTip: "300 dpi 고속 모드에서는 기기 보정(1)이 빠르고, 600 dpi 고급 모드에서는 Mac이 글줄까지 보며 더 정밀하게 바로잡습니다.",
            valueGuide: "0 = 끔 (Mac 기울기 보정 사용), 1 = 켬 (기기 내부 보정)",
            appDefault: "\(fast): 1 (기기 보정) · \(hq): 0 (Mac 정밀 기울기 보정)",
            access: .scanSetting,
            category: .cropAndGeometry,
            presets: [
                .init(rawValue: 0, label: "끔 (0)", detail: "원본 각도 유지 (Mac 정밀 보정에 적합)"),
                .init(rawValue: 1, label: "켬 (1)", detail: "스캐너가 즉시 수평 보정 (300 dpi 고속 기본)")
            ],
            visualKind: .skewCorrection
        ),
        .init(
            key: ESCI2Key.documentTopCorrectionFront,
            title: "전면 상단 시작 위치 보정",
            summary: "앞면을 읽기 시작하는 세로 기준점을 0.1 mm 단위로 앞당기거나 미룹니다. 문서 맨 윗줄이 잘리거나 불필요한 상단 여백이 생길 때 맞춥니다.",
            plainTip: "기구·전원 탭에서 시각적 미리보기를 보며 조절하는 편이 훨씬 쉽습니다. 정상이라면 0을 유지하세요.",
            valueGuide: "-30 ~ +30 (1칸 = 0.1 mm, 최대 ±3.0 mm · 음수는 위로, 양수는 아래로)",
            appDefault: "기기 값 유지 (기구·전원 탭에서 변경)",
            access: .deviceSetting,
            category: .cropAndGeometry,
            presets: [
                .init(rawValue: -10, label: "-1.0 mm (-10)", detail: "스캔 시작점을 위로 1 mm 당김"),
                .init(rawValue: 0, label: "기준 0.0 mm (0)", detail: "공장 출고 기준 위치"),
                .init(rawValue: 10, label: "+1.0 mm (+10)", detail: "스캔 시작점을 아래로 1 mm 밀어냄")
            ],
            visualKind: .topOffset
        ),
        .init(
            key: ESCI2Key.documentTopCorrectionBack,
            title: "후면 상단 시작 위치 보정",
            summary: "뒷면 센서가 읽기 시작하는 세로 기준점을 0.1 mm 단위로 미세 조정합니다.",
            plainTip: "양면 스캔 시 앞면은 정상인데 뒷면만 위쪽이 잘리거나 밀릴 때 기구·전원 탭에서 조절하세요.",
            valueGuide: "-30 ~ +30 (1칸 = 0.1 mm, 최대 ±3.0 mm)",
            appDefault: "기기 값 유지 (기구·전원 탭에서 변경)",
            access: .deviceSetting,
            category: .cropAndGeometry,
            presets: [
                .init(rawValue: -10, label: "-1.0 mm (-10)", detail: "뒷면 시작점을 위로 1 mm 당김"),
                .init(rawValue: 0, label: "기준 0.0 mm (0)", detail: "공장 출고 기준 위치"),
                .init(rawValue: 10, label: "+1.0 mm (+10)", detail: "뒷면 시작점을 아래로 1 mm 밀어냄")
            ],
            visualKind: .topOffset
        ),
        .init(
            key: ESCI2Key.documentDriveCorrectionFront,
            title: "모터 이송 배율 보정 (세로 길이)",
            summary: "롤러가 오래되어 종이가 살짝 미끄러지거나 빨리 지나갈 때, 스캔 결과물의 세로 길이를 원본 치수에 맞게 보정합니다.",
            plainTip: "정사각형이나 자(눈금)를 스캔했을 때 세로가 눈에 띄게 짧거나 길 때만 조절하세요. 보통은 0입니다.",
            valueGuide: "-40 ~ +40 (0 = 공장 기준 · 양수는 세로 길게, 음수는 세로 짧게)",
            appDefault: "기기 값 유지 (기구·전원 탭에서 변경)",
            access: .deviceSetting,
            category: .cropAndGeometry,
            presets: [
                .init(rawValue: -10, label: "세로 축소 (-10)", detail: "결과물이 길게 늘어날 때 줄여줌"),
                .init(rawValue: 0, label: "공장 기준 (0)", detail: "표준 세로 비율"),
                .init(rawValue: 10, label: "세로 확대 (+10)", detail: "결과물이 짧게 줄어들 때 늘려줌")
            ],
            visualKind: .driveMagnification
        ),
        .init(
            key: ESCI2Key.documentDriveCorrectionBack,
            title: "후면 모터 이송 배율 보정",
            summary: "후면 급지 경로의 세로 비율 보정값입니다 (DS-785W는 단일 급지 모터로 전면 보정값을 공유합니다).",
            plainTip: "DS-785W에서는 '모터 이송 배율 보정'을 사용하세요.",
            valueGuide: "-40 ~ +40 (0 = 공장 기준)",
            appDefault: "기기 값 유지",
            access: .deviceSetting,
            category: .cropAndGeometry,
            presets: [
                .init(rawValue: 0, label: "공장 기준 (0)", detail: "표준 세로 비율")
            ],
            visualKind: .driveMagnification
        ),
        .init(
            key: ESCI2Key.scanAreaInPixel,
            title: "스캔 영역 (픽셀)",
            summary: "한 장에서 캡처할 최대 영역입니다. 자동 재단이 켜져 있으면 최대 창으로 읽은 뒤 실제 종이 크기만 잘라냅니다.",
            plainTip: "일반 사용에서는 앱이 해상도에 맞춰 자동 계산하므로 수동으로 바꿀 필요가 없습니다.",
            valueGuide: "{x, y, 폭, 높이} 픽셀 · 표준 ADF 최대 8.50\" × 15.50\" (명함~리걸)",
            appDefault: "자동 재단 시 8.50\" × 15.50\" 창 (해상도별 픽셀 자동 환산)",
            access: .scanSetting,
            category: .cropAndGeometry
        ),
        .init(
            key: ESCI2Key.maxScanSize,
            title: "최대 스캔 크기 (인치)",
            summary: "표준 모드에서 스캐너가 한 번에 읽을 수 있는 최대 종이 크기입니다.",
            plainTip: "A4(8.27\" × 11.69\")와 리걸(8.50\" × 14.00\") 용지까지 여유 있게 지원합니다.",
            valueGuide: "8.50\" × 15.50\" (약 216 × 394 mm)",
            appDefault: "읽기 전용",
            access: .readOnly,
            category: .cropAndGeometry
        ),
        .init(
            key: ESCI2Key.maxScanSizeInLongLength,
            title: "긴 용지 최대 길이 (인치)",
            summary: "장척(긴 영수증·도면) 모드에서 연속으로 읽을 수 있는 최대 길이입니다.",
            plainTip: "긴 영수증이나 파노라마 용지 지원 한계치를 확인하는 항목입니다.",
            valueGuide: "8.50\" × 240.00\" (최대 약 6.1 m)",
            appDefault: "읽기 전용",
            access: .readOnly,
            category: .cropAndGeometry
        ),
        .init(
            key: ESCI2Key.documentFeederBGLevelFront,
            title: "전면 배경판 색상 기준값",
            summary: "급지 통로 뒤쪽 배경판의 밝기와 색 기준값입니다. 600 dpi Mac 자동 재단이 종이와 배경을 구분할 때 참고합니다.",
            plainTip: "스캐너 출고 시 측정된 기준값이므로 읽기 전용으로 참조만 됩니다.",
            valueGuide: "R·G·B·흑백 기준값 및 허용 폭",
            appDefault: "읽기 전용 (600 dpi 재단 시 자동 참조)",
            access: .readOnly,
            category: .cropAndGeometry
        ),
        .init(
            key: ESCI2Key.documentFeederBGLevelBack,
            title: "후면 배경판 색상 기준값",
            summary: "뒷면 급지 통로 배경판의 밝기와 색 기준값입니다.",
            plainTip: "뒷면 자동 재단 정확도를 위해 자동으로 참조됩니다.",
            valueGuide: "R·G·B·흑백 기준값 및 허용 폭",
            appDefault: "읽기 전용 (600 dpi 재단 시 자동 참조)",
            access: .readOnly,
            category: .cropAndGeometry
        ),

        // MARK: - 급지 · 보호
        .init(
            key: ESCI2Key.doubleFeedDetection,
            title: "초음파 이중급지 감지",
            summary: "두 장의 종이가 겹쳐 들어갈 때 초음파 센서로 공기층을 감지해 즉시 멈춰 페이지 누락을 막습니다.",
            plainTip: "일반 문서는 1(표준)을 권장합니다. 두꺼운 봉투·라벨지·접착 메모가 붙은 영수증이 자꾸 멈출 때만 0(끔)으로 두세요.",
            valueGuide: "0 = 끔 (봉투·라벨지용), 1 = 표준 (일반 문서 권장)",
            appDefault: "1 (표준 · 메인 화면 '두꺼운 봉투·영수증' 체크 시 0)",
            access: .scanSetting,
            category: .feedAndProtection,
            presets: [
                .init(rawValue: 0, label: "끔 (0)", detail: "봉투·라벨지·접착 영수증 통과 허용"),
                .init(rawValue: 1, label: "표준 (1 · 권장)", detail: "두 장 겹침 시 자동 멈춤으로 누락 방지")
            ],
            visualKind: .doubleFeedAndProtection
        ),
        .init(
            key: ESCI2Key.adfPaperProtection,
            title: "원고 찢어짐 보호",
            summary: "스테이플이 찍혀 있거나 심하게 구겨진 종이가 걸릴 때 모터 저항을 감지해 원고가 찢어지기 전에 급지를 즉시 중단합니다.",
            plainTip: "오래되고 얇은 원본 문서나 중요 계약서를 스캔할 때 1(켬)로 두면 안전합니다.",
            valueGuide: "0 = 끔 (기본), 1 = 켬 (걸림·찢어짐 예방 정지)",
            appDefault: "0 (기기 기본값 유지)",
            access: .scanSetting,
            category: .feedAndProtection,
            presets: [
                .init(rawValue: 0, label: "끔 (0)", detail: "일반 속도 급지 (기본)"),
                .init(rawValue: 1, label: "켬 (1)", detail: "구김·스테이플 감지 시 즉시 급지 정지")
            ],
            visualKind: .doubleFeedAndProtection
        ),
        .init(
            key: ESCI2Key.laminatedPaperMode,
            title: "코팅지·광택지 급지 모드",
            summary: "코팅된 카드·명함·반짝이는 전단지가 롤러에서 미끄러지거나 센서 오감지를 일으키는 현상을 줄여줍니다.",
            plainTip: "코팅지나 광택 전단지가 자꾸 멈추거나 삐뚤게 들어갈 때 1(켬)으로 바꿔보세요.",
            valueGuide: "0 = 끔 (일반 용지), 1 = 켬 (코팅·광택지 전용)",
            appDefault: "0 (끔)",
            access: .scanSetting,
            category: .feedAndProtection,
            presets: [
                .init(rawValue: 0, label: "끔 (0)", detail: "일반 복사용지·책 페이지"),
                .init(rawValue: 1, label: "켬 (1)", detail: "코팅지·광택 전단지 미끄러짐 방지")
            ]
        ),
        .init(
            key: ESCI2Key.duplex,
            title: "양면 스캔",
            summary: "종이 한 장이 지나갈 때 앞면과 뒷면 센서를 동시에 작동시켜 한 번에 양면을 읽습니다.",
            plainTip: "메인 화면의 '양면' 버튼과 연동됩니다. 빈 뒷면은 Mac이 자동으로 지워주므로 평소 양면으로 두면 편리합니다.",
            valueGuide: "0 = 단면 (앞면만), 1 = 양면 (앞·뒷면 동시)",
            appDefault: "1 (양면 · 빈 뒷면은 Mac에서 자동 제거)",
            access: .scanSetting,
            category: .feedAndProtection,
            presets: [
                .init(rawValue: 0, label: "단면 (0)", detail: "앞면만 스캔"),
                .init(rawValue: 1, label: "양면 (1 · 권장)", detail: "앞·뒷면을 한 번에 동시 스캔")
            ]
        ),
        .init(
            key: ESCI2Key.paperEndDetection,
            title: "용지 끝 자동 감지",
            summary: "종이 뒤끝이 센서를 지나가면 남은 스캔 길이를 기다리지 않고 즉시 끝내어 영수증·명함처럼 짧은 종이도 빠르게 처리합니다.",
            plainTip: "항상 1(켬)을 유지하는 것이 속도와 자동 재단 모두에 유리합니다.",
            valueGuide: "0 = 끔, 1 = 켬 (권장)",
            appDefault: "1 (모든 프로필 공통)",
            access: .scanSetting,
            category: .feedAndProtection,
            presets: [
                .init(rawValue: 0, label: "끔 (0)", detail: "지정된 최대 길이까지 끝까지 스캔"),
                .init(rawValue: 1, label: "켬 (1 · 권장)", detail: "종이 끝이 지나가면 즉시 완료")
            ]
        ),
        .init(
            key: ESCI2Key.pagesToBeScanned,
            title: "한 번에 스캔할 매수 제한",
            summary: "급지대에 여러 장을 올려두었을 때 최대 몇 장까지만 읽고 멈출지 정합니다.",
            plainTip: "0으로 두면 급지대에 올려둔 종이를 끝까지 모두 스캔합니다. 딱 1장만 시험 스캔하고 싶을 때 1을 쓸 수 있습니다.",
            valueGuide: "0 = 급지대 전체 스캔, 1~999 = 지정 매수만 스캔",
            appDefault: "0 (급지대 전체)",
            access: .scanSetting,
            category: .feedAndProtection,
            presets: [
                .init(rawValue: 0, label: "전체 (0 · 권장)", detail: "급지대에 놓인 용지를 모두 스캔"),
                .init(rawValue: 1, label: "1장만 (1)", detail: "앞의 1장만 스캔 후 멈춤"),
                .init(rawValue: 5, label: "5장만 (5)", detail: "최대 5장만 스캔 후 멈춤")
            ]
        ),
        .init(
            key: ESCI2Key.quietMode,
            title: "저소음 스캔 모드",
            summary: "급지 모터 속도를 낮춰 스캔 소음을 줄여주는 모드입니다.",
            plainTip: "조용한 사무실이나 밤에 소음을 줄이고 싶을 때 2(켬)로 설정하면 소리가 부드러워집니다.",
            valueGuide: "0 = 기기 설정 따름, 1 = 끔 (표준 속도), 2 = 켬 (저소음)",
            appDefault: "기기 값 유지",
            access: .scanSetting,
            category: .feedAndProtection,
            presets: [
                .init(rawValue: 0, label: "기기 설정 (0)", detail: "스캐너 본체 설정 따름"),
                .init(rawValue: 1, label: "표준 속도 (1)", detail: "최고 속도로 빠르게 스캔"),
                .init(rawValue: 2, label: "저소음 (2)", detail: "속도를 줄여 조용하게 스캔")
            ]
        ),
        .init(
            key: ESCI2Key.cardScanning,
            title: "플라스틱 카드 스캔 모드",
            summary: "신분증·신용카드처럼 두껍고 빳빳한 플라스틱 카드를 안전하게 통과시키기 위한 모드입니다.",
            plainTip: "두꺼운 플라스틱 카드를 넣을 때만 1(켬)을 사용하세요.",
            valueGuide: "0 = 끔 (일반 용지), 1 = 켬 (카드 전용)",
            appDefault: "기기 값 유지",
            access: .scanSetting,
            category: .feedAndProtection,
            presets: onOffPresets
        ),

        // MARK: - 전원 · 센서
        .init(
            key: ESCI2Key.sensorGlassDirtSensitivity,
            title: "센서 유리 오염 감지 민감도",
            summary: "스캐너 내부 유리면에 먼지나 수정테이프 자국이 묻어 모든 페이지에 검은 세로줄이 생기는 것을 미리 감지해 알려줍니다.",
            plainTip: "문서에 얇은 세로줄이 자꾸 보인다면 2(민감)로 올려두고, 경고 시 내부 유리를 부드러운 천으로 닦아주세요.",
            valueGuide: "0 = 감지 끔, 1 = 표준, 2 = 민감 (작은 먼지도 경고)",
            appDefault: "기기 값 유지 (기구·전원 탭에서 변경)",
            access: .deviceSetting,
            category: .powerAndSensor,
            presets: [
                .init(rawValue: 0, label: "감지 끔 (0)", detail: "오염 경고를 띄우지 않음"),
                .init(rawValue: 1, label: "표준 (1 · 권장)", detail: "뚜렷한 세로줄 원인 먼지 감지"),
                .init(rawValue: 2, label: "민감 (2)", detail: "미세한 먼지도 조기 경고")
            ],
            visualKind: .glassDirtStreak
        ),
        .init(
            key: ESCI2Key.sensorGlassStatus,
            title: "센서 유리 오염 상태",
            summary: "현재 스캐너 내부 유리면에 먼지·얼룩이 감지되었는지 표시합니다.",
            plainTip: "1(오염 경고)이 뜨면 앞 커버를 열고 안쪽 유리 2곳을 안경닦이 천으로 닦은 뒤 다시 스캔하세요.",
            valueGuide: "0 = 깨끗함 (정상), 1 = 오염 경고 (유리 청소 필요)",
            appDefault: "읽기 전용",
            access: .readOnly,
            category: .powerAndSensor,
            visualKind: .glassDirtStreak
        ),
        .init(
            key: ESCI2Key.powerSaveTime,
            title: "절전 모드 진입 시간 (분)",
            summary: "스캐너를 사용하지 않고 대기할 때 절전(슬립) 상태로 들어가는 시간입니다.",
            plainTip: "절전 중에도 스캔을 시작하면 자동으로 깨어납니다. 보통 10~15분이 전력 절약과 편의성의 균형이 좋습니다.",
            valueGuide: "1 ~ 120분",
            appDefault: "기기 값 유지 (기구·전원 탭에서 변경)",
            access: .deviceSetting,
            category: .powerAndSensor,
            presets: [
                .init(rawValue: 5, label: "5분", detail: "빠른 절전 진입"),
                .init(rawValue: 15, label: "15분 (권장)", detail: "일반 사무 환경 표준"),
                .init(rawValue: 30, label: "30분", detail: "자주 스캔할 때 여유 대기"),
                .init(rawValue: 60, label: "60분", detail: "1시간 대기 후 절전")
            ]
        ),
        .init(
            key: ESCI2Key.powerOffTime,
            title: "자동 전원 꺼짐 시간 (분)",
            summary: "일정 시간 동안 스캐너를 전혀 쓰지 않으면 전원을 완전히 끕니다.",
            plainTip: "Wi-Fi로 언제든 원격 스캔하려면 0(끄지 않음) 또는 480분(8시간)처럼 넉넉하게 두는 것이 좋습니다.",
            valueGuide: "0 = 끄지 않음, 30 / 60 / 120 / 240 / 480 / 720분",
            appDefault: "기기 값 유지 (기구·전원 탭에서 변경)",
            access: .deviceSetting,
            category: .powerAndSensor,
            presets: [
                .init(rawValue: 0, label: "끄지 않음 (0)", detail: "항상 대기 (Wi-Fi 원격 스캔에 편리)"),
                .init(rawValue: 60, label: "1시간 (60)", detail: "1시간 미사용 시 전원 꺼짐"),
                .init(rawValue: 240, label: "4시간 (240)", detail: "4시간 미사용 시 전원 꺼짐"),
                .init(rawValue: 480, label: "8시간 (480)", detail: "하루 업무 종료 후 자동 꺼짐")
            ]
        ),
        .init(
            key: ESCI2Key.directPowerOn,
            title: "전원 연결 시 자동 켜짐",
            summary: "전원 어댑터가 꽂히거나 멀티탭 스위치를 켤 때 전원 버튼을 누르지 않아도 스캐너가 바로 켜지게 합니다.",
            plainTip: "멀티탭으로 책상 기기를 한꺼번에 켜고 끄는 환경에서 1(켬)을 쓰면 편리합니다.",
            valueGuide: "0 = 끔 (전원 버튼으로 켜기), 1 = 켬 (전원 공급 시 자동 켜짐)",
            appDefault: "기기 값 유지",
            access: .deviceSetting,
            category: .powerAndSensor,
            presets: onOffPresets
        ),
        .init(
            key: ESCI2Key.documentLoaded,
            title: "급지대 용지 감지 상태",
            summary: "현재 스캐너 급지대(ADF)에 종이가 올려져 있는지 실시간으로 알려줍니다.",
            plainTip: "용지 자동 감지 스캔 기능이 이 센서 신호를 확인해 동작합니다.",
            valueGuide: "0 = 용지 없음, 1 = 용지 감지됨",
            appDefault: "읽기 전용",
            access: .readOnly,
            category: .powerAndSensor
        ),

        // MARK: - 카운터 · 정보
        .init(
            key: ESCI2Key.scanCounter,
            title: "총 스캔 매수",
            summary: "이 스캐너가 출고 이후 지금까지 스캔한 전체 용지 장수입니다.",
            plainTip: "기기 전체 사용량을 확인할 때 참고하세요.",
            valueGuide: "누적 매수 (매)",
            appDefault: "읽기 전용",
            access: .readOnly,
            category: .countersAndInfo
        ),
        .init(
            key: ESCI2Key.simplexScanCounter,
            title: "단면 스캔 매수",
            summary: "단면 모드로 스캔한 누적 장수입니다.",
            plainTip: "단면 사용 비중을 확인하는 통계값입니다.",
            valueGuide: "누적 매수 (매)",
            appDefault: "읽기 전용",
            access: .readOnly,
            category: .countersAndInfo
        ),
        .init(
            key: ESCI2Key.duplexScanCounter,
            title: "양면 스캔 매수",
            summary: "양면 모드로 스캔한 누적 장수입니다.",
            plainTip: "양면 사용 비중을 확인하는 통계값입니다.",
            valueGuide: "누적 매수 (매)",
            appDefault: "읽기 전용",
            access: .readOnly,
            category: .countersAndInfo
        ),
        .init(
            key: ESCI2Key.rollerKitCounter,
            title: "롤러 키트 사용 매수",
            summary: "급지 롤러 키트를 교체한 이후 지금까지 통과한 용지 매수입니다.",
            plainTip: "수명(200,000매)에 가까워지거나 급지 미끄러짐이 늘어나면 소모품·유지보수 탭에서 롤러 청소 또는 교체를 진행하세요.",
            valueGuide: "누적 매수 (매)",
            appDefault: "읽기 전용 (소모품 탭에서 교체 후 초기화)",
            access: .readOnly,
            category: .countersAndInfo
        ),
        .init(
            key: ESCI2Key.rollerKitLifeLimit,
            title: "롤러 키트 권장 수명",
            summary: "제조사가 권장하는 롤러 키트 교체 주기입니다.",
            plainTip: "롤러 키트 사용 매수가 이 값에 도달하면 교체를 권장합니다.",
            valueGuide: "200,000매",
            appDefault: "읽기 전용",
            access: .readOnly,
            category: .countersAndInfo
        ),
        .init(
            key: ESCI2Key.pickupRollerCounter,
            title: "픽업 롤러 사용 매수",
            summary: "종이를 집어 올리는 픽업 롤러의 누적 사용 매수입니다.",
            plainTip: "종이가 잘 안 들어가고 헛돌면 롤러 클리닝이나 교체가 필요합니다.",
            valueGuide: "누적 매수 (매)",
            appDefault: "읽기 전용",
            access: .readOnly,
            category: .countersAndInfo
        ),
        .init(
            key: ESCI2Key.pickupRollerLifeLimit,
            title: "픽업 롤러 권장 수명",
            summary: "픽업 롤러 교체 권장 매수입니다.",
            plainTip: "픽업 롤러 사용 매수와 비교해 잔여 수명을 확인하세요.",
            valueGuide: "매",
            appDefault: "읽기 전용",
            access: .readOnly,
            category: .countersAndInfo
        ),
        .init(
            key: ESCI2Key.retardRollerCounter,
            title: "분리(리타드) 롤러 사용 매수",
            summary: "종이가 두 장씩 붙어 들어가지 않도록 분리하는 롤러의 사용 매수입니다.",
            plainTip: "이중급지가 잦아졌다면 분리 롤러 청소나 교체를 확인하세요.",
            valueGuide: "누적 매수 (매)",
            appDefault: "읽기 전용",
            access: .readOnly,
            category: .countersAndInfo
        ),
        .init(
            key: ESCI2Key.retardRollerLifeLimit,
            title: "분리(리타드) 롤러 권장 수명",
            summary: "분리 롤러 교체 권장 매수입니다.",
            plainTip: "분리 롤러 사용 매수와 비교해 잔여 수명을 확인하세요.",
            valueGuide: "매",
            appDefault: "읽기 전용",
            access: .readOnly,
            category: .countersAndInfo
        ),
        .init(
            key: ESCI2Key.separationPadCounter,
            title: "분리 패드 사용 매수",
            summary: "종이 분리 패드의 누적 사용 매수입니다.",
            plainTip: "패드가 마모되면 여러 장이 한꺼번에 딸려 들어갈 수 있습니다.",
            valueGuide: "누적 매수 (매)",
            appDefault: "읽기 전용",
            access: .readOnly,
            category: .countersAndInfo
        ),
        .init(
            key: ESCI2Key.separationPadLifeLimit,
            title: "분리 패드 권장 수명",
            summary: "분리 패드 교체 권장 매수입니다.",
            plainTip: "분리 패드 사용 매수와 비교해 교체 시기를 판단하세요.",
            valueGuide: "매",
            appDefault: "읽기 전용",
            access: .readOnly,
            category: .countersAndInfo
        ),
        .init(
            key: ESCI2Key.paperJamCounter,
            title: "용지 걸림 누적 횟수",
            summary: "지금까지 급지 중 용지가 걸린 총 횟수입니다.",
            plainTip: "짧은 기간에 자주 늘어난다면 롤러 청소나 용지 정리(부채질)를 확인하세요.",
            valueGuide: "누적 횟수 (회)",
            appDefault: "읽기 전용",
            access: .readOnly,
            category: .countersAndInfo
        ),
        .init(
            key: ESCI2Key.ultraSonicDoubleFeedCounter,
            title: "이중급지 감지 누적 횟수",
            summary: "초음파 센서가 두 장 겹침을 감지해 멈춘 총 횟수입니다.",
            plainTip: "이중급지가 잦으면 분리 롤러가 닳았거나 종이가 정전기로 붙어 있을 수 있습니다.",
            valueGuide: "누적 횟수 (회)",
            appDefault: "읽기 전용",
            access: .readOnly,
            category: .countersAndInfo
        ),
        .init(
            key: ESCI2Key.paperProtectionCounter,
            title: "원고 보호 정지 누적 횟수",
            summary: "원고 찢어짐 보호 기능이 작동해 급지를 멈춘 누적 횟수입니다.",
            plainTip: "스테이플이나 접힌 모서리를 제거한 뒤 다시 급지하세요.",
            valueGuide: "누적 횟수 (회)",
            appDefault: "읽기 전용",
            access: .readOnly,
            category: .countersAndInfo
        ),
        .init(
            key: ESCI2Key.errorStatus,
            title: "현재 오류 상태",
            summary: "스캐너에 현재 발생한 하드웨어 오류 여부입니다.",
            plainTip: "0이면 정상입니다. 0이 아니면 커버 열림·용지 걸림·오염 상태를 확인하세요.",
            valueGuide: "0 = 정상, 그 외 = 오류 발생",
            appDefault: "읽기 전용",
            access: .readOnly,
            category: .countersAndInfo
        ),
        .init(
            key: ESCI2Key.errorCode,
            title: "세부 오류 코드",
            summary: "오류 발생 시 서비스 점검에 쓰이는 상세 코드입니다.",
            plainTip: "정상 상태에서는 0으로 표시됩니다.",
            valueGuide: "0 = 정상",
            appDefault: "읽기 전용",
            access: .readOnly,
            category: .countersAndInfo
        ),
        .init(
            key: ESCI2Key.productName,
            title: "스캐너 모델명",
            summary: "현재 연결된 스캐너의 공식 하드웨어 모델명입니다.",
            plainTip: "정상 연결 시 DS-785W(또는 ES02C2)로 표시됩니다.",
            valueGuide: "문자열",
            appDefault: "읽기 전용",
            access: .readOnly,
            category: .countersAndInfo
        ),
        .init(
            key: ESCI2Key.productVersion,
            title: "펌웨어 버전",
            summary: "스캐너 본체에 설치된 내장 소프트웨어(펌웨어) 버전입니다.",
            plainTip: "기기 점검이나 지원 문의 시 참고하는 정보입니다.",
            valueGuide: "문자열",
            appDefault: "읽기 전용",
            access: .readOnly,
            category: .countersAndInfo
        ),
        .init(
            key: ESCI2Key.serialNumber,
            title: "제품 일련번호",
            summary: "스캐너 본체 고유 일련번호(시리얼 넘버)입니다.",
            plainTip: "A/S 접수나 기기 구분 시 확인할 수 있습니다.",
            valueGuide: "문자열",
            appDefault: "읽기 전용",
            access: .readOnly,
            category: .countersAndInfo
        )
    ]

    private static let orderedKeys: [String] = entries.map(\.key)
    private static let catalog: [String: ESCI2RegisterInfo] = Dictionary(
        entries.map { ($0.key, $0) },
        uniquingKeysWith: { first, _ in first }
    )
}
