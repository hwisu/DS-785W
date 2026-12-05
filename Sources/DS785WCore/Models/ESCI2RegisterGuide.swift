import Foundation

/// Human-readable Korean guide for `ESCI2Scanner` KVC registers shown in the Studio "레지스터" tab.
/// - `valueGuide`: what the raw integer/bool values mean.
/// - `appDefault`: what DS-785W Studio writes before each scan (300 dpi 고속 / 1200 dpi 고급).
///   "기기 값 유지" means the app never touches the register, so the scanner's own stored value applies.
public struct ESCI2RegisterInfo: Sendable, Hashable {
    public enum Access: String, Sendable {
        case scanSetting = "스캔 설정"
        case deviceSetting = "기기 저장 설정"
        case readOnly = "읽기 전용"
    }

    public let key: String
    public let title: String
    public let summary: String
    public let valueGuide: String
    public let appDefault: String
    public let access: Access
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
            case 0x0808: return "그레이 8bit"
            case 0x0810: return "그레이 16bit"
            case 0x0801: return "흑백 1bit"
            case 0x0108, 0x0208, 0x0408: return "단일 채널 8bit"
            default: return nil
            }
        case ESCI2Key.imageFormat:
            return [0: "무압축 RAW", 1: "JPEG"][raw]
        case ESCI2Key.gammaMode:
            return [0x03: "감마 1.0 (선형)", 0x04: "감마 1.8", 0x22: "감마 2.2"][raw]
        case ESCI2Key.quietMode:
            return [0: "기기 설정 따름", 1: "끔", 2: "켬"][raw]
        case ESCI2Key.doubleFeedDetection:
            return [0: "끔", 1: "표준", 2: "고감도"][raw]
        case ESCI2Key.sensorGlassDirtSensitivity:
            return [0: "감지 끔", 1: "표준", 2: "민감"][raw]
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
        ESCI2Key.detectBlankPageEnabled, ESCI2Key.detectColorTypeEnabled, ESCI2Key.imagePaperProtection,
        ESCI2Key.laminatedPaperMode, ESCI2Key.cardScanning, ESCI2Key.directPowerOn, ESCI2Key.documentLoaded,
        ESCI2Key.autoFeedingMode, ESCI2Key.continuousAutoFeedingMode, ESCI2Key.adminLockEnabled,
        ESCI2Key.nonConnectPowerOff, ESCI2Key.lengthDoubleFeedDetection, ESCI2Key.imageDoubleFeedDetection,
        ESCI2Key.eDocumentMode, ESCI2Key.passportCRSheet, ESCI2Key.carrierSheetDetection
    ]

    private static let fast = "300 고속"
    private static let hq = "1200 고급"

    private static let entries: [ESCI2RegisterInfo] = [
        // 해상도 · 영역
        .init(key: ESCI2Key.xResolution, title: "가로 해상도 (dpi)",
              summary: "CIS 센서가 가로 방향으로 읽는 광학 해상도입니다.",
              valueGuide: "광학 50~600 dpi. 1200 dpi는 하드웨어가 아니라 600 dpi 촬영 후 Mac에서 업스케일합니다.",
              appDefault: "\(fast): 300 · \(hq): 600 (광학)", access: .scanSetting),
        .init(key: ESCI2Key.yResolution, title: "세로 해상도 (dpi)",
              summary: "급지 방향(세로) 해상도입니다. 보통 가로 해상도와 같게 설정합니다.",
              valueGuide: "광학 50~600 dpi.",
              appDefault: "\(fast): 300 · \(hq): 600 (광학)", access: .scanSetting),
        .init(key: ESCI2Key.functionalUnitType, title: "급지 유닛",
              summary: "원고를 읽는 장치 종류입니다. DS-785W는 자동 급지대(ADF) 전용입니다.",
              valueGuide: "2 = ADF 급지대",
              appDefault: "2 (ADF)", access: .scanSetting),
        .init(key: ESCI2Key.scanAreaInPixel, title: "스캔 영역 (픽셀)",
              summary: "한 장에서 캡처할 최대 영역입니다. 자동 재단 시 넓게 잡고 실제 용지만 잘라냅니다.",
              valueGuide: "{x, y, 폭, 높이} 픽셀. 자동 재단 시 최대 8.55\" × 15\" (명함~리걸).",
              appDefault: "자동 재단: 8.55\" × 15\" 창 (해상도에 맞춰 픽셀 환산)", access: .scanSetting),
        .init(key: ESCI2Key.maxScanSize, title: "최대 스캔 크기 (인치)",
              summary: "일반 모드에서 기기가 지원하는 최대 용지 크기입니다.",
              valueGuide: "{폭, 높이} 인치", appDefault: "읽기 전용", access: .readOnly),
        .init(key: ESCI2Key.maxScanSizeInLongLength, title: "장척 최대 크기 (인치)",
              summary: "긴 용지(장척) 모드에서의 최대 길이입니다.",
              valueGuide: "{폭, 높이} 인치", appDefault: "읽기 전용", access: .readOnly),

        // 색 · 전송 형식
        .init(key: ESCI2Key.colorFormat, title: "색상 형식",
              summary: "컬러/그레이/흑백 및 채널당 비트 수입니다.",
              valueGuide: "1800 = 컬러 24bit, 2056 = 그레이 8bit, 2049 = 흑백 1bit, 1808 = 컬러 48bit",
              appDefault: "컬러 24bit (두 프로필 공통)", access: .scanSetting),
        .init(key: ESCI2Key.imageFormat, title: "전송 형식",
              summary: "스캐너가 PC로 보내는 데이터 형식입니다. JPEG는 빠르고, RAW는 화질 손실이 없습니다.",
              valueGuide: "0 = 무압축 RAW, 1 = JPEG",
              appDefault: "\(fast): 1 (JPEG) · \(hq): 0 (RAW)", access: .scanSetting),
        .init(key: ESCI2Key.jpegQuality, title: "하드웨어 JPEG 품질",
              summary: "전송 형식이 JPEG일 때 스캐너 내부 압축 품질입니다. 높을수록 선명하지만 전송량이 늘어납니다.",
              valueGuide: "1~100",
              appDefault: "\(fast): 80 · \(hq): JPEG로 전송될 때만 96~100", access: .scanSetting),
        .init(key: ESCI2Key.gammaMode, title: "감마 곡선",
              summary: "스캐너가 밝기 값을 기록하는 곡선입니다. 표준 sRGB(2.2)로 받아야 자연스러운 밝기와 색감이 유지됩니다.",
              valueGuide: "3 = 감마 1.0(선형), 4 = 감마 1.8, 34 = 감마 2.2",
              appDefault: "2.2 (두 프로필 공통, 미지원 시 1.8)", access: .scanSetting),
        .init(key: ESCI2Key.colorMatrixMode, title: "색 변환 행렬",
              summary: "센서 RGB를 표준 sRGB 색공간으로 바꾸는 스캐너 내부 공장 보정 행렬 사용 여부입니다.",
              valueGuide: "0 = 사용 안 함(미보정 센서 원본)",
              appDefault: "기기 보정 행렬 유지 (표준 sRGB 색재현)", access: .scanSetting),
        .init(key: ESCI2Key.skipImageEnhancement, title: "스캐너 내부 보정 생략",
              summary: "켜면 스캐너 내부 보정(샤픈 등)을 건너뛰고 센서 원본을 그대로 받습니다.",
              valueGuide: "0 = 내부 보정 사용, 1 = 생략(원본)",
              appDefault: "\(fast): 0 · \(hq): 1 (Mac에서 보정)", access: .scanSetting),
        .init(key: ESCI2Key.detectColorTypeEnabled, title: "컬러/흑백 자동 판별",
              summary: "원고가 컬러인지 흑백인지 스캐너가 자동으로 판별합니다.",
              valueGuide: "0 = 끔, 1 = 켬",
              appDefault: "0 (항상 컬러)", access: .scanSetting),

        // 화질 보정
        .init(key: ESCI2Key.brightness, title: "밝기",
              summary: "스캐너 내부 밝기 보정입니다.",
              valueGuide: "0 = 보정 없음, +는 밝게, -는 어둡게",
              appDefault: "0 (두 프로필 공통)", access: .scanSetting),
        .init(key: ESCI2Key.contrast, title: "대비",
              summary: "스캐너 내부 대비 보정입니다.",
              valueGuide: "0 = 보정 없음",
              appDefault: "0 (두 프로필 공통)", access: .scanSetting),
        .init(key: ESCI2Key.threshold, title: "흑백 임계값",
              summary: "흑백 1bit 모드에서 검정/흰색을 가르는 기준입니다.",
              valueGuide: "0~255 (128 = 중간). 흑백 모드에서만 적용",
              appDefault: "128 (흑백 모드일 때만)", access: .scanSetting),
        .init(key: ESCI2Key.backgroundRemoval, title: "배경 제거",
              summary: "종이 바탕색(누런 기·회색)을 스캐너 내부에서 흰색으로 날리는 기능입니다.",
              valueGuide: "0 = 끔, 값이 클수록 강하게",
              appDefault: "0 (고급은 Mac에서 조명 정규화로 처리)", access: .scanSetting),
        .init(key: ESCI2Key.sharpnessFilterLevel, title: "선명도 필터",
              summary: "스캐너 내부 샤픈(윤곽 강조) 단계입니다.",
              valueGuide: "0 = 끔, 값이 클수록 강하게",
              appDefault: "0 (고급은 Mac에서 적응형 샤픈)", access: .scanSetting),
        .init(key: ESCI2Key.lightIntensityFB, title: "전면 광원 세기",
              summary: "앞면 CIS LED 밝기입니다.",
              valueGuide: "기기 고유 단계값",
              appDefault: "기기 값 유지", access: .scanSetting),
        .init(key: ESCI2Key.lightIntensityBack, title: "후면 광원 세기",
              summary: "뒷면 CIS LED 밝기입니다. 양면 밝기 편차를 맞출 때 사용합니다.",
              valueGuide: "기기 고유 단계값",
              appDefault: "기기 값 유지", access: .scanSetting),

        // 재단 · 기울기 · 급지
        .init(key: ESCI2Key.autoCropping, title: "하드웨어 자동 재단",
              summary: "스캐너가 용지 크기를 감지해 바깥 배경을 잘라냅니다. 600 dpi에서는 지원되지 않아 Mac에서 재단합니다.",
              valueGuide: "0 = 끔, 1 = 켬",
              appDefault: "\(fast): 1 · \(hq): 지원 시 1, 아니면 0 + 오버스캔 후 Mac 재단", access: .scanSetting),
        .init(key: ESCI2Key.autoCroppingInscribed, title: "내접 재단",
              summary: "기울어진 용지의 모서리 배경이 남지 않도록 용지 안쪽 기준으로 자릅니다.",
              valueGuide: "0 = 외접(용지 전체 포함), 1 = 내접(안쪽)",
              appDefault: "\(fast): 1 · \(hq): 0", access: .scanSetting),
        .init(key: ESCI2Key.overScan, title: "오버스캔",
              summary: "용지 경계 바깥까지 여유 있게 읽어 가장자리 잘림을 막습니다.",
              valueGuide: "0 = 끔, 1 = 켬",
              appDefault: "0 (재단용 오버스캔 미지원 시에만 1)", access: .scanSetting),
        .init(key: ESCI2Key.overScanForCropping, title: "재단용 오버스캔",
              summary: "소프트웨어 재단을 위해 네 변 모두 배경이 보이도록 넓게 읽습니다.",
              valueGuide: "0 = 끔, 1 = 켬",
              appDefault: "\(fast): 0 · \(hq): 1 (600 dpi Mac 재단·기울기 보정용)", access: .scanSetting),
        .init(key: ESCI2Key.skewCorrection, title: "하드웨어 기울기 보정",
              summary: "스캐너 내부에서 비뚤어진 용지를 바로잡습니다.",
              valueGuide: "0 = 끔, 1 = 켬",
              appDefault: "\(fast): 1 · \(hq): 0 (Mac에서 네 변 직선 피팅으로 보정)", access: .scanSetting),
        .init(key: ESCI2Key.paperEndDetection, title: "용지 끝 감지",
              summary: "용지 뒤끝이 지나가면 즉시 캡처를 멈춰 짧은 용지도 빠르게 처리합니다.",
              valueGuide: "0 = 끔, 1 = 켬",
              appDefault: "1 (두 프로필 공통)", access: .scanSetting),
        .init(key: ESCI2Key.duplex, title: "양면 스캔",
              summary: "앞·뒷면을 한 번에 읽습니다.",
              valueGuide: "0 = 단면, 1 = 양면",
              appDefault: "1 (빈 뒷면은 자동 제거)", access: .scanSetting),
        .init(key: ESCI2Key.pagesToBeScanned, title: "스캔 매수 제한",
              summary: "한 번에 급지할 최대 장수입니다.",
              valueGuide: "0 = 급지대에 있는 전부",
              appDefault: "0", access: .scanSetting),
        .init(key: ESCI2Key.edgeFillWidthTop, title: "가장자리 채우기 (위)",
              summary: "이미지 위쪽 가장자리를 지정 폭만큼 단색으로 덮습니다.",
              valueGuide: "인치 단위 실수, 0 = 사용 안 함", appDefault: "\(hq): 0", access: .scanSetting),
        .init(key: ESCI2Key.edgeFillWidthBottom, title: "가장자리 채우기 (아래)",
              summary: "이미지 아래쪽 가장자리를 지정 폭만큼 단색으로 덮습니다.",
              valueGuide: "인치 단위 실수, 0 = 사용 안 함", appDefault: "\(hq): 0", access: .scanSetting),
        .init(key: ESCI2Key.edgeFillWidthLeft, title: "가장자리 채우기 (왼쪽)",
              summary: "이미지 왼쪽 가장자리를 지정 폭만큼 단색으로 덮습니다.",
              valueGuide: "인치 단위 실수, 0 = 사용 안 함", appDefault: "\(hq): 0", access: .scanSetting),
        .init(key: ESCI2Key.edgeFillWidthRight, title: "가장자리 채우기 (오른쪽)",
              summary: "이미지 오른쪽 가장자리를 지정 폭만큼 단색으로 덮습니다.",
              valueGuide: "인치 단위 실수, 0 = 사용 안 함", appDefault: "\(hq): 0", access: .scanSetting),
        .init(key: ESCI2Key.documentFeederBGLevelFront, title: "전면 배경판 색 (보정값)",
              summary: "급지 경로 뒤 배경판의 RGB와 허용 폭입니다. 용지/배경 구분(자동 재단)에 사용합니다.",
              valueGuide: "R·G·B·Mono 값과 각 허용 폭(딕셔너리)",
              appDefault: "읽기 전용 (스캔마다 읽어서 재단에 사용)", access: .readOnly),
        .init(key: ESCI2Key.documentFeederBGLevelBack, title: "후면 배경판 색 (보정값)",
              summary: "뒷면 배경판의 RGB와 허용 폭입니다.",
              valueGuide: "R·G·B·Mono 값과 각 허용 폭(딕셔너리)",
              appDefault: "읽기 전용 (스캔마다 읽어서 재단에 사용)", access: .readOnly),

        // 기구 보정
        .init(key: ESCI2Key.documentTopCorrectionFront, title: "전면 상단 시작 위치 보정",
              summary: "앞면 캡처가 시작되는 위치를 앞뒤로 미세 조정합니다. 상단이 잘리거나 여백이 생길 때 사용합니다.",
              valueGuide: "0 = 공장 기준, ± 단계값 (기기 내부 단위)",
              appDefault: "기기 값 유지 (기구·전원 탭에서 변경)", access: .deviceSetting),
        .init(key: ESCI2Key.documentTopCorrectionBack, title: "후면 상단 시작 위치 보정",
              summary: "뒷면 캡처 시작 위치를 미세 조정합니다.",
              valueGuide: "0 = 공장 기준, ± 단계값",
              appDefault: "기기 값 유지 (기구·전원 탭에서 변경)", access: .deviceSetting),
        .init(key: ESCI2Key.documentDriveCorrectionFront, title: "전면 이송 배율 보정",
              summary: "롤러 마모 등으로 세로 길이가 늘거나 줄 때 앞면 이송 배율을 맞춥니다.",
              valueGuide: "0 = 공장 기준, ± 단계값",
              appDefault: "기기 값 유지 (기구·전원 탭에서 변경)", access: .deviceSetting),
        .init(key: ESCI2Key.documentDriveCorrectionBack, title: "후면 이송 배율 보정",
              summary: "뒷면 세로 배율을 맞춥니다.",
              valueGuide: "0 = 공장 기준, ± 단계값",
              appDefault: "기기 값 유지 (기구·전원 탭에서 변경)", access: .deviceSetting),

        // 이중급지 · 보호 · 특수 용지
        .init(key: ESCI2Key.doubleFeedDetection, title: "초음파 이중급지 감지",
              summary: "두 장이 겹쳐 들어가면 초음파로 감지해 멈춥니다.",
              valueGuide: "0 = 끔, 1 = 표준, 2 = 고감도",
              appDefault: "1 (표준)", access: .scanSetting),
        .init(key: ESCI2Key.doubleFeedDetectionRangeOffset, title: "이중급지 감지 시작 위치",
              summary: "용지 앞끝에서 이 거리부터 감지합니다 (포스트잇·라벨 구간 건너뛰기).",
              valueGuide: "인치 단위 실수",
              appDefault: "사용 안 함 (구간 감지 모드에서만)", access: .scanSetting),
        .init(key: ESCI2Key.doubleFeedDetectionRangeLength, title: "이중급지 감지 구간 길이",
              summary: "감지를 수행할 구간의 길이입니다.",
              valueGuide: "인치 단위 실수",
              appDefault: "사용 안 함 (구간 감지 모드에서만)", access: .scanSetting),
        .init(key: ESCI2Key.behaviorWhenDoubleFeed, title: "이중급지 시 동작",
              summary: "이중급지를 감지했을 때 즉시 멈출지, 배출 후 멈출지 정합니다.",
              valueGuide: "기기 고유 코드",
              appDefault: "기기 값 유지", access: .scanSetting),
        .init(key: ESCI2Key.imagePaperProtection, title: "용지 보호 (이미지 기반)",
              summary: "용지가 비뚤게 말려 들어가면 찢어지기 전에 급지를 멈춥니다.",
              valueGuide: "0 = 끔, 1 = 켬",
              appDefault: "1", access: .scanSetting),
        .init(key: ESCI2Key.adfPaperProtection, title: "용지 보호 민감도",
              summary: "급지 이상(구김·스테이플)을 감지하는 민감도입니다.",
              valueGuide: "기기 고유 단계값",
              appDefault: "기기 값 유지", access: .deviceSetting),
        .init(key: ESCI2Key.quietMode, title: "저소음 모드",
              summary: "급지 속도를 낮춰 소음을 줄입니다. 얇거나 오래된 종이에 유리합니다.",
              valueGuide: "0 = 기기 설정 따름, 1 = 끔, 2 = 켬",
              appDefault: "1 (끔, 속도 우선)", access: .scanSetting),
        .init(key: ESCI2Key.laminatedPaperMode, title: "코팅지 모드",
              summary: "코팅지·광택지의 미끄러짐과 오감지를 줄입니다.",
              valueGuide: "0 = 끔, 1 = 켬", appDefault: "0", access: .scanSetting),
        .init(key: ESCI2Key.cardScanning, title: "카드 모드",
              summary: "플라스틱 카드 등 두꺼운 원고 급지용 모드입니다.",
              valueGuide: "0 = 끔, 1 = 켬", appDefault: "0", access: .scanSetting),
        .init(key: ESCI2Key.detectBlankPageEnabled, title: "하드웨어 빈 페이지 제거",
              summary: "스캐너가 빈 페이지를 감지해 버립니다.",
              valueGuide: "0 = 끔, 1 = 켬",
              appDefault: "\(fast): 1 · \(hq): 0 (Mac에서 판별)", access: .scanSetting),
        .init(key: ESCI2Key.detectBlankPageLevel, title: "빈 페이지 감지 강도",
              summary: "값이 클수록 옅은 내용이 있는 페이지도 빈 페이지로 판정합니다.",
              valueGuide: "기기 단계값",
              appDefault: "\(fast): 10", access: .scanSetting),

        // 자동 급지
        .init(key: ESCI2Key.autoFeedingMode, title: "자동 급지 모드 (AFM)",
              summary: "용지를 올려두면 연속으로 계속 급지·스캔하는 모드입니다.",
              valueGuide: "0 = 끔, 1 = 켬", appDefault: "기기 값 유지", access: .scanSetting),
        .init(key: ESCI2Key.autoFeedingModeTimeout, title: "자동 급지 대기 시간",
              summary: "AFM에서 다음 용지를 기다리는 시간입니다.",
              valueGuide: "기기 단위(초/분)", appDefault: "기기 값 유지", access: .scanSetting),
        .init(key: ESCI2Key.documentLoaded, title: "급지대 용지 유무",
              summary: "급지대에 용지가 놓여 있는지 나타냅니다.",
              valueGuide: "0 = 없음, 1 = 있음", appDefault: "읽기 전용", access: .readOnly),

        // 전원 · 센서
        .init(key: ESCI2Key.powerSaveTime, title: "절전 진입 시간",
              summary: "대기 상태에서 절전 모드로 들어가는 시간입니다.",
              valueGuide: "분", appDefault: "기기 값 유지 (기구·전원 탭에서 변경)", access: .deviceSetting),
        .init(key: ESCI2Key.powerOffTime, title: "자동 전원 꺼짐",
              summary: "사용하지 않을 때 전원이 꺼지는 시간입니다.",
              valueGuide: "분, 0 = 끄지 않음", appDefault: "기기 값 유지 (기구·전원 탭에서 변경)", access: .deviceSetting),
        .init(key: ESCI2Key.directPowerOn, title: "전원 연결 시 자동 켜짐",
              summary: "전원이 들어오면 버튼 없이 바로 켜집니다.",
              valueGuide: "0 = 끔, 1 = 켬", appDefault: "기기 값 유지 (기구·전원 탭에서 변경)", access: .deviceSetting),
        .init(key: ESCI2Key.sensorGlassDirtSensitivity, title: "유리 오염 감지 민감도",
              summary: "센서 유리의 먼지(세로줄 원인)를 감지하는 민감도입니다.",
              valueGuide: "0 = 감지 끔, 1 = 표준, 2 = 민감", appDefault: "기기 값 유지 (기구·전원 탭에서 변경)", access: .deviceSetting),
        .init(key: ESCI2Key.sensorGlassStatus, title: "유리 오염 상태",
              summary: "센서 유리 오염 감지 결과입니다.",
              valueGuide: "0 = 정상, 그 외 = 오염 경고", appDefault: "읽기 전용", access: .readOnly),

        // 카운터 · 정보
        .init(key: ESCI2Key.scanCounter, title: "총 스캔 매수",
              summary: "기기 누적 스캔 매수입니다.", valueGuide: "매", appDefault: "읽기 전용", access: .readOnly),
        .init(key: ESCI2Key.pickupRollerCounter, title: "픽업 롤러 사용량",
              summary: "픽업 롤러 교체 후 급지 매수입니다.", valueGuide: "매", appDefault: "읽기 전용", access: .readOnly),
        .init(key: ESCI2Key.rollerKitCounter, title: "롤러 키트 사용량",
              summary: "롤러 어셈블리 키트 교체 후 급지 매수입니다.", valueGuide: "매", appDefault: "읽기 전용", access: .readOnly),
        .init(key: ESCI2Key.rollerKitLifeLimit, title: "롤러 키트 수명",
              summary: "롤러 키트 교체 권장 매수입니다.", valueGuide: "매", appDefault: "읽기 전용", access: .readOnly),
        .init(key: ESCI2Key.paperJamCounter, title: "용지 걸림 횟수",
              summary: "누적 용지 걸림 횟수입니다.", valueGuide: "회", appDefault: "읽기 전용", access: .readOnly),
        .init(key: ESCI2Key.ultraSonicDoubleFeedCounter, title: "이중급지 감지 횟수",
              summary: "초음파 이중급지 누적 감지 횟수입니다.", valueGuide: "회", appDefault: "읽기 전용", access: .readOnly),
        .init(key: ESCI2Key.productVersion, title: "펌웨어 버전",
              summary: "스캐너 펌웨어 버전입니다.", valueGuide: "문자열", appDefault: "읽기 전용", access: .readOnly),
        .init(key: ESCI2Key.serialNumber, title: "일련번호",
              summary: "기기 일련번호입니다.", valueGuide: "문자열", appDefault: "읽기 전용", access: .readOnly),
        .init(key: ESCI2Key.workFolder, title: "임시 작업 폴더",
              summary: "스캔 중 페이지 임시 파일을 저장하는 폴더입니다. 앱이 자동 관리합니다.",
              valueGuide: "경로 문자열", appDefault: "앱 전용 임시 폴더 (변경 금지)", access: .readOnly)
    ]

    private static let orderedKeys: [String] = entries.map(\.key)
    private static let catalog: [String: ESCI2RegisterInfo] = Dictionary(
        entries.map { ($0.key, $0) },
        uniquingKeysWith: { first, _ in first }
    )
}
