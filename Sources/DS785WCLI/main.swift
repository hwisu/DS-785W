import Foundation
import CoreGraphics
import ImageIO
import Vision
import DS785WCore

struct CLIOptions {
    var command: String = "help"
    var positional: [String] = []
    var flags: Set<String> = []
    var values: [String: String] = [:]

    static func parse(_ args: [String]) -> CLIOptions {
        var opts = CLIOptions()
        guard args.count > 1 else { return opts }
        opts.command = args[1]
        var i = 2
        while i < args.count {
            let arg = args[i]
            if arg.hasPrefix("--") {
                let key = String(arg.dropFirst(2))
                if i + 1 < args.count, !args[i + 1].hasPrefix("--") {
                    opts.values[key] = args[i + 1]
                    i += 2
                } else {
                    opts.flags.insert(key)
                    i += 1
                }
            } else {
                opts.positional.append(arg)
                i += 1
            }
        }
        return opts
    }

    func targetOverride() async throws -> ScannerConnectionTarget? {
        if flags.contains("usb") {
            guard let usb = HybridDiscovery.discoverUSB().first else {
                throw DS785WBridgeError.usbScannerNotFound
            }
            return usb
        }
        if let ip = values["ip"], !ip.isEmpty {
            return .network(host: HybridDiscovery.sanitizeHost(ip), esciPort: DS785WConstants.esciNetworkPort, esclPort: 80)
        }
        if flags.contains("wifi") {
            let cfg = ScanPresetStore.shared.load()
            let known = HybridDiscovery.sanitizeHost(cfg.preferredScannerIP)
            let wifi = await HybridDiscovery.discoverWiFi(timeoutSeconds: 2.0, knownHost: known.isEmpty ? nil : known)
            if let first = wifi.first {
                return first
            }
            if !known.isEmpty {
                return .network(host: known, esciPort: DS785WConstants.esciNetworkPort, esclPort: 80)
            }
            throw DS785WBridgeError.wifiScannerNotFound
        }
        return nil
    }
}

func printUsage() {
    print("""
    ds785w — Epson WorkForce DS-785W (ES02C2) Pro Controller & Vision OCR CLI
    공식 Epson Scan 2 / Document Capture와 100% 호환·공존하는 하드웨어 제어 도구

    사용법:
      ds785w doctor [--json]                         로컬 엡손 드라이버·프레임워크·해상도/JPEG 테이블·Vision OCR 상태 점검
      ds785w discover [--ip <IP>]                    USB(0x04B8:0x01A3) 및 Wi-Fi(Bonjour/eSCL) 스캐너 탐색
      ds785w status [--usb | --wifi | --ip <IP>]     실시간 기기 상태·롤러 수명·잼 카운터·전원/기구 보정치 조회
      ds785w caps [--hidden] [--live] [--usb]        159개 ESCI2Scanner 하드웨어 레지스터 목록 또는 실기기 전체 덤프
      ds785w get <key> [--usb | --ip <IP>]           특정 ESCI2Scanner 레지스터 현재값/기본값/지원범위 조회
      ds785w set <key> <int> [--maintenance] [--usb] 특정 ESCI2Scanner 레지스터 값 변경
      ds785w tune [옵션] [--usb | --ip <IP>]         기구 오프셋(상단/이송배율) 및 절전·자동꺼짐·자동부팅 일괄 튜닝
      ds785w clean | calibrate [--usb | --ip <IP>]   하드웨어 클리닝 또는 CIS 센서 캘리브레이션 실행
      ds785w presets                                 저장된 스캔 프리셋 및 본체 버튼(1~30) 매핑 목록 출력
      ds785w scan [preset-id] [옵션]                 커스텀 파라미터 스캔 + 후처리 + 한국어 Vision OCR PDF 생성
      ds785w ocr <이미지파일...> [--out <폴더>]      기존 이미지 파일들에 보정 + 한국어 Vision OCR 검색 PDF 변환 적용
      ds785w watch [--ip <IP>] [--auto-scan]         용지 투입 감지(무점유 eSCL) 및 본체 버튼 이벤트 대기 데몬

    연결 및 scan 옵션:
      --usb                 USB 케이블 직접 연결 강제 지정 (Epson Scanner Monitor 점유 자동 조율)
      --wifi                Wi-Fi 네트워크 연결 강제 지정
      --ip <주소>           특정 스캐너 Wi-Fi IP 지정
      --dpi <50..1200>      해상도 지정 (광학 75~600dpi, 1200dpi는 600RAW→업스케일)
      --mac-isp / --hw-isp  Mac 직접 현상(스캐너 후처리 끔, 기본값) 또는 스캐너 내장 고속 처리
      --raw                 무압축 센서 원본(Lossless RAW) 모드로 강제 전환
      --jpeg-quality <1-100> 하드웨어 JPEG 품질 강제 지정 (공식 300dpi=80 제한 우회)
      --simplex / --duplex  단면 또는 양면 강제 지정
      --escl                eSCL 표준 드라이버리스 스트림으로 스캔
      --out <폴더경로>      저장 폴더 경로 덮어쓰기
    """)
}

func runDoctor(json: Bool) throws {
    let report = InstalledDriverInspector.inspect()
    let loadedFW = (try? EpsonFrameworkLoader.shared.ensureLoaded()) ?? []
    let caps = try? EpsonFrameworkLoader.shared.availableCapabilitiesOffline()
    let allKeys = caps?.allKeys ?? NativeESCI2Session.supportedRegisterKeys
    let priorKeys = caps?.priorKeys ?? ["functionalUnitType", "xResolution", "yResolution", "colorFormat", "imageFormat"]
    let ocrLangs = (try? VNRecognizeTextRequest().supportedRecognitionLanguages()) ?? []

    if json {
        let payload: [String: Any] = [
            "modelName": report.modelName,
            "internalModelID": report.internalModelID,
            "vendorID": report.vendorIDHex,
            "productID": report.productIDHex,
            "standaloneNativeDriverReady": true,
            "allCoreFrameworksReady": report.allCoreFrameworksReady,
            "loadedFrameworks": loadedFW,
            "esci2TotalKeyCount": allKeys.count,
            "esci2PriorKeys": priorKeys,
            "opticalResolutions": report.opticalResolutions,
            "officialJpegQualityByDPI": report.officialJpegQualityByDPI,
            "visionKoreanOCRSupported": ocrLangs.contains("ko-KR")
        ]
        let data = try JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys])
        print(String(decoding: data, as: UTF8.self))
        return
    }

    print("=== Epson DS-785W (\(report.internalModelID)) 로컬 Mac 환경 정밀 진단 ===")
    print("• 기기 식별자      : \(report.modelName) (VID \(report.vendorIDHex) / PID \(report.productIDHex))")
    print("• 내장 단독 드라이버: 활성 (네이티브 ESC/I-2 + IOKit USB + TCP 1865 + eSCL, Epson 프로그램 불필요)")
    if !loadedFW.isEmpty {
        print("• 외부 프레임워크  : 감지됨 (\(loadedFW.joined(separator: ", ")))")
    }
    print("• ESCI2 제어 키    : 총 \(allKeys.count)개 프로퍼티 (우선순위 키 \(priorKeys.count)개 확인)")
    print("• 지원 해상도      : 광학 네이티브 \(report.opticalResolutions.map(String.init).joined(separator: ", ")) dpi + 1200 dpi (업스케일)")
    print("• 공식 JPEG 테이블 : \(report.officialJpegQualityByDPI.sorted(by: { $0.key < $1.key }).map { "\($0.key)=\($0.value)" }.joined(separator: ", "))  <-- ds785w에서는 96~100 또는 무압축 RAW로 개선")
    print("• 본체 버튼 슬롯   : Push Scan \(report.pushScanButtonCount)개 (기본 대상: \(report.pushScanDefaultTarget))")
    print("• Apple Vision OCR : 한국어(ko-KR)=\(ocrLangs.contains("ko-KR") ? "지원" : "미지원"), 영어(en-US)=\(ocrLangs.contains("en-US") ? "지원" : "미지원"), 일본어(ja-JP)=\(ocrLangs.contains("ja-JP") ? "지원" : "미지원")")
    print("\n[설치된 구성요소 상태]")
    for comp in report.components {
        let mark = comp.exists ? "✓" : "✗"
        let ver = comp.version.map { " (v\($0))" } ?? ""
        print("  \(mark) \(comp.name)\(ver) — \(comp.path)")
    }
}

@main
struct DS785WCLIMain {
    static func main() async {
        let opts = CLIOptions.parse(CommandLine.arguments)
        let controller = DS785WController.shared

        do {
            switch opts.command {
            case "doctor", "driver-info":
                try runDoctor(json: opts.flags.contains("json"))

            case "discover":
                let targets = await HybridDiscovery.discoverAll(
                    timeoutSeconds: 2.2,
                    knownHost: opts.values["ip"]
                )
                if targets.isEmpty {
                    print("연결된 DS-785W를 찾지 못했습니다. 스캐너 전원을 켜거나 `--ip <주소>`를 지정해 보세요.")
                } else {
                    print("발견된 DS-785W 스캐너 (\(targets.count)대):")
                    for (i, t) in targets.enumerated() {
                        print("  [\(i + 1)] \(t.displayName)")
                    }
                }

            case "status":
                let override = try await opts.targetOverride()
                let (target, snap) = try await controller.fetchHealthSnapshot(target: override)
                if opts.flags.contains("json") {
                    let enc = JSONEncoder()
                    enc.outputFormatting = [.prettyPrinted, .sortedKeys]
                    enc.dateEncodingStrategy = .iso8601
                    let data = try enc.encode(snap)
                    print(String(decoding: data, as: UTF8.self))
                } else {
                    print("=== \(snap.productName) 상태 리포트 (\(target.displayName)) ===")
                    print("• 펌웨어 / 시리얼    : \(snap.firmwareVersion) / \(snap.serialNumber)")
                    print("• 급지대 용지 감지   : \(snap.documentLoaded ? "용지 있음 (Ready)" : "비어 있음")")
                    print("• 유리 오염 / 에러   : 유리상태=\(snap.sensorGlassStatus) (민감도 \(snap.sensorGlassDirtSensitivity)), 에러=\(snap.errorStatus) (코드 \(snap.errorCode))")
                    print("• 누적 스캔 매수     : 총 \(snap.totalScans)매 (단면 \(snap.simplexScans) / 양면 \(snap.duplexScans))")
                    if snap.rollerKitCount > 0 && snap.pickupRollerCount == 0 {
                        print("• 롤러 키트 수명     : \(snap.rollerKitCount) / \(snap.rollerKitLifeLimit) (\(String(format: "%.1f%%", snap.rollerUsageRatio * 100)))")
                    } else {
                        print("• 픽업 롤러 수명     : \(snap.pickupRollerCount) / \(snap.pickupRollerLifeLimit) (\(String(format: "%.1f%%", snap.rollerUsageRatio * 100)))")
                        print("• 분리 롤러 / 패드   : 분리롤러 \(snap.retardRollerCount)/\(snap.retardRollerLifeLimit), 분리패드 \(snap.separationPadCount)/\(snap.separationPadLifeLimit)")
                    }
                    print("• 잼 / 이중급지 / 보호: 용지걸림 \(snap.paperJamCount)회, 초음파 이중급지 \(snap.ultraSonicDoubleFeedCount)회, 원고보호 정지 \(snap.paperProtectionCount)회")
                    print("• 전원 정책          : 절전 \(snap.powerSaveMinutes)분, 자동꺼짐 \(snap.powerOffMinutes)분, 전원인가 자동부팅=\(snap.directPowerOn != 0 ? "켜짐" : "꺼짐")")
                    print("• 기구 영점 보정치   : 상단(앞/뒤)=(\(snap.topCorrectionFront), \(snap.topCorrectionBack)), 이송배율(앞/뒤)=(\(snap.driveCorrectionFront), \(snap.driveCorrectionBack))")
                }

            case "caps":
                if opts.flags.contains("live") {
                    let override = try await opts.targetOverride()
                    let live = try await controller.dumpAllCapabilities(target: override)
                    let data = try JSONSerialization.data(withJSONObject: live, options: [.prettyPrinted, .sortedKeys])
                    print(String(decoding: data, as: UTF8.self))
                } else {
                    let hiddenOnly = opts.flags.contains("hidden")
                    let items = ESCI2Key.curatedCatalog.filter { !hiddenOnly || $0.hiddenInOfficialUI }
                    print("=== DS-785W 주요 하드웨어 레지스터 카탈로그 (\(items.count)개) ===")
                    for item in items {
                        let badge = item.hiddenInOfficialUI ? "[공식UI 숨김]" : "[표준 확장]"
                        print("• \(item.key) \(badge) — \(item.title)")
                        print("    \(item.summary)")
                    }
                    let allKeys = (try? EpsonFrameworkLoader.shared.availableCapabilitiesOffline().allKeys)
                        ?? NativeESCI2Session.supportedRegisterKeys
                    print("\n전체 \(allKeys.count)개 ESCI2 키 목록:")
                    print(allKeys.joined(separator: ", "))
                }

            case "get":
                guard let key = opts.positional.first else {
                    print("사용법: ds785w get <key> [--ip <IP>]")
                    Foundation.exit(1)
                }
                let override = try await opts.targetOverride()
                let info = try await controller.readRegister(key: key, target: override)
                print("Key      : \(key)")
                print("Current  : \(String(describing: info.value))")
                print("Default  : \(String(describing: info.defaultValue))")
                print("Available: \(String(describing: info.available))")

            case "set":
                guard opts.positional.count >= 2, let val = Int(opts.positional[1]) else {
                    print("사용법: ds785w set <key> <정수값> [--maintenance] [--ip <IP>]")
                    Foundation.exit(1)
                }
                let key = opts.positional[0]
                let override = try await opts.targetOverride()
                try await controller.writeRegister(
                    key: key,
                    intValue: val,
                    maintenance: opts.flags.contains("maintenance"),
                    target: override
                )
                print("레지스터 적용 완료: \(key) = \(val)")

            case "tune":
                let target = try await opts.targetOverride()
                let (_, current) = try await controller.fetchHealthSnapshot(target: target)
                let topF = opts.values["top-front"].flatMap(Int.init) ?? current.topCorrectionFront
                let topB = opts.values["top-back"].flatMap(Int.init) ?? current.topCorrectionBack
                let drvF = opts.values["drive-front"].flatMap(Int.init) ?? current.driveCorrectionFront
                let drvB = opts.values["drive-back"].flatMap(Int.init) ?? current.driveCorrectionBack
                try await controller.applyMechanicalOffsets(
                    topFront: topF,
                    topBack: topB,
                    driveFront: drvF,
                    driveBack: drvB,
                    target: target
                )

                if opts.values["sleep"] != nil || opts.values["power-off"] != nil || opts.values["direct-power-on"] != nil {
                    let sleepM = opts.values["sleep"].flatMap(Int.init) ?? current.powerSaveMinutes
                    let offM = opts.values["power-off"].flatMap(Int.init) ?? current.powerOffMinutes
                    let dpo = (opts.values["direct-power-on"].flatMap(Int.init) ?? current.directPowerOn) != 0
                    try await controller.applyPowerSettings(
                        sleepMinutes: sleepM,
                        powerOffMinutes: offM,
                        directPowerOn: dpo,
                        glassSensitivity: current.sensorGlassDirtSensitivity,
                        target: target
                    )
                }
                print("DS-785W 기구 영점 및 전원 설정 업데이트 완료.")

            case "clean":
                let override = try await opts.targetOverride()
                try await controller.performMaintenance(cleaning: true, calibration: false, target: override)
                print("하드웨어 클리닝 시퀀스 실행 완료.")

            case "calibrate":
                let override = try await opts.targetOverride()
                try await controller.performMaintenance(cleaning: false, calibration: true, target: override)
                print("CIS 센서 캘리브레이션 실행 완료.")

            case "presets":
                let cfg = controller.store.load()
                print("=== 등록된 스캔 프리셋 (\(cfg.presets.count)종) ===")
                for p in cfg.presets {
                    let btn = p.assignedButtonID.map { "버튼 #\($0)" } ?? "버튼 미지정"
                    print("• [\(p.id)] \(p.name) (\(btn))")
                    print("    \(p.summary)")
                    print("    출력: \(p.outputRule.outputDirectory) / \(p.outputRule.format.rawValue)")
                }

            case "scan":
                let cfg = controller.store.load()
                let presetID = opts.positional.first ?? cfg.defaultPresetID
                guard var preset = cfg.presets.first(where: { $0.id == presetID }) else {
                    print("프리셋을 찾을 수 없습니다: \(presetID). `ds785w presets`로 ID를 확인하세요.")
                    Foundation.exit(1)
                }
                if let dpi = opts.values["dpi"].flatMap(Int.init) {
                    preset.scanParameters.dpi = min(DS785WConstants.maxUpscaledResolution, max(DS785WConstants.minResolution, dpi))
                }
                if opts.flags.contains("mac-isp") {
                    preset.scanParameters.pipelineMode = .macDirectISP
                } else if opts.flags.contains("hw-isp") {
                    preset.scanParameters.pipelineMode = .scannerHardware
                }
                if opts.flags.contains("raw") {
                    preset.scanParameters.transferFormat = .rawLossless
                }
                if let jq = opts.values["jpeg-quality"].flatMap(Int.init) {
                    preset.scanParameters.transferFormat = .hardwareJPEG
                    preset.scanParameters.jpegQuality = jq
                }
                if opts.flags.contains("simplex") {
                    preset.scanParameters.duplex = false
                } else if opts.flags.contains("duplex") {
                    preset.scanParameters.duplex = true
                }
                if let outDir = opts.values["out"] {
                    preset.outputRule.outputDirectory = outDir
                }

                let override = try await opts.targetOverride()
                let summary = try await controller.executePreset(
                    preset,
                    targetOverride: override,
                    preferESCLDriverless: opts.flags.contains("escl"),
                    onStatus: { msg in print("  -> \(msg)") }
                )
                print("\n스캔 및 후처리 완료!")
                print("• 저장 파일 : \(summary.primaryOutputPath)")
                print("• 페이지 수 : 입력 \(summary.inputPageCount)p -> 유효 \(summary.keptPageCount)p (빈 페이지 제거 \(summary.skippedBlankPages)p)")
                if let title = summary.extractedTitle {
                    print("• 추출 제목 : \(title)")
                }

            case "ocr":
                guard !opts.positional.isEmpty else {
                    print("사용법: ds785w ocr <이미지경로...> [--out <저장폴더>]")
                    Foundation.exit(1)
                }
                var pages: [ScannedPage] = []
                for (idx, path) in opts.positional.enumerated() {
                    let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
                    guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
                          let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
                        print("이미지를 열 수 없습니다: \(path)")
                        continue
                    }
                    let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any]
                    let dpi = (props?[kCGImagePropertyDPIWidth] as? Int) ?? 300
                    pages.append(ScannedPage(pageIndex: idx + 1, paperSerial: idx + 1, surface: .front, cgImage: img, dpi: dpi))
                }
                guard !pages.isEmpty else {
                    Foundation.exit(1)
                }
                let outDir = opts.values["out"] ?? "~/Documents/Scans"
                let summary = try controller.pipeline.processAndSave(
                    pages: pages,
                    presetName: "OCR_Import",
                    options: PostProcessingOptions(),
                    routing: OutputRoutingRule(
                        outputDirectory: outDir,
                        filenameTemplate: "{date}_{ocr_title}",
                        format: .searchablePDF
                    ),
                    onProgress: { msg in print("  -> \(msg)") }
                )
                print("한국어 Vision OCR 검색 PDF 생성 완료: \(summary.primaryOutputPath)")
                if let title = summary.extractedTitle {
                    print("추출된 문서 제목: \(title)")
                }

            case "watch":
                let autoScan = opts.flags.contains("auto-scan")
                print("DS-785W 백그라운드 감시 시작 (무점유 eSCL 용지 감지 + Push Scan 버튼 1~30 리스너)...")
                print("자동 스캔(AFM): \(autoScan ? "활성화됨" : "알림만 표시 (--auto-scan으로 자동 실행 가능)")")
                controller.onLogMessage = { msg in print("[\(ISO8601DateFormatter().string(from: Date()))] \(msg)") }
                controller.onPaperDetectedStateChange = { loaded in
                    print("급지대(ADF) 상태 변경: \(loaded ? "용지 감지됨" : "용지 비어 있음")")
                }
                controller.startPaperLoadedWatcher(
                    hostOverride: opts.values["ip"],
                    intervalSeconds: 2.5,
                    autoTriggerScan: autoScan
                )
                while true {
                    try await Task.sleep(nanoseconds: 3_600_000_000_000)
                }

            default:
                printUsage()
            }
        } catch {
            fputs("오류: \(error.localizedDescription)\n", stderr)
            Foundation.exit(1)
        }
    }
}
