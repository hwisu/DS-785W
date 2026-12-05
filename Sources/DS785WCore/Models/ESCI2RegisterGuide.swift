import Foundation

/// Human-readable Korean guide for `ESCI2Scanner` KVC registers shown in the Studio "레지스터" tab.
/// - `valueGuide`: what the raw integer/bool values mean.
/// - `appDefault`: what DS-785W Studio writes before each scan (300 dpi 고속 / 600 dpi 고급).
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
    private static let hq = "600 고급"

    private static let entries: [ESCI2RegisterInfo] = [
        // 해상도 · 영역
        .init(key: ESCI2Key.xResolution, title: "가로 해상도 (dpi)",
              summary: "CIS 센서가 가로 방향으로 읽는 광학 해상도입니다.",
              valueGuide: "광학 50, 75, 100, 150, 200, 240, 300, 360, 400, 600 dpi.",
              appDefault: "\(fast): 300 · \(hq): 600 (광학 최대)", access: .scanSetting),
        .init(key: ESCI2Key.yResolution, title: "세로 해상도 (dpi)",
              summary: "급지 방향(세로) 해상도입니다. 보통 가로 해상도와 같게 설정합니다.",
              valueGuide: "광학 50~600 dpi.",
              appDefault: "\(fast): 300 · \(hq): 600 (광학 최대)", access: .scanSetting),
        .init(key: ESCI2Key.scanAreaInPixel, title: "스캔 영역 (픽셀)",
              summary: "한 장에서 캡처할 최대 영역입니다. 자동 재단 시 넓게 잡고 실제 용지만 잘라냅니다.",
              valueGuide: "{x, y, 폭, 높이} 픽셀. 표준 ADF 최대 8.50\" × 15.50\" (명함~리걸).",
              appDefault: "자동 재단: 8.50\" × 15.50\" 창 (해상도에 맞춰 픽셀 환산)", access: .scanSetting),
        .init(key: ESCI2Key.maxScanSize, title: "최대 스캔 크기 (인치)",
              summary: "일반 모드에서 기기가 지원하는 최대 용지 크기입니다.",
              valueGuide: "8.50\" × 15.50\"", appDefault: "읽기 전용", access: .readOnly),
        .init(key: ESCI2Key.maxScanSizeInLongLength, title: "장척 최대 크기 (인치)",
              summary: "긴 용지(장척) 모드에서의 최대 길이입니다.",
              valueGuide: "8.50\" × 240.00\"", appDefault: "읽기 전용", access: .readOnly),

        // 색 · 전송 형식
        .init(key: ESCI2Key.colorFormat, title: "색상 형식",
              summary: "컬러/그레이/단일 채널 8bit 출력 형식입니다 (흑백 1bit는 Mac에서 적응형 이진화).",
              valueGuide: "1800 = 컬러 24bit, 2056 = 그레이 8bit, 264/520/1032 = R/G/B 단일 채널 8bit",
              appDefault: "컬러 24bit (자동 모드에서 페이지별 컬러·회색조·흑백 분리)", access: .scanSetting),
        .init(key: ESCI2Key.imageFormat, title: "전송 형식",
              summary: "DS-785W 하드웨어가 Mac으로 보내는 데이터 형식입니다.",
              valueGuide: "1 = 하드웨어 JPEG (DS-785W 전용 전송 형식)",
              appDefault: "1 (JPEG)", access: .readOnly),
        .init(key: ESCI2Key.jpegQuality, title: "하드웨어 JPEG 품질",
              summary: "스캐너 내부 JPEG 압축 품질입니다. 높을수록 원본 디테일이 잘 보존됩니다.",
              valueGuide: "1~100",
              appDefault: "\(fast): 90 · \(hq): 98", access: .scanSetting),
        .init(key: ESCI2Key.gammaMode, title: "감마 곡선",
              summary: "스캐너가 밝기 값을 기록하는 곡선입니다. 감마 1.8(UG18)로 받아 자연스러운 밝기와 색감을 유지합니다.",
              valueGuide: "3 = 감마 1.0(선형), 4 = 감마 1.8 (DS-785W 지원 값)",
              appDefault: "4 (감마 1.8)", access: .scanSetting),
        .init(key: ESCI2Key.colorMatrixMode, title: "색 변환 행렬",
              summary: "센서 RGB를 표준 sRGB 색공간으로 바꾸는 스캐너 공장 보정 행렬(#CMX UNIT)입니다.",
              valueGuide: "기기 공장 보정 행렬 (UNIT)",
              appDefault: "기기 보정 행렬 유지 (표준 sRGB 색재현)", access: .readOnly),
        .init(key: ESCI2Key.eDocumentMode, title: "전자문서 최적화 (#eDC)",
              summary: "스캐너 내부 전자문서 보정 모드를 켜거나 끕니다.",
              valueGuide: "0 = 끔 (OFF), 1 = 켬 (ON)",
              appDefault: "0 (끔, Mac 보정 우선)", access: .scanSetting),

        // 재단 · 기울기 · 급지
        .init(key: ESCI2Key.autoCropping, title: "하드웨어 자동 재단",
              summary: "스캐너가 용지 크기를 감지해 바깥 배경을 잘라냅니다. 600 dpi 고급에서는 오버스캔 후 Mac에서 정밀 재단합니다.",
              valueGuide: "0 = 끔, 1 = 켬",
              appDefault: "\(fast): 1 · \(hq): 0 (오버스캔 후 Mac 재단)", access: .scanSetting),
        .init(key: ESCI2Key.autoCroppingInscribed, title: "내접 재단 마진 (#CRP)",
              summary: "기울어진 용지의 모서리 배경이 남지 않도록 안쪽으로 살짝 줄여 자릅니다.",
              valueGuide: "-20~+20 (음수일수록 안쪽 재단)",
              appDefault: "\(fast): -3 · \(hq): 미사용", access: .scanSetting),
        .init(key: ESCI2Key.overScan, title: "오버스캔 (#ADF OVSN)",
              summary: "용지 경계 바깥까지 여유 있게 읽어 600 dpi Mac 재단·기울기 보정 정확도를 높입니다.",
              valueGuide: "0 = 끔, 1 = 켬",
              appDefault: "\(fast): 0 · \(hq): 1", access: .scanSetting),
        .init(key: ESCI2Key.skewCorrection, title: "하드웨어 기울기 보정",
              summary: "300 dpi 고속 모드에서 스캐너 내부에서 비뚤어진 용지를 바로잡습니다.",
              valueGuide: "0 = 끔, 1 = 켬",
              appDefault: "\(fast): 1 · \(hq): 0 (Mac에서 네 변 직선 피팅으로 보정)", access: .scanSetting),
        .init(key: ESCI2Key.paperEndDetection, title: "용지 끝 감지 (#ADF PEDT)",
              summary: "용지 뒤끝이 지나가면 즉시 캡처를 멈춰 짧은 용지도 빠르게 처리합니다.",
              valueGuide: "0 = 끔, 1 = 켬",
              appDefault: "1 (두 프로필 공통)", access: .scanSetting),
        .init(key: ESCI2Key.duplex, title: "양면 스캔",
              summary: "앞·뒷면을 한 번에 읽습니다.",
              valueGuide: "0 = 단면, 1 = 양면",
              appDefault: "1 (빈 뒷면은 Mac에서 자동 제거)", access: .scanSetting),
        .init(key: ESCI2Key.pagesToBeScanned, title: "스캔 매수 제한",
              summary: "한 번에 급지할 최대 장수입니다.",
              valueGuide: "0 = 급지대에 있는 전부, 1~999",
              appDefault: "0", access: .scanSetting),
        .init(key: ESCI2Key.documentFeederBGLevelFront, title: "전면 배경판 색 (보정값)",
              summary: "급지 경로 뒤 배경판의 RGB와 허용 폭입니다. 600 dpi Mac 자동 재단에 사용합니다.",
              valueGuide: "R·G·B·Mono 값과 각 허용 폭",
              appDefault: "읽기 전용 (스캔마다 자동 참조)", access: .readOnly),
        .init(key: ESCI2Key.documentFeederBGLevelBack, title: "후면 배경판 색 (보정값)",
              summary: "뒷면 배경판의 RGB와 허용 폭입니다.",
              valueGuide: "R·G·B·Mono 값과 각 허용 폭",
              appDefault: "읽기 전용 (스캔마다 자동 참조)", access: .readOnly),

        // 기구 보정
        .init(key: ESCI2Key.documentTopCorrectionFront, title: "전면 상단 시작 위치 보정",
              summary: "앞면 캡처가 시작되는 위치를 앞뒤로 미세 조정합니다. 상단이 잘리거나 여백이 생길 때 사용합니다.",
              valueGuide: "-30~+30 (0.1mm 단위, ±3.0mm)",
              appDefault: "기기 값 유지 (기구·전원 탭에서 변경)", access: .deviceSetting),
        .init(key: ESCI2Key.documentTopCorrectionBack, title: "후면 상단 시작 위치 보정",
              summary: "뒷면 캡처 시작 위치를 미세 조정합니다.",
              valueGuide: "-30~+30 (0.1mm 단위, ±3.0mm)",
              appDefault: "기기 값 유지 (기구·전원 탭에서 변경)", access: .deviceSetting),
        .init(key: ESCI2Key.documentDriveCorrectionFront, title: "모터 이송 배율 보정",
              summary: "롤러 마모 등으로 세로 길이가 늘거나 줄 때 급지 모터 이송 배율(MAGF)을 맞춥니다.",
              valueGuide: "-40~+40 (0 = 공장 기준)",
              appDefault: "기기 값 유지 (기구·전원 탭에서 변경)", access: .deviceSetting),

        // 이중급지 · 보호 · 특수 용지
        .init(key: ESCI2Key.doubleFeedDetection, title: "초음파 이중급지 감지",
              summary: "두 장이 겹쳐 들어가면 초음파로 감지해 멈춥니다.",
              valueGuide: "0 = 끔 (DFL0), 1 = 표준 (DFL1)",
              appDefault: "1 (표준)", access: .scanSetting),
        .init(key: ESCI2Key.adfPaperProtection, title: "원고 보호 (#APL ESP)",
              summary: "급지 이상(구김·스테이플) 감지 시 원고가 찢어지기 전에 급지를 멈춥니다.",
              valueGuide: "0 = 끔 (NONE), 1 = 켬 (ESP)",
              appDefault: "0 (기기 기본값 유지)", access: .scanSetting),
        .init(key: ESCI2Key.laminatedPaperMode, title: "코팅지 모드 (#LAM)",
              summary: "코팅지·광택지의 미끄러짐과 오감지를 줄입니다.",
              valueGuide: "0 = 끔, 1 = 켬", appDefault: "0", access: .scanSetting),

        // 전원 · 센서
        .init(key: ESCI2Key.documentLoaded, title: "급지대 용지 유무",
              summary: "급지대에 용지가 놓여 있는지 나타냅니다.",
              valueGuide: "0 = 없음, 1 = 있음", appDefault: "읽기 전용", access: .readOnly),
        .init(key: ESCI2Key.powerSaveTime, title: "절전 진입 시간",
              summary: "대기 상태에서 절전 모드로 들어가는 시간입니다.",
              valueGuide: "1~120분", appDefault: "기기 값 유지 (기구·전원 탭에서 변경)", access: .deviceSetting),
        .init(key: ESCI2Key.powerOffTime, title: "자동 전원 꺼짐",
              summary: "사용하지 않을 때 전원이 꺼지는 시간입니다.",
              valueGuide: "0(끄지 않음), 30, 60, 120, 240, 480, 720분", appDefault: "기기 값 유지 (기구·전원 탭에서 변경)", access: .deviceSetting),
        .init(key: ESCI2Key.sensorGlassDirtSensitivity, title: "유리 오염 감지 민감도",
              summary: "센서 유리의 먼지(세로줄 원인)를 감지하는 민감도입니다.",
              valueGuide: "0 = 감지 끔, 1 = 표준(LOW), 2 = 민감(NORM)", appDefault: "기기 값 유지 (기구·전원 탭에서 변경)", access: .deviceSetting),
        .init(key: ESCI2Key.sensorGlassStatus, title: "유리 오염 상태",
              summary: "센서 유리 오염 감지 결과입니다.",
              valueGuide: "0 = 정상, 1 = 오염 경고", appDefault: "읽기 전용", access: .readOnly),

        // 카운터 · 정보
        .init(key: ESCI2Key.scanCounter, title: "총 스캔 매수",
              summary: "기기 누적 스캔 매수입니다.", valueGuide: "매", appDefault: "읽기 전용", access: .readOnly),
        .init(key: ESCI2Key.simplexScanCounter, title: "단면 스캔 매수",
              summary: "단면 누적 스캔 매수입니다.", valueGuide: "매", appDefault: "읽기 전용", access: .readOnly),
        .init(key: ESCI2Key.duplexScanCounter, title: "양면 스캔 매수",
              summary: "양면 누적 스캔 매수입니다.", valueGuide: "매", appDefault: "읽기 전용", access: .readOnly),
        .init(key: ESCI2Key.rollerKitCounter, title: "롤러 키트 사용량",
              summary: "롤러 어셈블리 키트 교체 후 급지 매수입니다.", valueGuide: "매", appDefault: "읽기 전용", access: .readOnly),
        .init(key: ESCI2Key.rollerKitLifeLimit, title: "롤러 키트 수명",
              summary: "롤러 키트 교체 권장 매수입니다.", valueGuide: "200,000매", appDefault: "읽기 전용", access: .readOnly),
        .init(key: ESCI2Key.paperJamCounter, title: "용지 걸림 횟수",
              summary: "누적 용지 걸림 횟수입니다.", valueGuide: "회", appDefault: "읽기 전용", access: .readOnly),
        .init(key: ESCI2Key.ultraSonicDoubleFeedCounter, title: "이중급지 감지 횟수",
              summary: "초음파 이중급지 누적 감지 횟수입니다.", valueGuide: "회", appDefault: "읽기 전용", access: .readOnly),
        .init(key: ESCI2Key.paperProtectionCounter, title: "원고 보호 정지 횟수",
              summary: "원고 보호 기능으로 급지가 정지된 누적 횟수입니다.", valueGuide: "회", appDefault: "읽기 전용", access: .readOnly),
        .init(key: ESCI2Key.errorStatus, title: "오류 상태",
              summary: "현재 기기 오류 상태 코드입니다.", valueGuide: "0 = 정상", appDefault: "읽기 전용", access: .readOnly),
        .init(key: ESCI2Key.errorCode, title: "세부 오류 코드",
              summary: "세부 하드웨어 오류 코드입니다.", valueGuide: "0 = 정상", appDefault: "읽기 전용", access: .readOnly),
        .init(key: ESCI2Key.productName, title: "모델명",
              summary: "연결된 스캐너 모델명입니다.", valueGuide: "문자열", appDefault: "읽기 전용", access: .readOnly),
        .init(key: ESCI2Key.productVersion, title: "펌웨어 버전",
              summary: "스캐너 펌웨어 버전입니다.", valueGuide: "문자열", appDefault: "읽기 전용", access: .readOnly),
        .init(key: ESCI2Key.serialNumber, title: "일련번호",
              summary: "기기 일련번호입니다.", valueGuide: "문자열", appDefault: "읽기 전용", access: .readOnly)
    ]

    private static let orderedKeys: [String] = entries.map(\.key)
    private static let catalog: [String: ESCI2RegisterInfo] = Dictionary(
        entries.map { ($0.key, $0) },
        uniquingKeysWith: { first, _ in first }
    )
}
