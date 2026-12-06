import Foundation
import CoreGraphics
import ImageIO
import Vision
import DS785WCore

extension CLIArguments {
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
    ds785w \(DS785WCLIVersion.current) — Epson WorkForce DS-785W 독립형 macOS 스캔 & Vision OCR CLI
    Epson Scan 2나 제조사 드라이버 없이 USB(IOKit) · Wi-Fi(ESC/I-2 · eSCL)로 바로 스캔합니다.

    빠른 사용법 (Sensible Defaults):
      ds785w scan                                    기본값 스캔 (300 dpi 양면 · 색상 자동 분리 · 빈 면 제거 · 한/영 OCR PDF)
      ds785w fast [-o ~/Desktop/doc.pdf]             300 dpi 고속 스캔 단축 명령
      ds785w hq   [-o ~/Desktop/book.pdf]            600 dpi 고급 스캔 (광학 최대 · 순백 배경·글자 보정·색상 자동 분리·OCR)
      ds785w convert <파일.pdf|이미지...> [-o out.pdf] 기존 PDF·이미지에 보정 + 한/영 검색 PDF 변환

    주요 명령어:
      scan [fast|hq|<preset-id>] [옵션]              스캔 실행 + 후처리 + 검색 가능 PDF 생성
      fast [옵션] / hq [옵션]                         300 dpi 고속 / 600 dpi 고급 바로 스캔
      convert | ocr <파일...> [옵션]                  기존 이미지(PNG/JPG/TIFF)·PDF 보정 및 OCR 변환
      discover [--ip <IP>] [--json]                  USB(0x04B8:0x01A3) 및 Wi-Fi 스캐너 탐색
      status [--usb | --wifi | --ip <IP>] [--json]   기기 상태·롤러 수명·잼 카운터·전원/기구 오프셋 조회
      presets [--json]                               저장된 스캔 프리셋 목록 출력
      doctor [--json]                                독립 드라이버·Vision OCR·환경 진단
      tune [옵션] [--usb | --ip <IP>]                기구 오프셋(--top-front/--top-back/--drive) 및 절전(--sleep 1..120 / --power-off) 설정
      clean | calibrate [--usb | --ip <IP>]          하드웨어 롤러 클리닝 / CIS 센서 캘리브레이션
      caps [--hidden] [--live] [--usb]               하드웨어 레지스터 목록 또는 실기기 기능 덤프
      get <key> / set <key> <int> [--maintenance]    특정 ESC/I-2 레지스터 읽기/쓰기
      watch [--ip <IP>] [--auto-scan]                용지 감지 및 본체 버튼 감시
      agent <status|install|uninstall>               로그인 시 백그라운드 자동 실행(LaunchAgent) 관리
      --version, -v / --help, -h                     버전 / 도움말 출력

    스캔 · 보정 옵션:
      -o, --out <폴더 또는 .pdf/.tiff 파일>           저장 폴더 또는 정확한 출력 파일 경로 지정
      -f, --format <pdf|png|jpg|tiff>                출력 형식 (기본 pdf: 검색 가능 PDF)
      --unit <adf|flatbed>                           급지 장치 선택 (기본 adf · 평판 복합기는 flatbed)
      -m, --mode <fast|hq>                           스캔 모드 선택 (fast=300dpi 고속, hq=600dpi 고급)
      -d, --dpi <50..600>                            해상도 지정 (광학 네이티브 50~600 dpi)
      -c, --color <auto|color|gray|bw>               색상 (자동 분리 / 컬러 / 회색조 / 1비트 흑백)
      --duplex / --simplex                           양면(기본값) / 단면
      --doc-type <original|text|mixed|photo|form>    문서 프리셋 한 번에 적용
      --bg-removal <off|standard|high>               배경 제거 (표준: 회색 도표·컬러 배너 보존)
      --text-enhance <off|standard|high>             텍스트 윤곽 선명화
      --deskew <off|paper|content>                   기울기 보정 (용지 / 용지+내용)
      --auto-rotate / --no-auto-rotate               글자 방향 보고 90°·180° 자동 회전
      --punch-holes / --descreen                     펀치 구멍 복원 / 인쇄 망점 제거
      --dropout <none|red|green|blue>                특정 색 제거 (자동 회색조 전환)
      --enhance-color <none|red|green|blue>          특정 색 진하게 강조 (회색조/흑백)
      --edge-fill <none|white|black> [--edge-mm 3]   가장자리 채우기
      --ocr / --no-ocr                               Apple Vision 한/영 검색 텍스트 레이어 (기본 켬)
      --skip-blank / --keep-blank                    빈 뒷면 자동 제거 (기본 켬)
      --blank-sensitivity <low|standard|high>        빈 페이지 감도
      --bw-threshold <0..255>                        흑백 임계값 (기본 128)
      --brightness <-100..100> --contrast <-100..100> --gamma <0.5..2.5>
      --usb | --wifi | --ip <주소> | --escl          연결 방식 지정
      --open / --no-open                             완료 후 Finder에서 열기 (CLI 기본 끔)
      -j, --json / -q, --quiet                       JSON 출력 / 진행 로그 생략
    """)
}

func printJSON(_ object: Any) throws {
    let data = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys])
    print(String(decoding: data, as: UTF8.self))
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
            "cliVersion": DS785WCLIVersion.current,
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
            "registeredModelProfiles": ScannerModelRegistry.shared.allProfiles.map(\.displayName),
            "launchAgentInstalled": LaunchAgentManager.isInstalled(),
            "officialJpegQualityByDPI": report.officialJpegQualityByDPI,
            "visionKoreanOCRSupported": ocrLangs.contains("ko-KR")
        ]
        try printJSON(payload)
        return
    }

    print("=== Epson DS-785W (\(report.internalModelID)) 로컬 Mac 환경 진단 (ds785w \(DS785WCLIVersion.current)) ===")
    print("• 기기 식별자      : \(report.modelName) (VID \(report.vendorIDHex) / PID \(report.productIDHex))")
    print("• 내장 단독 드라이버: 활성 (ScannerDriverKit: USB IOKit · ESC/I-2 · 스트리밍 eSCL, Epson 프로그램 불필요)")
    print("• 등록 모델 프로필 : \(ScannerModelRegistry.shared.allProfiles.count)종 (DS-785W, DS-570W/770/870/1630, ES-580W, 범용 AirScan)")
    print("• 백그라운드 에이전트: \(LaunchAgentManager.isInstalled() ? "설치됨 (\(LaunchAgentManager.plistURL().path))" : "미설치 (ds785w agent install)")")
    if !loadedFW.isEmpty {
        print("• 외부 프레임워크  : 감지됨 (\(loadedFW.joined(separator: ", ")))")
    }
    print("• ESCI2 제어 키    : 총 \(allKeys.count)개 프로퍼티 (우선순위 키 \(priorKeys.count)개 확인)")
    print("• 지원 해상도      : 광학 네이티브 \(report.opticalResolutions.map(String.init).joined(separator: ", ")) dpi")
    print("• Apple Vision OCR : 한국어(ko-KR)=\(ocrLangs.contains("ko-KR") ? "지원" : "미지원"), 영어(en-US)=\(ocrLangs.contains("en-US") ? "지원" : "미지원"), 일본어(ja-JP)=\(ocrLangs.contains("ja-JP") ? "지원" : "미지원")")
}

@main
struct DS785WCLIMain {
    static func main() async {
        let opts = CLIArguments.parse(CommandLine.arguments)
        let controller = DS785WController.shared
        let jsonOut = opts.flags.contains("json")
        let quiet = opts.flags.contains("quiet") || jsonOut

        do {
            switch opts.command {
            case "version":
                print("ds785w \(DS785WCLIVersion.current)")

            case "doctor", "driver-info":
                try runDoctor(json: jsonOut)

            case "discover":
                let targets = await HybridDiscovery.discoverAll(
                    timeoutSeconds: 2.2,
                    knownHost: opts.values["ip"]
                )
                if jsonOut {
                    let list: [[String: Any]] = targets.map { t in
                        ["displayName": t.displayName, "isUSB": t.isUSB, "isNetwork": t.isNetwork]
                    }
                    try printJSON(["count": targets.count, "scanners": list])
                } else if targets.isEmpty {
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
                if jsonOut {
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
                    if snap.pickupRollerCount == 0 && snap.retardRollerCount == 0 {
                        print("• 롤러 키트 수명     : \(snap.rollerKitCount) / \(snap.rollerKitLifeLimit) (\(String(format: "%.1f%%", snap.rollerUsageRatio * 100)))")
                    } else {
                        print("• 픽업 롤러 수명     : \(snap.pickupRollerCount) / \(snap.pickupRollerLifeLimit) (\(String(format: "%.1f%%", snap.rollerUsageRatio * 100)))")
                        print("• 분리 롤러 / 패드   : 분리롤러 \(snap.retardRollerCount)/\(snap.retardRollerLifeLimit), 분리패드 \(snap.separationPadCount)/\(snap.separationPadLifeLimit)")
                    }
                    print("• 잼 / 이중급지 / 보호: 용지걸림 \(snap.paperJamCount)회, 초음파 이중급지 \(snap.ultraSonicDoubleFeedCount)회, 원고보호 정지 \(snap.paperProtectionCount)회")
                    let powerOffLabel = snap.powerOffMinutes == 0 ? "끄지 않음" : "\(snap.powerOffMinutes)분"
                    print("• 전원 정책          : 절전 \(snap.powerSaveMinutes)분, 자동꺼짐 \(powerOffLabel)")
                    print("• 기구 영점 보정치   : 상단(앞/뒤)=(\(snap.topCorrectionFront), \(snap.topCorrectionBack)), 모터 이송배율=\(snap.driveCorrectionFront)")
                }

            case "caps":
                if opts.flags.contains("live") {
                    let override = try await opts.targetOverride()
                    let live = try await controller.dumpAllCapabilities(target: override)
                    try printJSON(live)
                } else {
                    let hiddenOnly = opts.flags.contains("hidden")
                    let items = ESCI2Key.curatedCatalog.filter { !hiddenOnly || $0.hiddenInOfficialUI }
                    print("=== DS-785W 주요 하드웨어 레지스터 카탈로그 (\(items.count)개) ===")
                    for item in items {
                        let badge = item.hiddenInOfficialUI ? "[확장]" : "[표준]"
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
                    fputs("사용법: ds785w get <key> [--usb | --ip <IP>]\n", stderr)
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
                    fputs("사용법: ds785w set <key> <정수값> [--maintenance] [--usb | --ip <IP>]\n", stderr)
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
                let topF = max(-30, min(30, opts.values["top-front"].flatMap(Int.init) ?? current.topCorrectionFront))
                let topB = max(-30, min(30, opts.values["top-back"].flatMap(Int.init) ?? current.topCorrectionBack))
                let rawDrive = opts.values["drive"].flatMap(Int.init)
                    ?? opts.values["drive-front"].flatMap(Int.init)
                    ?? current.driveCorrectionFront
                let drvF = max(-40, min(40, rawDrive))
                try await controller.applyMechanicalOffsets(
                    topFront: topF,
                    topBack: topB,
                    driveFront: drvF,
                    driveBack: 0,
                    target: target
                )

                if opts.values["sleep"] != nil || opts.values["power-off"] != nil {
                    let sleepM = max(1, min(120, opts.values["sleep"].flatMap(Int.init) ?? current.powerSaveMinutes))
                    let rawOff = opts.values["power-off"].flatMap(Int.init) ?? current.powerOffMinutes
                    let validOffs = [0, 30, 60, 120, 240, 480, 720]
                    let offM = validOffs.min(by: { abs($0 - rawOff) < abs($1 - rawOff) }) ?? 60
                    try await controller.applyPowerSettings(
                        sleepMinutes: sleepM,
                        powerOffMinutes: offM,
                        directPowerOn: false,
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
                if jsonOut {
                    let enc = JSONEncoder()
                    enc.outputFormatting = [.prettyPrinted, .sortedKeys]
                    let data = try enc.encode(cfg.presets)
                    print(String(decoding: data, as: UTF8.self))
                } else {
                    print("=== 등록된 스캔 프리셋 (\(cfg.presets.count)종 · 기본: \(cfg.defaultPresetID)) ===")
                    for p in cfg.presets {
                        let btn = p.assignedButtonID.map { "버튼 #\($0)" } ?? "버튼 미지정"
                        let ocr = p.postProcessing.enableVisionOCR ? "OCR 켬" : "OCR 끔"
                        print("• [\(p.id)] \(p.name) (\(p.scanParameters.dpi) dpi, \(p.scanParameters.duplex ? "양면" : "단면"), \(ocr), \(btn))")
                        print("    \(p.summary)")
                        print("    저장 폴더: \(p.outputRule.outputDirectory)")
                    }
                }

            case "scan", "fast", "hq":
                let cfg = controller.store.load()
                let basePreset = try CLIParser.resolvePreset(args: opts, config: cfg)
                let preset = try CLIParser.applyOverrides(opts, to: basePreset)
                let override = try await opts.targetOverride()

                let summary = try await controller.executePreset(
                    preset,
                    targetOverride: override,
                    preferESCLDriverless: opts.flags.contains("escl"),
                    onStatus: quiet ? nil : { msg in print("  -> \(msg)") }
                )

                if jsonOut {
                    var payload: [String: Any] = [
                        "outputPath": summary.primaryOutputPath,
                        "inputPages": summary.inputPageCount,
                        "keptPages": summary.keptPageCount,
                        "skippedBlankPages": summary.skippedBlankPages,
                        "presetID": preset.id,
                        "dpi": preset.scanParameters.dpi
                    ]
                    if let title = summary.extractedTitle {
                        payload["extractedTitle"] = title
                    }
                    try printJSON(payload)
                } else {
                    print("\n스캔 및 후처리 완료!")
                    print("• 저장 파일 : \(summary.primaryOutputPath)")
                    print("• 페이지 수 : 입력 \(summary.inputPageCount)p -> 유효 \(summary.keptPageCount)p (빈 페이지 제거 \(summary.skippedBlankPages)p)")
                    if let title = summary.extractedTitle {
                        print("• 추출 제목 : \(title)")
                    }
                }

            case "convert", "ocr":
                guard !opts.positional.isEmpty else {
                    fputs("사용법: ds785w convert <이미지 또는 PDF 경로...> [-o <폴더 또는 출력.pdf>] [보정옵션]\n", stderr)
                    Foundation.exit(1)
                }
                let cfg = controller.store.load()
                let baseHQ = cfg.presets.first(where: { $0.id == "hq-600" || $0.id == "hq-1200" }) ?? ScanPreset.builtInDefaults[1]
                var preset = baseHQ
                // Offline convert defaults: keep original page dimensions/DPI unless user passes --dpi / --deskew
                preset.scanParameters.autoCrop = false
                preset.scanParameters.dpi = opts.values["dpi"].flatMap(Int.init) ?? 300
                var defaultAdj = preset.resolvedAdjustments
                defaultAdj.deskew = .off
                preset.postProcessing.adjustments = defaultAdj
                preset.postProcessing.enableSoftwareDeskew = false
                preset = try CLIParser.applyOverrides(opts, to: preset)
                let runPreset = preset.resolvedForExecution()

                let pages = try CLIParser.loadInputPages(
                    from: opts.positional,
                    fallbackDPI: runPreset.scanParameters.dpi
                )
                let summary = try controller.pipeline.processAndSave(
                    pages: pages,
                    presetName: "CLI_Convert",
                    scanParameters: runPreset.scanParameters,
                    options: runPreset.postProcessing,
                    routing: runPreset.outputRule,
                    onProgress: quiet ? nil : { msg in print("  -> \(msg)") }
                )

                if jsonOut {
                    var payload: [String: Any] = [
                        "outputPath": summary.primaryOutputPath,
                        "inputPages": summary.inputPageCount,
                        "keptPages": summary.keptPageCount,
                        "skippedBlankPages": summary.skippedBlankPages
                    ]
                    if let title = summary.extractedTitle {
                        payload["extractedTitle"] = title
                    }
                    try printJSON(payload)
                } else {
                    print("PDF 변환 및 보정 완료: \(summary.primaryOutputPath)")
                    print("• 페이지 수 : 입력 \(summary.inputPageCount)p -> 유효 \(summary.keptPageCount)p (빈 페이지 제거 \(summary.skippedBlankPages)p)")
                    if let title = summary.extractedTitle {
                        print("• 추출 제목 : \(title)")
                    }
                }

            case "agent":
                let action = opts.positional.first?.lowercased() ?? "status"
                switch action {
                case "install":
                    let execPath = CommandLine.arguments.first ?? "/opt/homebrew/bin/ds785w"
                    let url = try LaunchAgentManager.install(executablePath: execPath, arguments: ["watch", "--auto-scan"])
                    print("백그라운드 에이전트 설치 완료: \(url.path)")
                case "uninstall", "remove":
                    try LaunchAgentManager.uninstall()
                    print("백그라운드 에이전트 제거 완료")
                default:
                    let installed = LaunchAgentManager.isInstalled()
                    if jsonOut {
                        try printJSON([
                            "installed": installed,
                            "label": LaunchAgentManager.label,
                            "plistPath": LaunchAgentManager.plistURL().path
                        ])
                    } else {
                        print("백그라운드 에이전트(\(LaunchAgentManager.label)): \(installed ? "설치됨" : "미설치")")
                        print("경로: \(LaunchAgentManager.plistURL().path)")
                    }
                }

            case "watch":
                let autoScan = opts.flags.contains("auto-scan")
                let clientName = NativePushScanListener.defaultClientName()
                print("DS-785W 백그라운드 감시 시작 (USB SRDY/인터럽트 + Wi-Fi Push Scan '\(clientName)' 포트 2968 + 용지 감지)...")
                print("자동 스캔(AFM): \(autoScan ? "활성화됨" : "알림만 표시 (--auto-scan으로 자동 실행 가능)")")
                controller.onLogMessage = { msg in print("[\(ISO8601DateFormatter().string(from: Date()))] \(msg)") }
                controller.onPaperDetectedStateChange = { loaded in
                    print("급지대(ADF) 상태 변경: \(loaded ? "용지 감지됨" : "용지 비어 있음")")
                }
                controller.syncBackgroundServices(
                    hostOverride: opts.values["ip"],
                    paperIntervalSeconds: 2.5,
                    autoTriggerPaperScan: autoScan,
                    enablePushScan: true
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
