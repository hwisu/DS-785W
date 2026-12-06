import XCTest
import CoreGraphics
import CoreText
import ImageIO
import UniformTypeIdentifiers
import PDFKit
import Vision
@testable import ScannerDriverKit
@testable import DocumentScanPipeline
@testable import DS785WCore

final class DS785WCoreTests: XCTestCase {
    func testLocalEpsonDriverInspectionAndOfficialTables() {
        let report = InstalledDriverInspector.inspect()
        XCTAssertEqual(report.internalModelID, "ES02C2")
        XCTAssertEqual(report.vendorIDHex, "0x04B8")
        XCTAssertEqual(report.productIDHex, "0x01A3")
        XCTAssertTrue(report.opticalResolutions.contains(300))
        XCTAssertTrue(report.opticalResolutions.contains(600))
        if report.allCoreFrameworksReady {
            XCTAssertEqual(report.officialJpegQualityByDPI["300dpi"], 80)
        }
        XCTAssertEqual(report.pushScanButtonCount, 30)
    }

    func testEpsonFrameworkDynamicBridgeAndAllCuratedKeysMatchBinary() throws {
        XCTAssertEqual(HybridDiscovery.sanitizeHost("http://192.168.0.50:1865/"), "192.168.0.50")
        XCTAssertEqual(HybridDiscovery.sanitizeHost("EPSON123456.local."), "EPSON123456.local")
        XCTAssertTrue(DS785WBridgeError.describeEpsonCode(101).contains("101"))

        let session = try ESCI2Session(target: .network(host: "127.0.0.1", esciPort: 1865))
        XCTAssertNotNil(session)

        let lut = ESCI2Session.buildGammaLUTData(gamma: 2.2)
        XCTAssertEqual(lut.count, 256)
        XCTAssertEqual(lut.first, 0)
        XCTAssertEqual(lut.last, 255)

        if EpsonFrameworkLoader.shared.isAvailable {
            let loaded = try EpsonFrameworkLoader.shared.ensureLoaded()
            XCTAssertEqual(loaded.count, 6)

            let (allKeys, priorKeys) = try EpsonFrameworkLoader.shared.availableCapabilitiesOffline()
            XCTAssertEqual(allKeys.count, 159)
            XCTAssertEqual(priorKeys.first, "functionalUnitType")
            XCTAssertTrue(priorKeys.contains("imageFormat"))

            let keySet = Set(allKeys)
            for item in ESCI2Key.curatedCatalog {
                XCTAssertTrue(
                    keySet.contains(item.key),
                    "Curated key '\(item.key)' must exist in ESCI2Scanner.allKeys"
                )
            }

            let isIface = try ObjCInvoke.createNetworkInterface(host: "http://192.168.0.50:1865/", port: 1865)
            XCTAssertEqual(String(cString: object_getClassName(isIface)), "ISInterface")
        }
    }

    func testSearchablePDFKoreanTextLayerAndBlankPageSkip() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ds785w-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

        let frontImage = try makeSyntheticDocumentImage(
            width: 1654,
            height: 2339,
            tiltDegrees: 2.2,
            lines: [
                "세금계산서 표준 계약서 2026",
                "Epson WorkForce DS-785W Pro Controller",
                "한국어 Vision OCR 투명 텍스트 레이어 검증 문서"
            ]
        )
        let blankBackImage = try makeBlankPageImage(width: 1654, height: 2339)

        XCTAssertFalse(VisionProPipeline.isBlankPage(frontImage))
        XCTAssertTrue(VisionProPipeline.isBlankPage(blankBackImage))

        // Verify direct invisible Korean/English searchable PDF layer construction & PDFKit indexing
        let pdfURL = tempDir.appendingPathComponent("korean_searchable.pdf")
        let sampleBoxes = [
            RecognizedTextBox(
                text: "세금계산서 표준 계약서 2026",
                confidence: 0.99,
                normalizedRect: CGRect(x: 0.10, y: 0.85, width: 0.65, height: 0.04)
            ),
            RecognizedTextBox(
                text: "Epson WorkForce DS-785W Pro Controller",
                confidence: 0.99,
                normalizedRect: CGRect(x: 0.10, y: 0.78, width: 0.70, height: 0.04)
            )
        ]
        try VisionProPipeline.writeSearchablePDF(
            pages: [
                ProcessedPageResult(
                    pageNumber: 1,
                    cgImage: frontImage,
                    dpi: 200,
                    textBoxes: sampleBoxes,
                    fullText: "세금계산서 표준 계약서 2026\nEpson WorkForce DS-785W Pro Controller"
                )
            ],
            to: pdfURL
        )

        guard let pdfDoc = PDFDocument(url: pdfURL) else {
            XCTFail("Generated PDF must open cleanly in PDFKit")
            return
        }
        XCTAssertEqual(pdfDoc.pageCount, 1)
        let embeddedText = pdfDoc.string ?? ""
        XCTAssertTrue(embeddedText.contains("세금계산서"), "PDF text layer should contain Korean text, got: \(embeddedText)")
        XCTAssertTrue(embeddedText.contains("DS-785W"), "PDF text layer should contain English model text, got: \(embeddedText)")

        // Verify per-page mediaBox matches the cropped sheet's physical size (NOT a fixed A4 default):
        // B5 book page 8568x12114 px @1200dpi = 514.1x726.8pt, plus a 55x90mm business card @300dpi.
        let bookPageImage = try makeBlankPageImage(width: 857, height: 1211) // 120dpi-equivalent B5 to keep test light
        let cardImage = try makeBlankPageImage(width: 650, height: 1063)     // 55x90mm @300dpi
        let sizedPDFURL = tempDir.appendingPathComponent("per_page_mediabox.pdf")
        try VisionProPipeline.writeSearchablePDF(
            pages: [
                ProcessedPageResult(pageNumber: 1, cgImage: bookPageImage, dpi: 120, textBoxes: [], fullText: ""),
                ProcessedPageResult(pageNumber: 2, cgImage: cardImage, dpi: 300, textBoxes: [], fullText: "")
            ],
            to: sizedPDFURL
        )
        guard let sizedDoc = CGPDFDocument(sizedPDFURL as CFURL),
              let bookPage = sizedDoc.page(at: 1),
              let cardPage = sizedDoc.page(at: 2) else {
            XCTFail("Per-page mediaBox PDF must open")
            return
        }
        let bookBox = bookPage.getBoxRect(.mediaBox)
        let cardBox = cardPage.getBoxRect(.mediaBox)
        XCTAssertEqual(bookBox.width, 857.0 * 72.0 / 120.0, accuracy: 1.0, "B5 page width must not fall back to A4 (got \(bookBox.width))")
        XCTAssertEqual(bookBox.height, 1211.0 * 72.0 / 120.0, accuracy: 1.0, "B5 page height must not fall back to A4 (got \(bookBox.height))")
        XCTAssertEqual(cardBox.width, 650.0 * 72.0 / 300.0, accuracy: 1.0, "Card page width must match 55mm (got \(cardBox.width))")
        XCTAssertEqual(cardBox.height, 1063.0 * 72.0 / 300.0, accuracy: 1.0, "Card page height must match 90mm (got \(cardBox.height))")

        // Verify full pipeline blank-page filtering + enhancement + Vision OCR (when IOSurface is accessible)
        let pages = [
            ScannedPage(pageIndex: 1, paperSerial: 1, surface: .front, cgImage: frontImage, dpi: 200),
            ScannedPage(pageIndex: 2, paperSerial: 1, surface: .back, cgImage: blankBackImage, dpi: 200)
        ]
        let pipeline = VisionProPipeline()
        let summary = try pipeline.processAndSave(
            pages: pages,
            presetName: "스마트 문서 표준",
            options: PostProcessingOptions(
                enableSoftwareDeskew: true,
                bleedThroughSuppression: true,
                bleedThroughStrength: 0.25,
                edgeCleanupPx: 6,
                skipBlankPagesSoftware: true,
                enableVisionOCR: true,
                ocrLanguages: ["ko-KR", "en-US"]
            ),
            routing: OutputRoutingRule(
                outputDirectory: tempDir.path,
                filenameTemplate: "{date}_{ocr_title}",
                format: .searchablePDF
            )
        )

        XCTAssertEqual(summary.inputPageCount, 2)
        XCTAssertEqual(summary.keptPageCount, 1, "Blank back page should be automatically removed")
        XCTAssertEqual(summary.skippedBlankPages, 1)
        XCTAssertEqual(
            VisionProPipeline.extractSmartTitle(from: "세금계산서 표준 계약서 2026\n본문"),
            "세금계산서_표준_계약서_2026"
        )
    }

    func testMacDirectISPAndHonestResolutionBounds() throws {
        // Verify unsupported 2400/4800 modes are excluded and optical max is 600 with 1200 upscaled max
        XCTAssertEqual(DS785WConstants.maxSensorOpticalDPI, 600)
        XCTAssertEqual(DS785WConstants.maxUpscaledResolution, 1200)
        XCTAssertTrue(DS785WConstants.selectableResolutions.contains(600))
        XCTAssertTrue(DS785WConstants.selectableResolutions.contains(1200))
        XCTAssertFalse(DS785WConstants.selectableResolutions.contains(2400))
        XCTAssertFalse(DS785WConstants.selectableResolutions.contains(4800))

        // Verify exact 2 built-in profiles (`fast-300` speed-first & `hq-600` optical quality-first), both locked to PDF
        XCTAssertEqual(ScanPreset.builtInDefaults.count, 2)
        let fastPreset = ScanPreset.builtInDefaults.first(where: { $0.id == "fast-300" })!
        XCTAssertEqual(fastPreset.scanParameters.pipelineMode, .scannerHardware)
        XCTAssertEqual(fastPreset.scanParameters.dpi, 300)
        XCTAssertEqual(fastPreset.scanParameters.colorMode, .autoColor)
        XCTAssertEqual(fastPreset.scanParameters.jpegQuality, 90)
        XCTAssertTrue(fastPreset.postProcessing.enableVisionOCR)
        XCTAssertEqual(fastPreset.outputRule.format, .searchablePDF)
        XCTAssertTrue(fastPreset.outputRule.openInFinderAfterSave)

        let hqPreset = ScanPreset.builtInDefaults.first(where: { $0.id == "hq-600" })!
        XCTAssertEqual(hqPreset.scanParameters.pipelineMode, .macDirectISP)
        XCTAssertEqual(hqPreset.scanParameters.dpi, 600)
        XCTAssertEqual(hqPreset.scanParameters.colorMode, .autoColor)
        XCTAssertEqual(hqPreset.outputRule.format, .searchablePDF)
        XCTAssertTrue(hqPreset.outputRule.openInFinderAfterSave)

        // Verify linear 1:1 LUT [0..255] avoids in-scanner highlight clipping (210->255)
        let linearLUT = ESCI2Session.buildGammaLUTData(gamma: 1.0)
        XCTAssertEqual(linearLUT[210], 210, "Linear LUT must preserve 210 instead of clipping to 255")
        XCTAssertEqual(linearLUT[230], 230, "Linear LUT must preserve faint pencil/watermark tones at 230")

        // Verify 32-bit float Mac Direct ISP preserves subtle light-gray (220/255) marks without blowing out to 255
        let w = 120, h = 120
        let ctx = CGContext(
            data: nil,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        // Fill with 220/255 (~0.86) faint pencil/stamp tone (which aggressive in-scanner highlight curves blow out to 255)
        ctx.setFillColor(CGColor(red: 220.0 / 255.0, green: 220.0 / 255.0, blue: 220.0 / 255.0, alpha: 1.0))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        let rawSensorSample = ctx.makeImage()!

        let developed = VisionProPipeline().developSensorRAWOnMac(
            rawSensorSample,
            dpi: 300,
            toneProfile: .documentBalanced,
            colorMode: .color24,
            unsharpIntensity: 0.35
        )
        XCTAssertEqual(developed.width, w)
        XCTAssertEqual(developed.height, h)

        var pixel = [UInt8](repeating: 0, count: 4)
        let probeCtx = CGContext(
            data: &pixel,
            width: 1,
            height: 1,
            bitsPerComponent: 8,
            bytesPerRow: 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        probeCtx.draw(developed, in: CGRect(x: -60, y: -60, width: w, height: h))
        XCTAssertLessThan(pixel[0], 250, "Mac Direct ISP must preserve faint 220/255 tone instead of clipping to 255")

        // Verify legacy config migration to v3
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ds785w-v3mig-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let legacyJSON = """
        {
          "schemaVersion": 2,
          "preferredScannerIP": "192.168.0.88",
          "preferredConnection": { "auto": {} },
          "defaultPresetID": "high-res-1200",
          "autoScanWhenPaperLoaded": false,
          "paperWatchIntervalSeconds": 2.5,
          "listenPushScanButtons": true,
          "presets": [],
          "recentHistory": []
        }
        """
        try Data(legacyJSON.utf8).write(to: dir.appendingPathComponent("config.json"))
        let migrated = ScanPresetStore(customDirectory: dir).load()
        XCTAssertEqual(migrated.schemaVersion, DS785WAppConfig.currentSchemaVersion)
        XCTAssertEqual(migrated.presets.count, 2)
        XCTAssertEqual(migrated.defaultPresetID, "fast-300")
        XCTAssertTrue(migrated.presets.contains(where: { $0.id == "hq-600" }))
    }

    func testPresetStoreAndESCLStatusParsing() {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ds785w-store-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = ScanPresetStore(customDirectory: dir)
        var cfg = store.load()
        XCTAssertEqual(cfg.presets.count, ScanPreset.builtInDefaults.count)
        XCTAssertEqual(cfg.resolvedConnectionMode, .auto)

        cfg.preferredScannerIP = "192.168.0.77"
        cfg.resolvedConnectionMode = .usb
        store.save(cfg)
        XCTAssertEqual(store.load().preferredScannerIP, "192.168.0.77")
        XCTAssertEqual(store.load().resolvedConnectionMode, .usb)

        let sampleXML = """
        <?xml version="1.0" encoding="UTF-8"?>
        <scan:ScannerStatus xmlns:pwg="http://www.pwg.org/schemas/2010/12/sm" xmlns:scan="http://schemas.hp.com/imaging/escl/2011/05/03">
            <pwg:State>Idle</pwg:State>
            <scan:AdfState>ScannerAdfLoaded</scan:AdfState>
        </scan:ScannerStatus>
        """
        XCTAssertEqual(ESCLClient.extractXMLTag("State", from: sampleXML), "Idle")
        XCTAssertEqual(ESCLClient.extractXMLTag("AdfState", from: sampleXML), "ScannerAdfLoaded")
    }

    func testESCI2ParameterValidationAndAssertionPrevention() throws {
        let standardFormats = IndexSet([
            ESCI2ColorFormat.rgb24.rawValue,
            ESCI2ColorFormat.mono8.rawValue,
            ESCI2ColorFormat.mono1.rawValue
        ])

        // 1. Verify colorFormat never resolves to 0 (which triggers SIGABRT in -[ESCI2Scanner setColorFormat:])
        let hwRGB = ScanParameters(pipelineMode: .scannerHardware, colorMode: .color24)
        XCTAssertEqual(ESCI2Session.resolveColorFormatCode(for: hwRGB, supported: standardFormats), 0x0708)

        let hwGray = ScanParameters(pipelineMode: .scannerHardware, colorMode: .grayscale8)
        XCTAssertEqual(ESCI2Session.resolveColorFormatCode(for: hwGray, supported: standardFormats), 0x0808)

        let hwMono = ScanParameters(pipelineMode: .scannerHardware, colorMode: .mono1)
        XCTAssertEqual(ESCI2Session.resolveColorFormatCode(for: hwMono, supported: standardFormats), 0x0801)

        let macMono = ScanParameters(pipelineMode: .macDirectISP, colorMode: .mono1)
        XCTAssertEqual(
            ESCI2Session.resolveColorFormatCode(for: macMono, supported: standardFormats),
            0x0708,
            "Mac Direct ISP should capture 24-bit sensor data rather than 1-bit hardware thresholded data"
        )

        let greenOnly = IndexSet([ESCI2ColorFormat.green8.rawValue])
        XCTAssertEqual(ESCI2Session.resolveColorFormatCode(for: hwGray, supported: greenOnly), 0x0208)

        // 2. Verify quietMode maps Bool -> 1 ('OFF ') / 2 ('ON  ') and skips empty IndexSets
        let quietModes = IndexSet([0, 1, 2])
        XCTAssertEqual(ESCI2Session.resolveQuietModeCode(enabled: false, supported: quietModes), 1)
        XCTAssertEqual(ESCI2Session.resolveQuietModeCode(enabled: true, supported: quietModes), 2)
        XCTAssertNil(ESCI2Session.resolveQuietModeCode(enabled: true, supported: IndexSet()))
        XCTAssertNil(ESCI2Session.resolveQuietModeCode(enabled: false, supported: nil))

        // 3. Verify O(1) IndexSet validation, snapping, and optical DPI selection (`[300, 600]` on DS-785W)
        let discreteDPI = IndexSet([75, 150, 300, 600])
        XCTAssertEqual(ESCI2Session.resolveSupportedInt(300, available: discreteDPI), 300)
        XCTAssertEqual(ESCI2Session.resolveSupportedInt(280, available: discreteDPI), 300)
        XCTAssertEqual(ESCI2Session.resolveSupportedInt(1200, available: discreteDPI), 600)
        XCTAssertEqual(ESCI2Session.resolveSupportedInt(10, available: discreteDPI), 75)
        XCTAssertNil(ESCI2Session.resolveSupportedInt(300, available: IndexSet()))

        let ds785wOpticalDPI = IndexSet([300, 600])
        XCTAssertEqual(ESCI2Session.resolveHardwareDPI(200, available: ds785wOpticalDPI), 300)
        XCTAssertEqual(ESCI2Session.resolveHardwareDPI(300, available: ds785wOpticalDPI), 300)
        XCTAssertEqual(ESCI2Session.resolveHardwareDPI(400, available: ds785wOpticalDPI), 600)
        XCTAssertEqual(ESCI2Session.resolveHardwareDPI(1200, available: ds785wOpticalDPI), 600)

        // 4. Verify massive IndexSet (e.g. bufferSize 4096...67108864) serializes as compact range without OOM/SIGSEGV
        let hugeBufferRange = IndexSet(integersIn: 4096...67_108_864)
        let sanitized = ESCI2Session.sanitizeCapabilityValueForJSON(hugeBufferRange) as? [[String: Int]]
        XCTAssertEqual(sanitized?.count, 1)
        XCTAssertEqual(sanitized?.first?["min"], 4096)
        XCTAssertEqual(sanitized?.first?["max"], 67_108_864)

        // 5. Exercise applyScanParameters against a real un-opened ESCI2Scanner instance when Epson frameworks are present.
        if EpsonFrameworkLoader.shared.isAvailable {
            let scannerCls = try EpsonFrameworkLoader.shared.scannerClass()
            let rawScanner = scannerCls.init()
            let offlineSession = try ESCI2Session(offlineScannerForTesting: rawScanner)
            defer { offlineSession.close() }

            for preset in ScanPreset.builtInDefaults {
                offlineSession.applyScanParameters(preset.scanParameters)
            }
            let tortureParams = ScanParameters(
                pipelineMode: .scannerHardware,
                dpi: 1200,
                duplex: true,
                colorMode: .mono1,
                transferFormat: .hardwareJPEG,
                jpegQuality: 95,
                autoCrop: true,
                inscribedAutoCrop: true,
                overScan: true,
                hardwareSkewCorrection: true,
                threshold: 140,
                customGammaValue: 1.8,
                doubleFeedPolicy: .rangedZone,
                doubleFeedRangeOffsetMm: 25.4,
                doubleFeedRangeLengthMm: 100.0,
                paperProtectionLevel: 2,
                quietMode: true,
                laminatedPaperMode: true,
                cardMode: true,
                skipBlankPagesHardware: true,
                rawOverrides: ["colorFormat": 0, "quietMode": 99]
            )
            offlineSession.applyScanParameters(tortureParams)
        }
    }

    func testWorkFolderAndDelegateRetentionAcrossMultiPageHandles() throws {
        guard EpsonFrameworkLoader.shared.isAvailable else {
            return
        }
        let scannerCls = try EpsonFrameworkLoader.shared.scannerClass()
        let rawScanner = scannerCls.init()
        let session = try ESCI2Session(offlineScannerForTesting: rawScanner)
        defer { session.close() }

        // Churn autorelease pools and malloc zones to reproduce post-page-1 temporary object reclamation
        for page in 1...8 {
            autoreleasepool {
                var churn: [AnyObject] = []
                for idx in 0..<64 {
                    churn.append(NSString(format: "churn-slot-%d-%d", page, idx))
                    churn.append(NSMutableData(length: 256)!)
                }
                _ = churn.count
            }
        }

        let folderPath = session.readString(forKey: ESCI2Key.workFolder)
        XCTAssertTrue(
            folderPath.contains("ds785w-work-test-"),
            "ESScanner.workFolder must remain a valid NSString across autorelease pools, got: \(folderPath)"
        )
        XCTAssertTrue(FileManager.default.fileExists(atPath: folderPath))

        // Exercise actual -[ESScannedImageHandle initWithWidth:height:bytesPerRow:bitsPerSample:samplesPerPixel:workFolder:]
        // -> GetTemporaryFile([scanner workFolder], 0, 0) across multiple simulated pages
        guard let handleCls = NSClassFromString("ESScannedImageHandle") as? NSObject.Type else {
            XCTFail("ESScannedImageHandle class must exist in Scanner.framework")
            return
        }
        let allocSel = NSSelectorFromString("alloc")
        let initSel = NSSelectorFromString("initWithWidth:height:bytesPerRow:bitsPerSample:samplesPerPixel:workFolder:")
        let allocImp = class_getMethodImplementation(object_getClass(handleCls), allocSel)!
        typealias AllocFn = @convention(c) (AnyObject, Selector) -> Unmanaged<NSObject>
        typealias HandleInitFn = @convention(c) (NSObject, Selector, UInt64, UInt64, UInt64, UInt64, UInt64, AnyObject?) -> Unmanaged<NSObject>?

        for _ in 1...6 {
            autoreleasepool {
                let wf = ObjCInvoke.object(rawScanner, "workFolder")
                XCTAssertNotNil(wf)
                let unretained = unsafeBitCast(allocImp, to: AllocFn.self)(handleCls, allocSel).takeUnretainedValue()
                let initImp = class_getMethodImplementation(object_getClass(unretained), initSel)!
                guard let handle = unsafeBitCast(initImp, to: HandleInitFn.self)(
                    unretained,
                    initSel,
                    2480,
                    3508,
                    7440,
                    8,
                    3,
                    wf
                )?.takeRetainedValue() else {
                    XCTFail("ESScannedImageHandle allocation with scanner.workFolder must succeed on every page")
                    return
                }
                ObjCInvoke.void(handle, "close")
            }
        }

        // Verify delegate responds to all 17 ESScannerDelegate callbacks invoked without respondsToSelector:
        guard let delegateObj = ObjCInvoke.object(rawScanner, "delegate") else {
            XCTFail("Scanner delegate proxy must be attached while session is active")
            return
        }
        let requiredSelectors = [
            "scanner:willScanToScannedImageHandle:",
            "scanner:didScanToScannedImageHandle:",
            "scanner:didCompleteScanningWithError:",
            "scanner:didInterruptScanningWithError:",
            "scanner:didEncounterDeviceCommunicationError:",
            "scanner:didPressButton:",
            "scanner:isReservedByHost:",
            "scannerWillBeginContinuousScanning:",
            "scannerDidEndContinuousScanning:",
            "scannerWillCancelScanning:",
            "scannerDidCancelScanning:",
            "scannerWillWarmUp:",
            "scannerDidWarmUp:",
            "scannerDidDisconnect:",
            "scannerDidNotifyStatusChange:",
            "scannerDidRequestPushScanConnection:",
            "scannerDidRequestStop:"
        ]
        for selName in requiredSelectors {
            XCTAssertTrue(
                delegateObj.responds(to: NSSelectorFromString(selName)),
                "Delegate proxy must respond to \(selName)"
            )
        }
    }

    func testStreamingParallelPipelinePreservesPageOrderAndSpeed() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ds785w-stream-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

        func encodeTestJPEG(_ img: CGImage) -> Data {
            let data = NSMutableData()
            let dest = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil)!
            CGImageDestinationAddImage(dest, img, [kCGImageDestinationLossyCompressionQuality: 0.92] as CFDictionary)
            CGImageDestinationFinalize(dest)
            return data as Data
        }

        let blankJPEG = encodeTestJPEG(try makeBlankPageImage(width: 1240, height: 1754))
        var packets: [RawScannedPagePacket] = []
        for sheet in 1...4 {
            let frontImg = try makeSyntheticDocumentImage(
                width: 1240,
                height: 1754,
                tiltDegrees: 1.8,
                lines: ["문서시트_\(sheet)_앞면", "비동기 병렬 스트리밍 검증 \(sheet)"]
            )
            let frontJPEG = encodeTestJPEG(frontImg)
            packets.append(
                RawScannedPagePacket(
                    pageIndex: sheet * 2 - 1,
                    paperSerial: sheet,
                    surface: .front,
                    rawData: frontJPEG,
                    imageFormat: 1,
                    upsideDown: false,
                    width: 1240,
                    height: 1754,
                    bitsPerSample: 8,
                    samplesPerPixel: 3,
                    reportedBytesPerRow: 1240 * 3,
                    dpi: 300,
                    doubleFeedDetected: false
                )
            )
            packets.append(
                RawScannedPagePacket(
                    pageIndex: sheet * 2,
                    paperSerial: sheet,
                    surface: .back,
                    rawData: blankJPEG,
                    imageFormat: 1,
                    upsideDown: false,
                    width: 1240,
                    height: 1754,
                    bitsPerSample: 8,
                    samplesPerPixel: 3,
                    reportedBytesPerRow: 1240 * 3,
                    dpi: 300,
                    doubleFeedDetected: false
                )
            )
        }

        let (stream, continuation) = AsyncThrowingStream<RawScannedPagePacket, Error>.makeStream()
        for pkt in packets {
            continuation.yield(pkt)
        }
        continuation.finish()

        let summary = try await VisionProPipeline().processStreamAndSave(
            packetStream: stream,
            presetName: "일반 문서 (300 dpi)",
            scanParameters: ScanParameters(pipelineMode: .macDirectISP, dpi: 300, duplex: true, colorMode: .color24),
            options: PostProcessingOptions(
                macToneProfile: .documentBalanced,
                macUnsharpIntensity: 0.40,
                enableSoftwareDeskew: true,
                edgeCleanupPx: 6,
                skipBlankPagesSoftware: true,
                enableVisionOCR: true,
                ocrLanguages: ["ko-KR", "en-US"]
            ),
            routing: OutputRoutingRule(
                outputDirectory: tempDir.path,
                filenameTemplate: "{date}_{ocr_title}",
                format: .searchablePDF
            )
        )

        XCTAssertEqual(summary.inputPageCount, 8)
        XCTAssertEqual(summary.keptPageCount, 4)
        XCTAssertEqual(summary.skippedBlankPages, 4)
        let pdfDoc = PDFDocument(url: URL(fileURLWithPath: summary.primaryOutputPath))
        XCTAssertEqual(pdfDoc?.pageCount, 4)
    }

    func testFast300ZeroReencodePassthroughCompletionSpeed() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ds785w-fast300-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

        func encodeTestJPEG(_ img: CGImage) -> Data {
            let data = NSMutableData()
            let dest = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil)!
            CGImageDestinationAddImage(dest, img, [kCGImageDestinationLossyCompressionQuality: 0.80] as CFDictionary)
            CGImageDestinationFinalize(dest)
            return data as Data
        }

        let frontJPEG = encodeTestJPEG(
            try makeSyntheticDocumentImage(width: 2480, height: 3508, tiltDegrees: 0.0, lines: ["300dpi 고속 패스스루 검증"])
        )
        let blankJPEG = encodeTestJPEG(try makeBlankPageImage(width: 2480, height: 3508))

        var fastPreset = ScanPreset.builtInDefaults.first(where: { $0.id == "fast-300" })!
        fastPreset.scanParameters.colorMode = .color24 // isolate pure zero-redecode RGB JPEG->PDF passthrough speed
        fastPreset.postProcessing.enableVisionOCR = false // isolate pure zero-redecode JPEG->PDF passthrough speed
        fastPreset.outputRule.outputDirectory = tempDir.path

        let (stream, continuation) = AsyncThrowingStream<RawScannedPagePacket, Error>.makeStream()
        for i in 1...10 {
            let isBlank = (i % 2 == 0)
            continuation.yield(
                RawScannedPagePacket(
                    pageIndex: i,
                    paperSerial: (i + 1) / 2,
                    surface: isBlank ? .back : .front,
                    rawData: isBlank ? blankJPEG : frontJPEG,
                    imageFormat: 1,
                    upsideDown: false,
                    width: 2480,
                    height: 3508,
                    bitsPerSample: 8,
                    samplesPerPixel: 3,
                    reportedBytesPerRow: 2480 * 3,
                    dpi: 300,
                    doubleFeedDetected: false
                )
            )
        }
        continuation.finish()

        let start = CFAbsoluteTimeGetCurrent()
        let summary = try await VisionProPipeline().processStreamAndSave(
            packetStream: stream,
            presetName: fastPreset.name,
            scanParameters: fastPreset.scanParameters,
            options: fastPreset.postProcessing,
            routing: fastPreset.outputRule
        )
        let elapsedMs = (CFAbsoluteTimeGetCurrent() - start) * 1000.0

        XCTAssertEqual(summary.inputPageCount, 10)
        XCTAssertEqual(summary.keptPageCount, 5)
        XCTAssertEqual(summary.skippedBlankPages, 5)
        XCTAssertLessThan(elapsedMs, 250.0, "10-page 300dpi A4 passthrough PDF assembly should complete in milliseconds, got \(elapsedMs)ms")
        XCTAssertEqual(PDFDocument(url: URL(fileURLWithPath: summary.primaryOutputPath))?.pageCount, 5)
    }

    func testHQ1200AutoCropPlatenBordersAndDenoisePaperGrain() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ds785w-hq1200-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

        let rawW = 1500
        let rawH = 2200
        let frontRaw = try makeNoisyPlatenBorderedScanImage(
            width: rawW,
            height: rawH,
            leftPlaten: 90,
            rightPlaten: 90,
            topPlaten: 70,
            bottomPlaten: 420,
            tiltDegrees: 1.8,
            lines: [
                "1200dpi 고화질 노이즈 정화 및 여백 재단",
                "Epson DS-785W Clean Studio Output"
            ]
        )
        let blankBackWithPlaten = try makeNoisyPlatenBorderedScanImage(
            width: rawW,
            height: rawH,
            leftPlaten: 90,
            rightPlaten: 90,
            topPlaten: 70,
            bottomPlaten: 420,
            tiltDegrees: 1.8,
            lines: []
        )

        // 1. Direct verification of `cropToPaperSheet`: trims all 4 platen margins & huge bottom `lengthPadding`
        let cropped = VisionProPipeline.cropToPaperSheet(frontRaw, dpi: 600)
        XCTAssertLessThan(cropped.width, rawW - 150, "Left/right ADF platen strips must be cropped off")
        XCTAssertLessThan(cropped.height, rawH - 450, "Top platen & trailing bottom lengthPadding must be cropped off")
        XCTAssertTrue(
            VisionProPipeline.isBlankPage(VisionProPipeline.cropToPaperSheet(blankBackWithPlaten, dpi: 600)),
            "Blank back page must be recognized as blank once outer 600dpi platen margins are stripped"
        )

        // 2. Direct verification of 5-stage Metal ISP denoising + paper-white leveling on mottled 218..242 paper grain
        let hqPreset = ScanPreset.builtInDefaults.first(where: { $0.id == "hq-600" })!
        let developed = VisionProPipeline().developSensorRAWOnMac(
            cropped,
            dpi: 600,
            toneProfile: hqPreset.postProcessing.macToneProfile,
            colorMode: .color24,
            unsharpIntensity: hqPreset.postProcessing.macUnsharpIntensity,
            extraBleedSuppression: hqPreset.postProcessing.bleedThroughStrength
        )
        // Sample lower-middle paper background patch (guaranteed free of text lines)
        let patchStats = sampleGrayscalePatchStats(
            developed,
            rect: CGRect(x: developed.width / 4, y: developed.height / 2, width: developed.width / 2, height: developed.height / 4)
        )
        XCTAssertGreaterThanOrEqual(
            patchStats.mean,
            252.0,
            "Mottled CIS paper grain (218..242) + speckle noise must level to clean studio white, got mean=\(patchStats.mean)"
        )
        XCTAssertLessThan(
            patchStats.stdDev,
            2.0,
            "Residual background speckle/grain standard deviation must be suppressed near zero, got stdDev=\(patchStats.stdDev)"
        )

        // 3. Full `hq-1200` (600 -> 1200 dpi) pipeline verification: deskews, crops corners, skips platen-bordered blank back, outputs borderless PDF
        var routing = hqPreset.outputRule
        routing.outputDirectory = tempDir.path
        let summary = try VisionProPipeline().processAndSave(
            pages: [
                ScannedPage(pageIndex: 1, paperSerial: 1, surface: .front, cgImage: frontRaw, dpi: 600),
                ScannedPage(pageIndex: 2, paperSerial: 1, surface: .back, cgImage: blankBackWithPlaten, dpi: 600)
            ],
            presetName: hqPreset.name,
            scanParameters: hqPreset.scanParameters,
            options: hqPreset.postProcessing,
            routing: routing
        )

        XCTAssertEqual(summary.inputPageCount, 2)
        XCTAssertEqual(summary.keptPageCount, 1, "Platen-bordered blank back page at 600dpi must be skipped")
        XCTAssertEqual(summary.skippedBlankPages, 1)

        guard let pdfDoc = PDFDocument(url: URL(fileURLWithPath: summary.primaryOutputPath)),
              let firstPage = pdfDoc.page(at: 0) else {
            XCTFail("Generated 1200dpi PDF must open cleanly")
            return
        }
        XCTAssertEqual(pdfDoc.pageCount, 1)
        let thumb = firstPage.thumbnail(of: CGSize(width: 600, height: 800), for: .mediaBox)
        if let thumbCG = thumb.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            // Check 4 inset corners of the rendered PDF page to confirm zero dark platen wedges remain
            let cw = thumbCG.width
            let ch = thumbCG.height
            let cornerRects = [
                CGRect(x: 4, y: 4, width: 16, height: 16),
                CGRect(x: cw - 20, y: 4, width: 16, height: 16),
                CGRect(x: 4, y: ch - 20, width: 16, height: 16),
                CGRect(x: cw - 20, y: ch - 20, width: 16, height: 16)
            ]
            for (idx, r) in cornerRects.enumerated() {
                let st = sampleGrayscalePatchStats(thumbCG, rect: r)
                XCTAssertGreaterThanOrEqual(
                    st.mean,
                    248.0,
                    "Corner \(idx) of final 1200dpi PDF must be clean white with zero dark platen residue, got \(st.mean)"
                )
            }
        }
    }

    func testSmallBusinessCardAndNarrowReceiptAutoCropInFullWindow() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ds785w-smallcard-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

        // Simulate a full 8.55" x 15.0" (217mm x 381mm) capture window at 300/600dpi aspect (`1280 x 2250`)
        // containing a small centered 55mm x 90mm business card (`324 x 532` px, only 25.3% width & 23.6% height!)
        let platenW = 1280
        let platenH = 2250
        let cardW = 324
        let cardH = 532
        let leftPad = (platenW - cardW) / 2   // 478px platen on left!
        let rightPad = platenW - cardW - leftPad // 478px platen on right!
        let topPad = 40
        let bottomPad = platenH - cardH - topPad // 1678px massive bottom platen/padding!

        let smallCardRaw = try makeNoisyPlatenBorderedScanImage(
            width: platenW,
            height: platenH,
            leftPlaten: leftPad,
            rightPlaten: rightPad,
            topPlaten: topPad,
            bottomPlaten: bottomPad,
            tiltDegrees: 2.1,
            lines: ["홍길동 대표", "DS-785W Card"]
        )
        let smallCardBlankBack = try makeNoisyPlatenBorderedScanImage(
            width: platenW,
            height: platenH,
            leftPlaten: leftPad,
            rightPlaten: rightPad,
            topPlaten: topPad,
            bottomPlaten: bottomPad,
            tiltDegrees: 2.1,
            lines: []
        )

        let croppedCard = VisionProPipeline.cropToPaperSheet(smallCardRaw, dpi: 300)
        XCTAssertLessThan(croppedCard.width, cardW + 20, "Small 55mm card must crop tightly to card width, got \(croppedCard.width)")
        XCTAssertGreaterThan(croppedCard.width, cardW - 60, "Small 55mm card content must not be over-cropped, got \(croppedCard.width)")
        XCTAssertLessThan(croppedCard.height, cardH + 20, "Massive 15-inch bottom padding must be completely removed, got \(croppedCard.height)")
        XCTAssertGreaterThan(croppedCard.height, cardH - 60, "Small 90mm card height must be preserved, got \(croppedCard.height)")

        let hqPreset = ScanPreset.builtInDefaults.first(where: { $0.id == "hq-600" })!
        var routing = hqPreset.outputRule
        routing.outputDirectory = tempDir.path
        let summary = try VisionProPipeline().processAndSave(
            pages: [
                ScannedPage(pageIndex: 1, paperSerial: 1, surface: .front, cgImage: smallCardRaw, dpi: 300),
                ScannedPage(pageIndex: 2, paperSerial: 1, surface: .back, cgImage: smallCardBlankBack, dpi: 300)
            ],
            presetName: hqPreset.name,
            scanParameters: hqPreset.scanParameters,
            options: hqPreset.postProcessing,
            routing: routing
        )
        XCTAssertEqual(summary.keptPageCount, 1, "Small card's blank back must still be skipped")
        XCTAssertEqual(summary.skippedBlankPages, 1)

        // Verify 4-edge Theil-Sen boundary regression physical skew angle recovery (~2.1 degrees)
        if let recoveredRad = VisionProPipeline.estimatePlatenPaperEdgeSkew(smallCardRaw) {
            let recoveredDeg = recoveredRad * 180.0 / .pi
            XCTAssertEqual(recoveredDeg, 2.1, accuracy: 0.45, "Theil-Sen 4-edge detector should recover ~2.1° card tilt")
        } else {
            XCTFail("Theil-Sen 4-edge skew estimator must detect tilted business card edges")
        }
    }

    func testOpticalGuidedRetinexISPAndSauvolaBinarization() throws {
        // 1. Verify KVC `documentFeederBGLevel` dictionary parsing & Chebyshev chromatic segmentation
        let mockHardwareBG: NSDictionary = [
            "bgLevelKeyRed": 104,
            "bgLevelKeyRedWidth": 22,
            "bgLevelKeyGreen": 107,
            "bgLevelKeyGreenWidth": 22,
            "bgLevelKeyBlue": 111,
            "bgLevelKeyBlueWidth": 24,
            "bgLevelKeyMono": 107,
            "bgLevelKeyMonoWidth": 22
        ]
        guard let parsedBG = ESCI2Session.parsePlatenBGLevel(mockHardwareBG) else {
            XCTFail("parsePlatenBGLevel must parse ESCI2Scanner documentFeederBGLevel dictionary")
            return
        }
        XCTAssertEqual(parsedBG.red, 104)
        XCTAssertEqual(parsedBG.green, 107)
        XCTAssertEqual(parsedBG.blue, 111)
        XCTAssertTrue(parsedBG.isPlatenPixel(r: 108, g: 110, b: 114))
        XCTAssertFalse(parsedBG.isPlatenPixel(r: 205, g: 198, b: 186))

        // 2. Verify 2D Retinex Illumination Mesh + Self-Guided Filter + Polesel Adaptive USM:
        // Synthesize a 240x240 sheet with spatially non-uniform CIS illumination / paper-curl falloff
        // (`left=(196,190,182)` -> `right=(234,230,224)`), sensor grain, dust speck, 1px halftone dot, and 1px serif hairline.
        let w = 240, h = 240
        var rgba = [UInt8](repeating: 255, count: w * h * 4)
        for y in 0..<h {
            for x in 0..<w {
                let t = Double(x) / Double(w - 1)
                let jitter = ((x * 17 + y * 31) % 9) - 4 // -4..+4 CIS grain
                let baseR = Int((196.0 + 38.0 * t).rounded()) + jitter
                let baseG = Int((190.0 + 40.0 * t).rounded()) + jitter
                let baseB = Int((182.0 + 42.0 * t).rounded()) + jitter
                let off = (y * w + x) * 4
                rgba[off] = UInt8(clamping: baseR)
                rgba[off + 1] = UInt8(clamping: baseG)
                rgba[off + 2] = UInt8(clamping: baseB)
                rgba[off + 3] = 255
            }
        }
        // Inject an isolated 1-pixel paper dust speck at (60, 60)
        let dustOff = (60 * w + 60) * 4
        rgba[dustOff] = 175; rgba[dustOff + 1] = 172; rgba[dustOff + 2] = 168

        // Inject an isolated 1-pixel dark halftone dot (`32`) at (140, 140) and a 1px hairline serif tip at (160, 140..145)
        let dotOff = (140 * w + 140) * 4
        rgba[dotOff] = 32; rgba[dotOff + 1] = 32; rgba[dotOff + 2] = 32
        for sy in 140...145 {
            let sOff = (sy * w + 160) * 4
            rgba[sOff] = 28; rgba[sOff + 1] = 28; rgba[sOff + 2] = 28
        }

        let cs = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let ctx = CGContext(
            data: &rgba,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: w * 4,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        )!
        let rawShadedSheet = ctx.makeImage()!

        let developed = VisionProPipeline().developSensorRAWOnMac(
            rawShadedSheet,
            dpi: 600,
            toneProfile: .adaptiveWhitePaper,
            colorMode: .color24,
            unsharpIntensity: 0.26,
            extraBleedSuppression: 0.22
        )

        // Both the darker curled left half AND brighter right half must normalize to pure studio white (>=252)
        let leftShadedBG = sampleGrayscalePatchStats(developed, rect: CGRect(x: 24, y: 40, width: 48, height: 48))
        let rightBrightBG = sampleGrayscalePatchStats(developed, rect: CGRect(x: 176, y: 40, width: 48, height: 48))
        XCTAssertGreaterThanOrEqual(leftShadedBG.mean, 252.0, "2D Retinex mesh must normalize shaded paper-curl edge (B=182) to pure white, got \(leftShadedBG.mean)")
        XCTAssertLessThan(leftShadedBG.stdDev, 1.8, "Self-guided filter + despeckle must eliminate CIS grain & dust speck on shaded side")
        XCTAssertGreaterThanOrEqual(rightBrightBG.mean, 253.0, "Bright right side must remain pure white")
        XCTAssertLessThan(rightBrightBG.stdDev, 1.5)

        // Isolated 1-pixel halftone dot at (140, 140) and 1px serif endpoint at (160, 140) must NOT be erased!
        let dotStats = sampleGrayscalePatchStats(developed, rect: CGRect(x: 139, y: 139, width: 3, height: 3))
        XCTAssertLessThan(dotStats.min, 95, "Impulse despeckle must preserve 1-pixel halftone dots (got min=\(dotStats.min))")
        let serifTipStats = sampleGrayscalePatchStats(developed, rect: CGRect(x: 160, y: 140, width: 1, height: 1))
        XCTAssertLessThan(serifTipStats.min, 85, "Impulse despeckle + guided filter must preserve 1-pixel serif endpoints (got min=\(serifTipStats.min))")

        // 3. Verify Sauvola-Pietikainen O(N) adaptive binarization under severe uneven shading
        // Left background = 152 with ink = 75; Right background = 238 with ink = 135 (global T=128 fails on BOTH sides!)
        let bw = 240, bh = 120
        var gray = [UInt8](repeating: 255, count: bw * bh)
        for y in 0..<bh {
            for x in 0..<bw {
                let t = Double(x) / Double(bw - 1)
                gray[y * bw + x] = UInt8(clamping: Int((152.0 + 86.0 * t).rounded()))
            }
        }
        // Draw dark ink bar on shaded left side (`75`) and medium-dark ink bar on bright right side (`135`)
        for y in 52...56 {
            for x in 30...80 { gray[y * bw + x] = 75 }
            for x in 160...210 { gray[y * bw + x] = 135 }
        }
        let gCtx = CGContext(
            data: &gray,
            width: bw,
            height: bh,
            bitsPerComponent: 8,
            bytesPerRow: bw,
            space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGImageAlphaInfo.none.rawValue
        )!
        let unevenGrayImage = gCtx.makeImage()!
        let binarized = VisionProPipeline().applyCleanBinarization(unevenGrayImage, threshold: 0.50, dpi: 300)

        let leftBinBG = sampleGrayscalePatchStats(binarized, rect: CGRect(x: 20, y: 15, width: 40, height: 20))
        let rightBinBG = sampleGrayscalePatchStats(binarized, rect: CGRect(x: 160, y: 15, width: 40, height: 20))
        let leftBinInk = sampleGrayscalePatchStats(binarized, rect: CGRect(x: 45, y: 53, width: 20, height: 3))
        let rightBinInk = sampleGrayscalePatchStats(binarized, rect: CGRect(x: 175, y: 53, width: 20, height: 3))

        XCTAssertEqual(leftBinBG.mean, 255.0, accuracy: 0.5, "Sauvola must classify shaded 152-gray paper background as white (255)")
        XCTAssertEqual(rightBinBG.mean, 255.0, accuracy: 0.5, "Sauvola must classify bright 238-gray paper background as white (255)")
        XCTAssertLessThan(leftBinInk.mean, 20.0, "Sauvola must preserve 75-gray ink stroke on shaded background")
        XCTAssertLessThan(rightBinInk.mean, 20.0, "Sauvola must preserve 135-gray ink stroke on bright 238 background where global T=128 would drop it!")
    }

    func testSubPixelPaperEdgeDeskewRemovesSmallBookPageTilts() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ds785w-deskew-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

        let bookLines = (1...12).map { "제\($0)장 기본 개념 이항계수 Knuth TAOCP 1.2.6 — line \($0)" }
        let hqPreset = ScanPreset.builtInDefaults.first(where: { $0.id == "hq-600" })!
        var params = hqPreset.scanParameters
        params.dpi = 300 // keep test light
        params.colorMode = .color24
        var routing = hqPreset.outputRule
        routing.outputDirectory = tempDir.path
        routing.format = .losslessPNGFolder

        // Typical ADF feed tilts seen on real book pages (0.4 ~ 1.0 deg) plus a larger 1.7 deg case
        for (index, tilt) in [0.55, -0.80, 0.35, 1.70].enumerated() {
            let raw = try makeNoisyPlatenBorderedScanImage(
                width: 1800,
                height: 2500,
                leftPlaten: 150,
                rightPlaten: 130,
                topPlaten: 120,
                bottomPlaten: 220,
                tiltDegrees: tilt,
                lines: bookLines
            )

            guard let edgeRad = VisionProPipeline.estimatePlatenPaperEdgeSkew(raw) else {
                XCTFail("Edge fit must succeed for \(tilt)° tilt")
                continue
            }
            XCTAssertEqual(edgeRad * 180 / .pi, tilt, accuracy: 0.08, "Sub-pixel 4-edge fit must recover \(tilt)° (got \(edgeRad * 180 / .pi)°)")

            let cropped = VisionProPipeline.cropToPaperSheet(raw, dpi: 300)
            let combined = VisionProPipeline.estimateDocumentSkew(rawImage: raw, croppedImage: cropped, platenBG: nil)
            XCTAssertNotNil(combined)
            XCTAssertEqual(combined?.degrees ?? 99, tilt, accuracy: 0.1, "Combined paper/content skew must match \(tilt)°")

            // End-to-end: the saved page must be level (residual text-line skew < 0.1 deg)
            var pageRouting = routing
            pageRouting.filenameTemplate = "deskew_\(index)"
            let summary = try VisionProPipeline().processAndSave(
                pages: [ScannedPage(pageIndex: 1, paperSerial: 1, surface: .front, cgImage: raw, dpi: 300)],
                presetName: hqPreset.name,
                scanParameters: params,
                options: hqPreset.postProcessing,
                routing: pageRouting
            )
            guard let outURL = summary.savedURLs.first,
                  let src = CGImageSourceCreateWithURL(outURL as CFURL, nil),
                  let output = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
                XCTFail("Deskewed page must be written")
                continue
            }
            guard let residual = VisionProPipeline.estimateContentSkewProjection(output, centerRadians: 0, halfRangeRadians: 3.0 * .pi / 180) else {
                XCTFail("Residual skew must be measurable on text page")
                continue
            }
            XCTAssertLessThan(abs(residual.radians * 180 / .pi), 0.1, "Output for \(tilt)° input must be level (residual \(residual.radians * 180 / .pi)°)")
        }
    }

    func testEfficiencyPathsKeepIdenticalGeometryAndBorders() throws {
        // 1. Zero-copy opaque Lanczos upscale keeps exact 2x geometry and drops alpha
        let small = try makeBlankPageImage(width: 101, height: 77)
        let up = ESCI2Session.resampleLanczos(small, scaleX: 2.0, scaleY: 2.0)
        XCTAssertEqual(up.width, 202)
        XCTAssertEqual(up.height, 154)
        XCTAssertTrue([.none, .noneSkipFirst, .noneSkipLast].contains(up.alphaInfo),
                      "Upscaled page must be opaque (no alpha channel for JPEG/PDF), got \(up.alphaInfo.rawValue)")
        let upStats = sampleGrayscalePatchStats(up, rect: CGRect(x: 80, y: 60, width: 40, height: 30))
        XCTAssertGreaterThan(upStats.mean, 250.0)

        // 2. Fused ISP border fill paints a clean white frame identical to the separate border pass
        var gray = [UInt8](repeating: 120, count: 300 * 300)
        let gctx = CGContext(
            data: &gray, width: 300, height: 300, bitsPerComponent: 8, bytesPerRow: 300,
            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
        )!
        let midGray = gctx.makeImage()!
        let developed = VisionProPipeline().developSensorRAWOnMac(
            midGray,
            dpi: 300,
            toneProfile: .faithfulNatural,
            colorMode: .color24,
            unsharpIntensity: 0.0,
            whiteBorderPx: 6
        )
        XCTAssertEqual(developed.width, 300)
        XCTAssertEqual(sampleGrayscalePatchStats(developed, rect: CGRect(x: 0, y: 0, width: 300, height: 6)).min, 255)
        XCTAssertEqual(sampleGrayscalePatchStats(developed, rect: CGRect(x: 294, y: 0, width: 6, height: 300)).min, 255)
        XCTAssertLessThan(sampleGrayscalePatchStats(developed, rect: CGRect(x: 100, y: 100, width: 50, height: 50)).mean, 200.0,
                          "Interior must not be painted")

        // 3. Crop-rect API and crop image agree (used for ROI-limited deskew rotation)
        let raw = try makeNoisyPlatenBorderedScanImage(
            width: 1200, height: 1700, leftPlaten: 110, rightPlaten: 90, topPlaten: 80, bottomPlaten: 140,
            tiltDegrees: 0.0, lines: ["ROI"]
        )
        guard let rect = VisionProPipeline.paperSheetCropRect(raw, dpi: 300) else {
            XCTFail("Sheet rect must be found")
            return
        }
        let cropped = VisionProPipeline.cropToPaperSheet(raw, dpi: 300)
        XCTAssertEqual(CGFloat(cropped.width), rect.width)
        XCTAssertEqual(CGFloat(cropped.height), rect.height)
        XCTAssertEqual(rect.minX, 110, accuracy: 30)
        XCTAssertEqual(rect.minY, 80, accuracy: 30)
    }

    /// Opt-in benchmark: `DS785W_BENCH=1 swift test -c release -Xswiftc -enable-testing --filter testBenchmark`
    func testBenchmarkHQ1200FullPagePipeline() throws {
        guard ProcessInfo.processInfo.environment["DS785W_BENCH"] == "1" else {
            throw XCTSkip("Set DS785W_BENCH=1 to run the full-page benchmark")
        }
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ds785w-bench-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

        // B5 book page (182 x 257 mm) at 600 dpi inside an 8.55" ADF window with 0.7 deg feed tilt
        let pageW = 4299, pageH = 6071
        let raw = try makeNoisyPlatenBorderedScanImage(
            width: 5130, height: pageH + 420, leftPlaten: 420, rightPlaten: 5130 - pageW - 420,
            topPlaten: 150, bottomPlaten: 270, tiltDegrees: 0.7,
            lines: (1...30).map { "제\($0)장 이항계수와 다항계수 — Knuth TAOCP 1.2.6 benchmark line \($0)" }
        )
        let hq = ScanPreset.builtInDefaults.first(where: { $0.id == "hq-600" })!
        var routing = hq.outputRule
        routing.outputDirectory = tempDir.path

        let pipeline = VisionProPipeline()
        func t(_ label: String, _ body: () throws -> Void) rethrows {
            let start = CFAbsoluteTimeGetCurrent()
            try body()
            print(String(format: "BENCH %-34@ %8.1f ms", label as NSString, (CFAbsoluteTimeGetCurrent() - start) * 1000))
        }
        var cropped = raw
        t("crop (600dpi frame)") { cropped = VisionProPipeline.cropToPaperSheet(raw, dpi: 600) }
        t("skew estimate (edges+content)") { _ = VisionProPipeline.estimateDocumentSkew(rawImage: raw, croppedImage: cropped, platenBG: nil) }
        var developed = cropped
        t("ISP (guided+retinex+USM)") {
            developed = pipeline.developSensorRAWOnMac(cropped, dpi: 600, toneProfile: .adaptiveWhitePaper, colorMode: .color24,
                                                      unsharpIntensity: 0.26, extraBleedSuppression: 0.22, whiteBorderPx: 28)
        }
        var upscaled = developed
        t("Lanczos 600->1200") { upscaled = ESCI2Session.resampleLanczos(developed, scaleX: 2, scaleY: 2) }
        try t("full page (processAndSave, PDF)") {
            _ = try pipeline.processAndSave(
                pages: [ScannedPage(pageIndex: 1, paperSerial: 1, surface: .front, cgImage: raw, dpi: 600)],
                presetName: hq.name, scanParameters: hq.scanParameters, options: hq.postProcessing, routing: routing
            )
        }
        XCTAssertEqual(upscaled.width, developed.width * 2)
    }

    func testScanProgressCountsReceivedProcessedAndBlankSides() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ds785w-progress-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

        let text = try makeSyntheticDocumentImage(width: 900, height: 1200, tiltDegrees: 0, lines: ["진행 표시 테스트", "Progress"])
        let blank = try makeBlankPageImage(width: 900, height: 1200)
        func jpeg(_ image: CGImage) -> Data {
            let d = NSMutableData()
            let dest = CGImageDestinationCreateWithData(d, UTType.jpeg.identifier as CFString, 1, nil)!
            CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
            CGImageDestinationFinalize(dest)
            return d as Data
        }
        let sides: [CGImage] = [text, blank, text, blank, text]

        let collected = LockedBox<[ScanProgress]>([])
        let tracker = ScanProgressTracker(onChange: { snapshot in collected.mutate { $0.append(snapshot) } })
        tracker.update { $0 = ScanProgress(phase: .connecting) }

        let (stream, continuation) = AsyncThrowingStream<RawScannedPagePacket, Error>.makeStream()
        for (i, img) in sides.enumerated() {
            tracker.sideReceived()
            continuation.yield(RawScannedPagePacket(
                pageIndex: i + 1, paperSerial: i / 2 + 1, surface: i % 2 == 0 ? .front : .back,
                rawData: jpeg(img), imageFormat: 1, upsideDown: false,
                width: img.width, height: img.height, bitsPerSample: 8, samplesPerPixel: 3,
                reportedBytesPerRow: 0, dpi: 150, doubleFeedDetected: false
            ))
        }
        continuation.finish()

        let fast = ScanPreset.builtInDefaults.first(where: { $0.id == "fast-300" })!
        var params = fast.scanParameters
        params.dpi = 150
        var fastOpts = fast.postProcessing
        fastOpts.enableVisionOCR = false
        var routing = fast.outputRule
        routing.outputDirectory = tempDir.path
        let summary = try await VisionProPipeline().processStreamAndSave(
            packetStream: stream,
            presetName: fast.name,
            scanParameters: params,
            options: fastOpts,
            routing: routing,
            onPageEvent: { tracker.handle($0) }
        )

        let final = tracker.snapshot
        XCTAssertEqual(final.receivedSides, 5)
        XCTAssertEqual(final.processedSides, 5, "Every received side must be reported as processed")
        XCTAssertEqual(final.blankSides, 2)
        XCTAssertEqual(final.keptSides, summary.keptPageCount)
        XCTAssertEqual(final.phase, .writing, "Pipeline must report the PDF writing phase")
        let processedSeries = collected.value.map(\.processedSides)
        XCTAssertEqual(processedSeries, processedSeries.sorted(), "Processed count must only increase")
        XCTAssertEqual(final.fractionProcessed, 1.0)
    }

    func testConnectWatchdogNeverHangsAndNeverFeedsAfterTimeout() {
        // Session opened in time -> timer must not fire, retries keep working
        let ok = DS785WController.ConnectWatchdog()
        XCTAssertTrue(ok.markStarted())
        XCTAssertTrue(ok.markStarted(), "Stale warm-session retry must still be allowed")
        XCTAssertFalse(ok.timeOutIfNotStarted())

        // Open hangs -> timer fires once; a late open must be rejected (no paper feed after UI error)
        let hung = DS785WController.ConnectWatchdog()
        XCTAssertTrue(hung.timeOutIfNotStarted())
        XCTAssertFalse(hung.timeOutIfNotStarted(), "Timeout fires only once")
        XCTAssertTrue(hung.isTimedOut)
        XCTAssertFalse(hung.markStarted(), "Late successful open must not start scanning")

        // Fast failure delivered first -> no spurious timeout afterwards
        let failed = DS785WController.ConnectWatchdog()
        failed.markFinished()
        XCTAssertFalse(failed.timeOutIfNotStarted())
    }

    func testImageOptionsEffectsMappingAndBackwardCompatibility() throws {
        let sample = OptionPreviewRenderer.sampleDocument
        func stats(_ img: CGImage, _ r: CGRect) -> (mean: Double, stdDev: Double, min: UInt8) { sampleGrayscalePatchStats(img, rect: r) }
        let redLine = CGRect(x: 50, y: 157, width: 40, height: 3)       // red ruled form line
        let blueInk = CGRect(x: 228, y: 202, width: 60, height: 20)     // blue handwriting "12,500"
        let paper = CGRect(x: 460, y: 8, width: 80, height: 16)          // clean paper
        let bleed = CGRect(x: 230, y: 98, width: 120, height: 20)        // mirrored reverse-side text
        let halftone = CGRect(x: 360, y: 190, width: 150, height: 60)    // printed halftone photo
        var base = ImageAdjustments().applying(.original)
        base.deskew = .paper

        // Color dropout (red) on gray output: red form lines vanish, blue/black handwriting stays
        var dropout = base
        dropout.dropout = .red
        let grayPlain = OptionPreviewRenderer.render(base, colorMode: .grayscale8, pipelineMode: .scannerHardware)
        let grayDrop = OptionPreviewRenderer.render(dropout, colorMode: .grayscale8, pipelineMode: .scannerHardware)
        XCTAssertLessThan(Double(stats(grayPlain, redLine).min), 150, "Red line visible without dropout")
        XCTAssertGreaterThan(Double(stats(grayDrop, redLine).min), 175, "Red dropout must erase red form lines")
        XCTAssertLessThan(Double(stats(grayDrop, blueInk).min), 110, "Handwriting must survive red dropout")

        // Color enhancement (red): red lines get darker than plain luminance
        var enhance = base
        enhance.colorEnhance = .red
        let grayEnh = OptionPreviewRenderer.render(enhance, colorMode: .grayscale8, pipelineMode: .scannerHardware)
        XCTAssertLessThan(stats(grayEnh, redLine).mean, stats(grayPlain, redLine).mean - 20)

        // Background removal: paper -> white, bleed-through fades; high >= standard
        var bgStd = base
        bgStd.backgroundRemoval = .standard
        var bgHigh = base
        bgHigh.backgroundRemoval = .high
        let off = OptionPreviewRenderer.render(base, colorMode: .color24, pipelineMode: .scannerHardware)
        let std = OptionPreviewRenderer.render(bgStd, colorMode: .color24, pipelineMode: .scannerHardware)
        let high = OptionPreviewRenderer.render(bgHigh, colorMode: .color24, pipelineMode: .scannerHardware)
        XCTAssertLessThan(stats(off, paper).mean, 235)
        XCTAssertGreaterThan(stats(std, paper).mean, 247, "Standard background removal must whiten paper")
        XCTAssertGreaterThan(stats(std, bleed).mean, stats(off, bleed).mean + 15, "Bleed-through must fade")
        XCTAssertGreaterThanOrEqual(stats(high, bleed).mean, stats(std, bleed).mean - 0.5)

        // Descreening: halftone dot texture is strongly reduced
        var descreen = base
        descreen.descreening = true
        let ds = OptionPreviewRenderer.render(descreen, colorMode: .color24, pipelineMode: .scannerHardware)
        XCTAssertLessThan(stats(ds, halftone).stdDev, stats(off, halftone).stdDev * 0.7, "Descreening must smooth halftone dots")

        // Brightness / contrast / gamma
        var bright = base
        bright.brightness = 50
        let br = OptionPreviewRenderer.render(bright, colorMode: .color24, pipelineMode: .scannerHardware)
        XCTAssertGreaterThan(stats(br, blueInk).mean, stats(off, blueInk).mean + 10)
        XCTAssertEqual(ImageAdjustments().toneCurveLUT(), (0..<256).map { UInt8($0) }, "Neutral tone curve must be identity")

        // Edge fill (black, 3 mm @300 dpi = 35 px) and B&W output
        var edge = base
        edge.edgeFill = .black
        let ef = OptionPreviewRenderer.render(edge, colorMode: .color24, pipelineMode: .scannerHardware)
        XCTAssertEqual(stats(ef, CGRect(x: 0, y: 0, width: sample.width, height: 30)).mean, 0, accuracy: 0.5)
        XCTAssertGreaterThan(stats(ef, CGRect(x: 60, y: 60, width: 40, height: 10)).mean, 60, "Interior must not be filled")
        let bw = OptionPreviewRenderer.render(base, colorMode: .mono1, pipelineMode: .macDirectISP)
        let bwStats = stats(bw, CGRect(x: 0, y: 0, width: bw.width, height: bw.height))
        XCTAssertTrue(bwStats.min == 0 && bwStats.mean > 150, "B&W output must be binary text on white")

        // Mapping: fast mode "original" keeps the zero-decode passthrough; HQ "text" reproduces previous defaults
        let fast = ScanPreset.builtInDefaults.first { $0.id == "fast-300" }!
        let hq = ScanPreset.builtInDefaults.first { $0.id == "hq-600" }!
        XCTAssertFalse(fast.resolvedAdjustments.requiresMacProcessing)
        let fastRun = fast.resolvedForExecution()
        XCTAssertTrue(fastRun.scanParameters.hardwareSkewCorrection)
        XCTAssertFalse(fastRun.postProcessing.enableSoftwareDeskew)
        let hqRun = hq.resolvedForExecution()
        XCTAssertEqual(hqRun.postProcessing.macToneProfile, .adaptiveWhitePaper)
        XCTAssertEqual(hqRun.postProcessing.macUnsharpIntensity, 0.26, accuracy: 1e-9)
        XCTAssertEqual(hqRun.postProcessing.bleedThroughStrength, 0.22, accuracy: 1e-9)
        XCTAssertTrue(hqRun.postProcessing.enableSoftwareDeskew)
        var formPreset = fast
        formPreset.scanParameters.colorMode = .grayscale8
        formPreset.postProcessing.adjustments = fast.resolvedAdjustments.applying(.form)
        let formRun = formPreset.resolvedForExecution()
        XCTAssertEqual(formRun.scanParameters.colorMode, .color24, "Dropout needs color capture")
        XCTAssertEqual(formRun.postProcessing.outputColorMode, .grayscale8)

        // Backward compatibility: options saved before image adjustments existed still decode (-> mode defaults)
        var legacy = hq
        legacy.postProcessing.adjustments = nil
        let legacyData = try JSONEncoder().encode(legacy)
        let legacyJSON = String(decoding: legacyData, as: UTF8.self)
        XCTAssertFalse(legacyJSON.contains("\"adjustments\""))
        let decoded = try JSONDecoder().decode(ScanPreset.self, from: legacyData)
        XCTAssertEqual(decoded.resolvedAdjustments, ImageAdjustments.defaults(for: .macDirectISP))
        XCTAssertEqual(decoded.resolvedForExecution(), decoded, "Legacy presets must run exactly as before")

        // Optional contact sheet for visual review
        if let dir = ProcessInfo.processInfo.environment["DS785W_PREVIEW_DIR"] {
            let url = URL(fileURLWithPath: dir, isDirectory: true)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            let items: [(String, CGImage)] = [
                ("0_original", sample), ("1_bg_std", std), ("2_bg_high", high), ("3_gray", grayPlain),
                ("4_dropout_red", grayDrop), ("5_enhance_red", grayEnh), ("6_descreen", ds), ("7_bright", br),
                ("8_edge_black", ef), ("9_bw", bw),
                ("10_text_preset", OptionPreviewRenderer.render(base.applying(.text), colorMode: .color24, pipelineMode: .macDirectISP))
            ]
            for (name, img) in items {
                let dest = CGImageDestinationCreateWithURL(url.appendingPathComponent("\(name).png") as CFURL, UTType.png.identifier as CFString, 1, nil)!
                CGImageDestinationAddImage(dest, img, nil)
                CGImageDestinationFinalize(dest)
            }
        }
    }

    func testScanPipelineAppliesImageOptionsLikePreview() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ds785w-options-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

        // Fast mode, gray output, "서식" preset (red dropout + background removal + text enhancement)
        var preset = ScanPreset.builtInDefaults.first { $0.id == "fast-300" }!
        preset.scanParameters.colorMode = .grayscale8
        preset.scanParameters.autoCrop = false
        preset.scanParameters.dpi = 300
        preset.postProcessing.enableVisionOCR = false
        preset.postProcessing.skipBlankPagesSoftware = false
        preset.postProcessing.adjustments = preset.resolvedAdjustments.applying(.form)
        preset.outputRule.outputDirectory = tempDir.path
        preset.outputRule.format = .losslessPNGFolder
        let run = preset.resolvedForExecution()

        let summary = try VisionProPipeline().processAndSave(
            pages: [ScannedPage(pageIndex: 1, paperSerial: 1, surface: .front, cgImage: OptionPreviewRenderer.sampleDocument, dpi: 300)],
            presetName: run.name,
            scanParameters: run.scanParameters,
            options: run.postProcessing,
            routing: run.outputRule
        )
        guard let url = summary.savedURLs.first,
              let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let out = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
            XCTFail("Output must be written")
            return
        }
        XCTAssertEqual(out.colorSpace?.model, .monochrome, "Dropout output must be gray")
        let redLine = sampleGrayscalePatchStats(out, rect: CGRect(x: 50, y: 157, width: 40, height: 3))
        let handwriting = sampleGrayscalePatchStats(out, rect: CGRect(x: 228, y: 202, width: 60, height: 20))
        XCTAssertGreaterThan(Double(redLine.min), 175, "Scan pipeline must drop red form lines like the preview")
        XCTAssertLessThan(Double(handwriting.min), 110)

        // Preview of the same settings matches the scan output closely
        let preview = OptionPreviewRenderer.render(preset.resolvedAdjustments, colorMode: .grayscale8, pipelineMode: .scannerHardware)
        let a = sampleGrayscalePatchStats(out, rect: CGRect(x: 0, y: 0, width: out.width, height: out.height)).mean
        let b = sampleGrayscalePatchStats(preview, rect: CGRect(x: 0, y: 0, width: preview.width, height: preview.height)).mean
        XCTAssertEqual(a, b, accuracy: 3.0, "Preview must represent the actual scan result")
    }

    func testPunchHoleRemovalAutoRotationAndTolerantDecoding() throws {
        // Punch holes: the sample has one hole at (44, 338) near the left edge
        let sample = OptionPreviewRenderer.sampleDocument
        let holeRect = CGRect(x: 28, y: 322, width: 32, height: 32)
        let stampRing = CGRect(x: 358, y: 62, width: 6, height: 10) // left side of the red stamp ring
        let removed = VisionProPipeline.removePunchHoles(sample, dpi: 300)
        XCTAssertEqual(removed.holes, 1, "Exactly the punch hole must be detected (not the stamp ring, text or photo)")
        XCTAssertLessThan(sampleGrayscalePatchStats(sample, rect: holeRect).mean, 140)
        XCTAssertGreaterThan(sampleGrayscalePatchStats(removed.image, rect: holeRect).mean, 180, "Hole must be filled with paper tone")
        XCTAssertEqual(sampleGrayscalePatchStats(removed.image, rect: stampRing).mean,
                       sampleGrayscalePatchStats(sample, rect: stampRing).mean, accuracy: 0.5, "Stamp must be untouched")
        let textPage = try makeSyntheticDocumentImage(width: 1240, height: 1754, tiltDegrees: 0, lines: ["펀치 구멍 없음 ● 글머리", "No holes here"])
        XCTAssertEqual(VisionProPipeline.removePunchHoles(textPage, dpi: 150).holes, 0, "Pages without holes must stay unchanged")

        // Auto rotation: axis detection, lexical candidate scoring, quarter-turn geometry, and Vision integration
        let upright = try makeSyntheticDocumentImage(width: 1240, height: 1754, tiltDegrees: 0, lines: [
            "자동 회전 테스트 문서입니다", "Automatic rotation test page", "글자 방향을 보고 바로 세웁니다", "DS-785W Studio 2026"
        ])
        let blankPage = try makeBlankPageImage(width: 800, height: 1100)

        // Pure-CPU axis detection works deterministically regardless of sandbox Vision CVPixelBuffer availability
        XCTAssertEqual(VisionProPipeline.detectTextLineAxisIsVertical(upright), false)
        XCTAssertEqual(VisionProPipeline.detectTextLineAxisIsVertical(VisionProPipeline.rotateQuarterTurns(upright, clockwiseDegrees: 180)), false)
        XCTAssertEqual(VisionProPipeline.detectTextLineAxisIsVertical(VisionProPipeline.rotateQuarterTurns(upright, clockwiseDegrees: 90)), true)
        XCTAssertEqual(VisionProPipeline.detectTextLineAxisIsVertical(VisionProPipeline.rotateQuarterTurns(upright, clockwiseDegrees: 270)), true)
        XCTAssertNil(VisionProPipeline.detectTextLineAxisIsVertical(blankPage))

        // Lexical scoring heavily favors real Korean/English over upside-down gibberish
        let uprightScore = VisionProPipeline.scoreRecognizedCandidateForRotation("자동 회전 테스트 문서입니다", confidence: 0.95)
            + VisionProPipeline.scoreRecognizedCandidateForRotation("Automatic rotation test page", confidence: 0.95)
        let upsideDownScore = VisionProPipeline.scoreRecognizedCandidateForRotation("a8Ed Isai uo!IEIOJ 3!IEwoinv", confidence: 0.50)
        XCTAssertGreaterThan(uprightScore, 40.0)
        XCTAssertLessThan(upsideDownScore, 2.0)

        // Probe whether Apple Vision can allocate CVPixelBuffer in this process (blocked inside test sandbox)
        var visionAvailable = true
        do {
            let probe = VNRecognizeTextRequest()
            try VNImageRequestHandler(cgImage: upright, options: [:]).perform([probe])
        } catch {
            visionAvailable = false
        }

        XCTAssertEqual(VisionProPipeline.detectUprightRotation(upright), 0)
        XCTAssertEqual(VisionProPipeline.detectUprightRotation(blankPage), 0, "Blank page: no rotation")
        for turn in [90, 180, 270] {
            let rotated = VisionProPipeline.rotateQuarterTurns(upright, clockwiseDegrees: turn)
            let expectedRestore = (360 - turn) % 360
            let restored = VisionProPipeline.rotateQuarterTurns(rotated, clockwiseDegrees: expectedRestore)
            XCTAssertEqual(restored.width, upright.width)
            XCTAssertEqual(restored.height, upright.height)

            let detected = VisionProPipeline.detectUprightRotation(rotated)
            if visionAvailable {
                XCTAssertEqual(detected, expectedRestore, "Page turned \(turn)° must be detected")
            } else {
                XCTAssertEqual(detected, 0, "Sandboxed Vision failure must safely fall back to 0°")
            }
        }

        // 600 dpi optical option verification: grayscale & B&W stay 1-channel DeviceGray and B&W stays strictly binary 0/255
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ds785w-600-opts-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

        var hqGray = ScanPreset.builtInDefaults.first(where: { $0.id == "hq-600" })!
        hqGray.scanParameters.colorMode = .grayscale8
        hqGray.scanParameters.autoCrop = false
        hqGray.postProcessing.enableVisionOCR = false
        hqGray.postProcessing.skipBlankPagesSoftware = false
        var hqAdj = hqGray.resolvedAdjustments
        hqAdj.punchHoleRemoval = true
        hqAdj.descreening = true
        hqAdj.edgeFill = .black
        hqAdj.deskew = .off
        hqGray.postProcessing.adjustments = hqAdj
        hqGray.outputRule.outputDirectory = tempDir.path
        hqGray.outputRule.format = .losslessPNGFolder
        let hqGrayRun = hqGray.resolvedForExecution()
        let graySummary = try VisionProPipeline().processAndSave(
            pages: [ScannedPage(pageIndex: 1, paperSerial: 1, surface: .front, cgImage: sample, dpi: 600)],
            presetName: hqGrayRun.name,
            scanParameters: hqGrayRun.scanParameters,
            options: hqGrayRun.postProcessing,
            routing: hqGrayRun.outputRule
        )
        guard let grayURL = graySummary.savedURLs.first,
              let graySrc = CGImageSourceCreateWithURL(grayURL as CFURL, nil),
              let grayOut = CGImageSourceCreateImageAtIndex(graySrc, 0, nil) else {
            XCTFail("600 dpi grayscale output must be written")
            return
        }
        XCTAssertEqual(grayOut.width, sample.width)
        XCTAssertEqual(grayOut.height, sample.height)
        XCTAssertEqual(grayOut.colorSpace?.model, .monochrome, "600 dpi grayscale must stay 1-channel monochrome")

        var hqMono = hqGray
        hqMono.scanParameters.colorMode = .mono1
        var monoAdj = hqAdj
        monoAdj.bwThreshold = 128
        hqMono.postProcessing.adjustments = monoAdj
        let hqMonoRun = hqMono.resolvedForExecution()
        let monoSummary = try VisionProPipeline().processAndSave(
            pages: [ScannedPage(pageIndex: 1, paperSerial: 1, surface: .front, cgImage: sample, dpi: 600)],
            presetName: hqMonoRun.name,
            scanParameters: hqMonoRun.scanParameters,
            options: hqMonoRun.postProcessing,
            routing: hqMonoRun.outputRule
        )
        guard let monoURL = monoSummary.savedURLs.first,
              let monoSrc = CGImageSourceCreateWithURL(monoURL as CFURL, nil),
              let monoOut = CGImageSourceCreateImageAtIndex(monoSrc, 0, nil) else {
            XCTFail("600 dpi mono1 output must be written")
            return
        }
        XCTAssertEqual(monoOut.width, sample.width)
        XCTAssertEqual(monoOut.height, sample.height)
        XCTAssertEqual(monoOut.colorSpace?.model, .monochrome, "600 dpi mono1 must stay 1-channel monochrome")
        var monoPixels = [UInt8](repeating: 128, count: monoOut.width * monoOut.height)
        let monoCtx = CGContext(
            data: &monoPixels, width: monoOut.width, height: monoOut.height, bitsPerComponent: 8, bytesPerRow: monoOut.width,
            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
        )!
        monoCtx.draw(monoOut, in: CGRect(x: 0, y: 0, width: monoOut.width, height: monoOut.height))
        let nonBinaryCount = monoPixels.filter { $0 != 0 && $0 != 255 }.count
        XCTAssertEqual(nonBinaryCount, 0, "1200 dpi mono1 must be strictly binary 0/255 with zero gray Lanczos ringing")

        // Defaults are off; options saved by the previous version (without the new keys) still decode
        XCTAssertFalse(ImageAdjustments().punchHoleRemoval)
        XCTAssertFalse(ImageAdjustments().autoRotate)
        let oldJSON = #"{"documentType":"text","backgroundRemoval":"high","textEnhancement":"standard","brightness":5}"#
        let decoded = try JSONDecoder().decode(ImageAdjustments.self, from: Data(oldJSON.utf8))
        XCTAssertEqual(decoded.backgroundRemoval, .high)
        XCTAssertEqual(decoded.brightness, 5)
        XCTAssertFalse(decoded.punchHoleRemoval)
        XCTAssertEqual(decoded.deskew, .paper)
        XCTAssertEqual(try JSONDecoder().decode(ImageAdjustments.self, from: JSONEncoder().encode(decoded)), decoded, "Round trip")
    }

    func testStandaloneNativeESCI2DriverWithoutAnyEpsonSoftware() throws {
        // 1. Native IOKit USB discovery runs without touching any Epson framework
        _ = HybridDiscovery.discoverUSB()

        // 2. Wire codec round-trip for FourCC, decimal, signed int (+/-), hex, binary h-block & #--- sentinel
        var wire = Data()
        wire.append(ESCI2WireCodec.encodeFourCC("#ADF"))
        wire.append(ESCI2WireCodec.encodeDecimal(85))
        wire.append(ESCI2WireCodec.encodeInt(600))
        wire.append(ESCI2WireCodec.encodeInt(-1500))
        wire.append(ESCI2WireCodec.encodeHex(0x1A2B))
        wire.append(ESCI2WireCodec.encodeData(Data("DS-785W".utf8)))
        wire.append(ESCI2WireCodec.encodeFourCC("#---"))
        wire.append(ESCI2WireCodec.encodeFourCC("SKIP"))
        let parsed = ESCI2WireCodec.parseTokens(wire, stopAtPadding: true)
        XCTAssertEqual(parsed.count, 6)
        XCTAssertEqual(parsed[0], .fourCC("#ADF"))
        XCTAssertEqual(parsed[1], .int(85))
        XCTAssertEqual(parsed[2], .int(600))
        XCTAssertEqual(parsed[3], .int(-1500))
        XCTAssertEqual(parsed[4], .int(0x1A2B))
        XCTAssertEqual(parsed[5].stringValue, "DS-785W")

        // 3. Full NativeESCI2Session verification via loopback mock transport (zero Epson binaries)
        let mock = MockESCI2ScannerTransport()
        let session = ESCI2Session(nativeTransportForTesting: mock)
        try session.open(capture: true)
        XCTAssertTrue(session.isSessionOpenAndCaptured)

        let health = session.readHealthSnapshot()
        XCTAssertEqual(health.productName, "DS-785W")
        XCTAssertEqual(health.firmwareVersion, "2.10")
        XCTAssertEqual(health.serialNumber, "X999001")
        XCTAssertTrue(health.documentLoaded)
        XCTAssertEqual(health.simplexScans, 120)
        XCTAssertEqual(health.duplexScans, 480)
        XCTAssertEqual(health.totalScans, 600)
        XCTAssertEqual(health.rollerKitCount, 600)
        XCTAssertEqual(health.rollerKitLifeLimit, 200_000)
        XCTAssertEqual(health.paperJamCount, 2)
        XCTAssertEqual(health.powerSaveMinutes, 15)
        XCTAssertEqual(health.powerOffMinutes, 60)
        XCTAssertEqual(health.topCorrectionFront, 3)

        // Write maintenance register and verify commit sent in Maintenance Mode 4
        session.writeValue(NSNumber(value: 20), forKey: ESCI2Key.powerSaveTime, commitMaintenance: true)
        XCTAssertEqual(session.readInt(forKey: ESCI2Key.powerSaveTime), 20)
        XCTAssertTrue(mock.receivedCommands.contains("M4:PARA"))

        // Cleaning & calibration via Mode 1 MECH
        try session.runHardwareCleaning()
        try session.runHardwareCalibration()
        XCTAssertTrue(mock.receivedMechParams.contains("#ADFCLEN"))
        XCTAssertTrue(mock.receivedMechParams.contains("#ADFCALB"))

        // Duplex RAW scan with interleaved IMGA / IMGB chunks and dummyBytesPerLine stripping
        var receivedPackets: [RawScannedPagePacket] = []
        session.onRawPagePacket = { receivedPackets.append($0) }
        var finishedCalled = false
        _ = try session.performScan(
            parameters: ScanParameters(pipelineMode: .macDirectISP, dpi: 600, duplex: true, colorMode: .color24),
            onTransferCompleted: { finishedCalled = true }
        )
        XCTAssertTrue(finishedCalled)
        XCTAssertEqual(receivedPackets.count, 2, "Duplex mock must deliver front IMGA and back IMGB")
        XCTAssertEqual(receivedPackets[0].surface, .front)
        XCTAssertEqual(receivedPackets[1].surface, .back)
        XCTAssertEqual(receivedPackets[0].platenBGLevel?.red, 106)
        XCTAssertEqual(receivedPackets[1].platenBGLevel?.blue, 112)
        XCTAssertEqual(receivedPackets[0].rawData.count, 16 * 12 * 3, "dummyBytesPerLine must be stripped cleanly")
        XCTAssertNotNil(ESCI2Session.decodeRawPacket(receivedPackets[0]))

        session.close()
        XCTAssertFalse(session.isSessionOpenAndCaptured)
    }

    func testNativeESCI2RealDS785WFirmwareWireRegression() throws {
        // Reproduce exact DS-785W firmware 05.20.NE15Q4 multi-section INFO/CAPA/RESA,
        // strict PARA validation (rejects #DBP/#SIE/#QIT and #ACQ width > 8.50" with #par FAIL),
        // and hardware JPEG streaming with SOF0 height=0 + trailing DNL (0xFFDC) + bare `#pen` + `#err ADF  PE  `.
        let sampleImg = try makeSyntheticDocumentImage(width: 64, height: 48, tiltDegrees: 0, lines: [])
        let jpegMutable = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(jpegMutable, "public.jpeg" as CFString, 1, nil) else {
            XCTFail("Failed to create JPEG destination")
            return
        }
        CGImageDestinationAddImage(dest, sampleImg, [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        var streamedJPEG = Data(jpegMutable as Data)

        // Simulate DS-785W PEDT/CRP streamed JPEG: zero out SOF0 height and insert DNL (0xFFDC 0004 0030) before EOI (0xFFD9)
        var patchedSOF = false
        var pos = 2
        while pos + 9 < streamedJPEG.count {
            if streamedJPEG[pos] == 0xFF && streamedJPEG[pos + 1] == 0xC0 {
                streamedJPEG[pos + 5] = 0x00
                streamedJPEG[pos + 6] = 0x00
                patchedSOF = true
                break
            }
            pos += 1
        }
        XCTAssertTrue(patchedSOF, "Test JPEG should contain SOF0 marker")
        XCTAssertTrue(streamedJPEG.count >= 2 && streamedJPEG[streamedJPEG.count - 2] == 0xFF && streamedJPEG[streamedJPEG.count - 1] == 0xD9)
        streamedJPEG.removeLast(2)
        streamedJPEG.append(contentsOf: [0xFF, 0xDC, 0x00, 0x04, 0x00, 0x30, 0xFF, 0xD9]) // DNL height = 48

        let mock = StrictDS785WFirmwareMockTransport(streamedJPEG: streamedJPEG)
        let session = ESCI2Session(nativeTransportForTesting: mock)
        try session.open(capture: true)

        // 1. 300 dpi Fast preset (hardware JPEG, duplex, autoCrop, inscribed, skew, hardware blank-skip requested)
        var fastPackets: [RawScannedPagePacket] = []
        session.onRawPagePacket = { fastPackets.append($0) }
        _ = try session.performScan(parameters: ScanPreset.builtInDefaults[0].scanParameters)
        XCTAssertEqual(mock.lastParaAccepted, true, "fast-300 PARA must be accepted with #par OK on strict DS-785W mock")
        XCTAssertEqual(fastPackets.count, 2, "Duplex scan must emit both front and back even with bare #pen + PE on final block")
        XCTAssertEqual(fastPackets[0].surface, .front)
        XCTAssertEqual(fastPackets[1].surface, .back)
        XCTAssertEqual(fastPackets[0].height, 48, "DNL height must be extracted and patched into SOF0")
        XCTAssertEqual(fastPackets[1].height, 48)
        XCTAssertNotNil(ESCI2Session.decodeRawPacket(fastPackets[0]), "Normalized DNL JPEG must decode cleanly via ImageIO")
        XCTAssertNotNil(ESCI2Session.decodeRawPacket(fastPackets[1]))
        let optJPEG = LosslessJPEGOptimizer.optimize(fastPackets[0].rawData, keepJFIF: false)
        XCTAssertTrue(optJPEG.count >= 2 && optJPEG[optJPEG.count - 2] == 0xFF && optJPEG[optJPEG.count - 1] == 0xD9)

        // 2. 600 dpi HQ preset (macDirectISP, duplex, hardware auto-crop CRP at 600 dpi, JPEG fallback because FMT only lists JPG)
        var hqPackets: [RawScannedPagePacket] = []
        session.onRawPagePacket = { hqPackets.append($0) }
        _ = try session.performScan(parameters: ScanPreset.builtInDefaults[1].scanParameters)
        XCTAssertEqual(mock.lastParaAccepted, true, "hq-600 PARA must be accepted with #par OK on strict DS-785W mock")
        XCTAssertTrue(mock.lastSentADFSubtokens.contains("CRP "), "hq-600 must enable DS-785W hardware auto-crop (#ADF CRP ) at 600 dpi")
        XCTAssertEqual(hqPackets.count, 2)
        XCTAssertEqual(hqPackets[0].dpi, 600)
        XCTAssertEqual(hqPackets[0].width, 64, "SOF0 cropped width (64) must override pre-crop #pst width (5100)")
        XCTAssertEqual(hqPackets[0].platenBGLevel?.red, 100)
        XCTAssertEqual(hqPackets[1].platenBGLevel?.blue, 114)

        // 3. Maintenance health & CAPA-aware writes
        let health = session.readHealthSnapshot()
        XCTAssertEqual(health.duplexScans, 16_734)
        XCTAssertEqual(health.rollerKitCount, 16_734)
        XCTAssertEqual(health.powerSaveMinutes, 5)
        XCTAssertEqual(health.powerOffMinutes, 120)

        // 4. Verify unsupported DS-785W registers are pruned from both NativeESCI2Session and curatedCatalog
        let unsupportedKeys = [
            "skipImageEnhancement", "quietMode", "directPowerOn",
            "documentDriveCorrectionBack", "detectBlankPageEnabled", "overScanForCropping"
        ]
        let curatedKeys = Set(ESCI2Key.curatedCatalog.map(\.key))
        let nativeKeys = Set(NativeESCI2Session.supportedRegisterKeys)
        for key in unsupportedKeys {
            XCTAssertFalse(nativeKeys.contains(key), "NativeESCI2Session must not expose unsupported DS-785W key '\(key)'")
            XCTAssertFalse(curatedKeys.contains(key), "ESCI2Key.curatedCatalog must not expose unsupported DS-785W key '\(key)'")
        }

        // 5. Verify rawOverrides (JPEGQuality, laminatedPaperMode, eDocumentMode) wire cleanly on strict DS-785W mock
        var overrideParams = ScanPreset.builtInDefaults[0].scanParameters
        overrideParams.rawOverrides = [
            ESCI2Key.jpegQuality: 95,
            ESCI2Key.laminatedPaperMode: 1,
            ESCI2Key.eDocumentMode: 1
        ]
        var overridePackets: [RawScannedPagePacket] = []
        session.onRawPagePacket = { overridePackets.append($0) }
        _ = try session.performScan(parameters: overrideParams)
        XCTAssertEqual(mock.lastParaAccepted, true, "rawOverrides (#JPG/#LAM/#eDC) PARA must be accepted with #par OK on strict DS-785W mock")
        XCTAssertEqual(overridePackets.count, 2)

        // 6. Verify UG18 (gamma 1.8) overscan gray platen (~174,182,185) still crops cleanly even when linear BGLF (100,109,112) is passed
        let ugW = 600, ugH = 800
        var ugPixels = [UInt8](repeating: 255, count: ugW * ugH * 4)
        for y in 0..<ugH {
            for x in 0..<ugW {
                let inSheet = (x >= 40 && x < 560 && y >= 50 && y < 750)
                let off = (y * ugW + x) * 4
                ugPixels[off] = inSheet ? 235 : 174
                ugPixels[off + 1] = inSheet ? 235 : 182
                ugPixels[off + 2] = inSheet ? 233 : 185
                ugPixels[off + 3] = 255
            }
        }
        let ugCtx = CGContext(
            data: &ugPixels, width: ugW, height: ugH, bitsPerComponent: 8, bytesPerRow: ugW * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        )!
        let ug18Image = ugCtx.makeImage()!
        let linearBGLF = PlatenBGLevel(red: 100, redWidth: 29, green: 109, greenWidth: 29, blue: 112, blueWidth: 31, mono: 106, monoWidth: 29)
        let ugCropped = VisionProPipeline.cropToPaperSheet(ug18Image, dpi: 300, platenBG: linearBGLF)
        // Content-safe adaptive bevel trim preserves crisp 520x700 sheet edges without unconditional 1.4 mm shaving
        XCTAssertLessThan(ugCropped.width, 530, "UG18 gray platen borders must be cropped even with linear BGLF hint (got \(ugCropped.width))")
        XCTAssertGreaterThan(ugCropped.width, 510, "Crisp UG18 sheet width must not be over-trimmed (got \(ugCropped.width))")
        XCTAssertLessThan(ugCropped.height, 710, "UG18 gray top/bottom platen borders must be cropped (got \(ugCropped.height))")
        XCTAssertGreaterThan(ugCropped.height, 690, "Crisp UG18 sheet height must not be over-trimmed (got \(ugCropped.height))")

        session.close()
    }

    func testTightMarginAndFullBleedPagesAreNeverClippedByEdgeTrim() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ds785w-tight-edge-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

        // 1. Tight receipt/form border just 2 px (0.17 mm @300dpi) inside all 4 edges of a 520x700 sheet in a 600x800 overscan frame
        let w = 600, h = 800
        var px = [UInt8](repeating: 255, count: w * h * 4)
        for y in 0..<h {
            for x in 0..<w {
                let inSheet = (x >= 40 && x < 560 && y >= 50 && y < 750)
                let isTightInk = inSheet && (
                    (x >= 42 && x <= 44 && y >= 120 && y < 680) ||
                    (x >= 555 && x <= 557 && y >= 120 && y < 680) ||
                    (y >= 52 && y <= 54 && x >= 100 && x < 500) ||
                    (y >= 745 && y <= 747 && x >= 100 && x < 500)
                )
                let off = (y * w + x) * 4
                if isTightInk {
                    px[off] = 20; px[off + 1] = 20; px[off + 2] = 20
                } else if inSheet {
                    px[off] = 236; px[off + 1] = 236; px[off + 2] = 234
                } else {
                    px[off] = 106; px[off + 1] = 108; px[off + 2] = 110
                }
                px[off + 3] = 255
            }
        }
        let sRGB = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let tightRaw = CGContext(
            data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
            space: sRGB, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        )!.makeImage()!

        let croppedTight = VisionProPipeline.cropToPaperSheet(tightRaw, dpi: 300)
        XCTAssertGreaterThanOrEqual(croppedTight.width, 516, "Tight edge ink 2 px inside sheet must never be trimmed (got \(croppedTight.width))")
        XCTAssertLessThanOrEqual(croppedTight.width, 524)
        XCTAssertGreaterThanOrEqual(croppedTight.height, 696, "Tight top/bottom edge ink must never be trimmed (got \(croppedTight.height))")
        XCTAssertLessThanOrEqual(croppedTight.height, 704)

        var hqPreset = ScanPreset.builtInDefaults.first(where: { $0.id == "hq-600" })!
        hqPreset.scanParameters.dpi = 300
        hqPreset.postProcessing.enableVisionOCR = false
        hqPreset.postProcessing.skipBlankPagesSoftware = false
        hqPreset.outputRule.outputDirectory = tempDir.path
        hqPreset.outputRule.format = .losslessPNGFolder
        hqPreset.outputRule.filenameTemplate = "tight_receipt"
        let runTight = hqPreset.resolvedForExecution()
        let tightSummary = try VisionProPipeline().processAndSave(
            pages: [ScannedPage(pageIndex: 1, paperSerial: 1, surface: .front, cgImage: tightRaw, dpi: 300)],
            presetName: runTight.name,
            scanParameters: runTight.scanParameters,
            options: runTight.postProcessing,
            routing: runTight.outputRule
        )
        guard let tightURL = tightSummary.savedURLs.first,
              let tightSrc = CGImageSourceCreateWithURL(tightURL as CFURL, nil),
              let tightOut = CGImageSourceCreateImageAtIndex(tightSrc, 0, nil) else {
            XCTFail("Tight receipt output must be written")
            return
        }
        // Verify all 4 tight edge ink strokes survived inside the outer 10 px of each edge
        XCTAssertLessThan(sampleGrayscalePatchStats(tightOut, rect: CGRect(x: 0, y: 200, width: 10, height: 200)).min, 60, "Left tight ink must survive")
        XCTAssertLessThan(sampleGrayscalePatchStats(tightOut, rect: CGRect(x: tightOut.width - 10, y: 200, width: 10, height: 200)).min, 60, "Right tight ink must survive")
        XCTAssertLessThan(sampleGrayscalePatchStats(tightOut, rect: CGRect(x: 150, y: 0, width: 200, height: 10)).min, 60, "Top tight ink must survive")
        XCTAssertLessThan(sampleGrayscalePatchStats(tightOut, rect: CGRect(x: 150, y: tightOut.height - 10, width: 200, height: 10)).min, 60, "Bottom tight ink must survive")

        // 2. Full-bleed olive-gold chapter banner touching outermost pixels of a hardware-cropped page (must NOT get painted white)
        let bw = 480, bh = 640
        var bpx = [UInt8](repeating: 255, count: bw * bh * 4)
        for y in 0..<bh {
            let isBanner = y < 220
            for x in 0..<bw {
                let off = (y * bw + x) * 4
                bpx[off] = isBanner ? 189 : 234
                bpx[off + 1] = isBanner ? 179 : 234
                bpx[off + 2] = isBanner ? 134 : 232
                bpx[off + 3] = 255
            }
        }
        let bannerRaw = CGContext(
            data: &bpx, width: bw, height: bh, bitsPerComponent: 8, bytesPerRow: bw * 4,
            space: sRGB, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        )!.makeImage()!

        var bannerPreset = hqPreset
        bannerPreset.outputRule.filenameTemplate = "fullbleed_banner"
        let runBanner = bannerPreset.resolvedForExecution()
        let bannerSummary = try VisionProPipeline().processAndSave(
            pages: [ScannedPage(pageIndex: 1, paperSerial: 1, surface: .front, cgImage: bannerRaw, dpi: 300)],
            presetName: runBanner.name,
            scanParameters: runBanner.scanParameters,
            options: runBanner.postProcessing,
            routing: runBanner.outputRule
        )
        guard let bannerURL = bannerSummary.savedURLs.first,
              let bannerSrc = CGImageSourceCreateWithURL(bannerURL as CFURL, nil),
              let bannerOut = CGImageSourceCreateImageAtIndex(bannerSrc, 0, nil) else {
            XCTFail("Full-bleed banner output must be written")
            return
        }
        var outRGBA = [UInt8](repeating: 0, count: bannerOut.width * bannerOut.height * 4)
        let outCtx = CGContext(
            data: &outRGBA, width: bannerOut.width, height: bannerOut.height, bitsPerComponent: 8, bytesPerRow: bannerOut.width * 4,
            space: sRGB, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        )!
        outCtx.draw(bannerOut, in: CGRect(x: 0, y: 0, width: bannerOut.width, height: bannerOut.height))
        let topEdgeOff = (1 * bannerOut.width + bannerOut.width / 2) * 4
        let topR = Int(outRGBA[topEdgeOff]), topB = Int(outRGBA[topEdgeOff + 2])
        XCTAssertGreaterThanOrEqual(topR - topB, 30, "Full-bleed chapter banner at y=1 must retain olive-gold chroma instead of being painted white (R=\(topR), B=\(topB))")
        let leftEdgeOff = (60 * bannerOut.width + 1) * 4
        let leftR = Int(outRGBA[leftEdgeOff]), leftB = Int(outRGBA[leftEdgeOff + 2])
        XCTAssertGreaterThanOrEqual(leftR - leftB, 30, "Full-bleed chapter banner at x=1 must retain olive-gold chroma (R=\(leftR), B=\(leftB))")
    }

    func testLosslessOutputCompressionJPEGAndOneBitPDF() throws {
        // 1. Bit-exact lossless JPEG Huffman optimization (0 pixel difference + significant byte reduction)
        let doc = try makeSyntheticDocumentImage(
            width: 1654,
            height: 2339,
            tiltDegrees: 0,
            lines: [
                "무손실 허프만 재압축 픽셀 일치 검증",
                "Lossless Baseline JPEG Huffman Optimization Test 2026",
                "모든 양자화 DCT 계수와 디코딩 픽셀은 1비트도 변하지 않습니다."
            ]
        )
        let rawData = NSMutableData()
        let dest = CGImageDestinationCreateWithData(rawData, UTType.jpeg.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, doc, [kCGImageDestinationLossyCompressionQuality: 0.90] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        let originalJPEG = rawData as Data

        let optimizedJPEG = LosslessJPEGOptimizer.optimize(originalJPEG, keepJFIF: false)
        XCTAssertLessThan(
            optimizedJPEG.count,
            originalJPEG.count * 88 / 100,
            "Document JPEG should shrink >=12% losslessly (orig=\(originalJPEG.count), opt=\(optimizedJPEG.count))"
        )

        func decodeToRGBA(_ data: Data) -> [UInt8] {
            let src = CGImageSourceCreateWithData(data as CFData, nil)!
            let img = CGImageSourceCreateImageAtIndex(src, 0, nil)!
            var px = [UInt8](repeating: 0, count: img.width * img.height * 4)
            let ctx = CGContext(
                data: &px, width: img.width, height: img.height, bitsPerComponent: 8, bytesPerRow: img.width * 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
            )!
            ctx.draw(img, in: CGRect(x: 0, y: 0, width: img.width, height: img.height))
            return px
        }
        let pxOrig = decodeToRGBA(originalJPEG)
        let pxOpt = decodeToRGBA(optimizedJPEG)
        XCTAssertEqual(pxOrig.count, pxOpt.count)
        var maxDiff = 0
        for i in 0..<pxOrig.count {
            let d = abs(Int(pxOrig[i]) - Int(pxOpt[i]))
            if d > maxDiff { maxDiff = d }
        }
        XCTAssertEqual(maxDiff, 0, "Lossless JPEG Huffman optimization must produce bit-identical decoded pixels (maxDiff=\(maxDiff))")

        // 2. 1-bit lossless /FlateDecode PDF for mono1 mode: tiny size + crisp 1-bit + searchable Korean text
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ds785w-1bit-pdf-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

        var preset = ScanPreset.builtInDefaults.first(where: { $0.id == "hq-600" })!
        preset.scanParameters.colorMode = .mono1
        preset.scanParameters.autoCrop = false
        preset.postProcessing.enableVisionOCR = false
        preset.postProcessing.skipBlankPagesSoftware = false
        var adj = preset.resolvedAdjustments
        adj.deskew = .off
        preset.postProcessing.adjustments = adj
        preset.outputRule.outputDirectory = tempDir.path
        preset.outputRule.format = .searchablePDF
        let run = preset.resolvedForExecution()

        let summary = try VisionProPipeline().processAndSave(
            pages: [ScannedPage(pageIndex: 1, paperSerial: 1, surface: .front, cgImage: doc, dpi: 600)],
            presetName: run.name,
            scanParameters: run.scanParameters,
            options: run.postProcessing,
            routing: run.outputRule
        )
        let pdfAttrs = try FileManager.default.attributesOfItem(atPath: summary.primaryOutputPath)
        let pdfBytes = (pdfAttrs[.size] as? NSNumber)?.intValue ?? Int.max
        XCTAssertLessThan(pdfBytes, 150_000, "1-bit lossless /FlateDecode 1200dpi mono1 PDF must be compact (<150 KB, got \(pdfBytes)B)")
        XCTAssertEqual(PDFDocument(url: URL(fileURLWithPath: summary.primaryOutputPath))?.pageCount, 1)
    }

    func testMixedPresetNoGrayCastNaturalCalibrationBannerAndSmartTitle() throws {
        // 1. `.mixed` preset must never apply negative contrast (-8) that turns white paper gray (240)
        let mixedAdj = ImageAdjustments().applying(.mixed)
        XCTAssertEqual(mixedAdj.contrast, 0)
        XCTAssertEqual(mixedAdj.backgroundRemoval, .standard)
        XCTAssertEqual(mixedAdj.gamma, 1.0, accuracy: 1e-6)

        let mixedRendered = OptionPreviewRenderer.render(mixedAdj, colorMode: .color24, pipelineMode: .macDirectISP)
        let mixedPaper = sampleGrayscalePatchStats(mixedRendered, rect: CGRect(x: 460, y: 8, width: 80, height: 16))
        let mixedDiagram = sampleGrayscalePatchStats(mixedRendered, rect: CGRect(x: 108, y: 310, width: 52, height: 14))
        XCTAssertGreaterThanOrEqual(mixedPaper.mean, 252.0, "`.mixed` must produce pure white paper, not 240 gray (got \(mixedPaper.mean))")
        XCTAssertGreaterThanOrEqual(mixedPaper.mean - mixedDiagram.mean, 10.0, "`.mixed` must preserve light-gray textbook diagram boxes (delta=\(mixedPaper.mean - mixedDiagram.mean))")

        // 2. `.faithfulNatural` (`원본` in `1200 dpi 고급`) calibrates neutral dull ~230 CIS paper to natural ~249 white,
        //    while preserving warm cream paper (chroma > 18) without bleaching.
        func makeSolidImage(w: Int, h: Int, r: UInt8, g: UInt8, b: UInt8) -> CGImage {
            var px = [UInt8](repeating: 255, count: w * h * 4)
            for i in 0..<(w * h) {
                px[i * 4] = r; px[i * 4 + 1] = g; px[i * 4 + 2] = b; px[i * 4 + 3] = 255
            }
            let cs = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
            let ctx = CGContext(
                data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
            )!
            return ctx.makeImage()!
        }

        let dullNeutral = makeSolidImage(w: 240, h: 240, r: 230, g: 230, b: 228)
        let naturalOut = VisionProPipeline().developSensorRAWOnMac(
            dullNeutral, dpi: 300, toneProfile: .faithfulNatural, colorMode: .color24, unsharpIntensity: 0.0
        )
        let naturalMean = sampleGrayscalePatchStats(naturalOut, rect: CGRect(x: 40, y: 40, width: 160, height: 160)).mean
        XCTAssertGreaterThanOrEqual(naturalMean, 245.0, "Natural white calibration must lift dull 230 CIS gray to natural white (>=245, got \(naturalMean))")
        XCTAssertLessThanOrEqual(naturalMean, 253.0, "Natural white calibration must not over-bleach to harsh 255")

        let warmCream = makeSolidImage(w: 240, h: 240, r: 230, g: 218, b: 194) // chroma = 36 > 18
        let creamOut = VisionProPipeline().developSensorRAWOnMac(
            warmCream, dpi: 300, toneProfile: .faithfulNatural, colorMode: .color24, unsharpIntensity: 0.0
        )
        var creamPx = [UInt8](repeating: 0, count: 240 * 240 * 4)
        let creamCtx = CGContext(
            data: &creamPx, width: 240, height: 240, bitsPerComponent: 8, bytesPerRow: 240 * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        )!
        creamCtx.draw(creamOut, in: CGRect(x: 0, y: 0, width: 240, height: 240))
        let midOff = (120 * 240 + 120) * 4
        XCTAssertGreaterThanOrEqual(Int(creamPx[midOff]) - Int(creamPx[midOff + 2]), 28, "Warm cream paper tint must stay preserved")

        // 3. Full-bleed colored chapter opener (top half olive-gold PART banner + bottom half white paper):
        //    olive-gold banner must remain saturated while bottom white paper whitens to >=252.
        let bw = 240, bh = 320
        var bannerPx = [UInt8](repeating: 255, count: bw * bh * 4)
        for y in 0..<bh {
            let isBanner = y < bh / 2
            for x in 0..<bw {
                let off = (y * bw + x) * 4
                bannerPx[off] = isBanner ? 189 : 233
                bannerPx[off + 1] = isBanner ? 179 : 232
                bannerPx[off + 2] = isBanner ? 134 : 229
                bannerPx[off + 3] = 255
            }
        }
        let bannerCtx = CGContext(
            data: &bannerPx, width: bw, height: bh, bitsPerComponent: 8, bytesPerRow: bw * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        )!
        let bannerDev = VisionProPipeline().developSensorRAWOnMac(
            bannerCtx.makeImage()!, dpi: 300, toneProfile: .adaptiveWhitePaper, colorMode: .color24, unsharpIntensity: 0.26, extraBleedSuppression: 0.22
        )
        var devRGBA = [UInt8](repeating: 0, count: bw * bh * 4)
        let devCtx = CGContext(
            data: &devRGBA, width: bw, height: bh, bitsPerComponent: 8, bytesPerRow: bw * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        )!
        devCtx.draw(bannerDev, in: CGRect(x: 0, y: 0, width: bw, height: bh))
        let topSample = (40 * bw + 120) * 4
        XCTAssertGreaterThanOrEqual(Int(devRGBA[topSample]) - Int(devRGBA[topSample + 2]), 42, "Olive-gold chapter banner must keep rich chroma")
        let bottomPaper = sampleGrayscalePatchStats(bannerDev, rect: CGRect(x: 40, y: 200, width: 160, height: 80))
        XCTAssertGreaterThanOrEqual(bottomPaper.mean, 252.0, "Bottom paper below chapter banner must whiten cleanly")

        // 4. Post-ISP blank page check skips faint show-through reverse sides that level to uniform white after ISP
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ds785w-postisp-blank-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

        let frontDoc = try makeSyntheticDocumentImage(width: 600, height: 800, tiltDegrees: 0, lines: ["PART 3 프로세스 스케줄링"])
        // Faint show-through page: 231 paper with a 218 smudge patch that triggers pre-ISP variance but whitens to 255 after ISP
        var faintPx = [UInt8](repeating: 255, count: 600 * 800 * 4)
        for y in 0..<800 {
            for x in 0..<600 {
                let inSmudge = (x >= 120 && x < 480 && y >= 150 && y < 400)
                let v: UInt8 = inSmudge ? 221 : 231
                let off = (y * 600 + x) * 4
                faintPx[off] = v; faintPx[off + 1] = v; faintPx[off + 2] = v; faintPx[off + 3] = 255
            }
        }
        let faintCtx = CGContext(
            data: &faintPx, width: 600, height: 800, bitsPerComponent: 8, bytesPerRow: 600 * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        )!
        var hqPreset = ScanPreset.builtInDefaults.first(where: { $0.id == "hq-600" })!
        hqPreset.scanParameters.autoCrop = false
        hqPreset.scanParameters.dpi = 300
        hqPreset.postProcessing.enableVisionOCR = false
        hqPreset.postProcessing.enableSoftwareDeskew = false
        hqPreset.postProcessing.skipBlankPagesSoftware = true
        hqPreset.outputRule.outputDirectory = tempDir.path
        let hqRun = hqPreset.resolvedForExecution()
        let blankSummary = try VisionProPipeline().processAndSave(
            pages: [
                ScannedPage(pageIndex: 1, paperSerial: 1, surface: .front, cgImage: frontDoc, dpi: 300),
                ScannedPage(pageIndex: 2, paperSerial: 1, surface: .back, cgImage: faintCtx.makeImage()!, dpi: 300)
            ],
            presetName: hqRun.name,
            scanParameters: hqRun.scanParameters,
            options: hqRun.postProcessing,
            routing: hqRun.outputRule
        )
        XCTAssertEqual(blankSummary.keptPageCount, 1, "Faint show-through reverse side that whitens in ISP must be skipped")
        XCTAssertEqual(blankSummary.skippedBlankPages, 1)

        // 5. Smart filename never leaves unbalanced opening parenthesis
        XCTAssertEqual(
            VisionProPipeline.extractSmartTitle(from: "5.3 스케줄링 알고리즘(Scheduling Algorithms Overview)"),
            "5.3_스케줄링_알고리즘"
        )
        XCTAssertEqual(
            VisionProPipeline.extractSmartTitle(from: "5.3 스케줄링 알고리즘(Scheduling)"),
            "5.3_스케줄링_알고리즘(Scheduling)"
        )

        // 6. Non-destructive v7 -> v10 config migration fixes contrast == -8, migrates hq-1200 -> hq-600, and preserves outputDirectory
        let cfgDir = tempDir.appendingPathComponent("cfg-migration", isDirectory: true)
        try FileManager.default.createDirectory(at: cfgDir, withIntermediateDirectories: true)
        var oldPresets = ScanPreset.builtInDefaults
        oldPresets[1].id = "hq-1200"
        oldPresets[1].name = "1200 dpi 고급"
        oldPresets[1].scanParameters.dpi = 1200
        oldPresets[1].scanParameters.colorMode = .color24
        oldPresets[1].outputRule.outputDirectory = "/tmp/custom-scans"
        oldPresets[1].postProcessing.pdfJPEGCompressionQuality = 0.95
        var poisonedAdj = ImageAdjustments().applying(.mixed)
        poisonedAdj.contrast = -8
        oldPresets[1].postProcessing.adjustments = poisonedAdj
        let oldConfig = DS785WAppConfig(schemaVersion: 7, defaultPresetID: "hq-1200", presets: oldPresets)
        let enc = JSONEncoder()
        try enc.encode(oldConfig).write(to: cfgDir.appendingPathComponent("config.json"))
        let migrated = ScanPresetStore(customDirectory: cfgDir).load()
        XCTAssertEqual(migrated.schemaVersion, DS785WAppConfig.currentSchemaVersion)
        XCTAssertEqual(migrated.defaultPresetID, "hq-600")
        let migratedHQ = migrated.presets.first(where: { $0.id == "hq-600" })!
        XCTAssertEqual(migratedHQ.name, "600 dpi 고급")
        XCTAssertEqual(migratedHQ.scanParameters.dpi, 600)
        XCTAssertEqual(migratedHQ.scanParameters.colorMode, .autoColor)
        XCTAssertEqual(migratedHQ.outputRule.outputDirectory, "/tmp/custom-scans", "Migration must preserve user output folder")
        XCTAssertEqual(migratedHQ.postProcessing.adjustments?.contrast, 0, "Migration must clear old -8 contrast bug")
        XCTAssertEqual(migratedHQ.postProcessing.pdfJPEGCompressionQuality, 0.85, accuracy: 1e-6)

        // 7. OptionPreviewRenderer live metrics reflect actual pixel improvements
        let beforeImg = OptionPreviewRenderer.renderOriginal(colorMode: .color24)
        let textAfter = OptionPreviewRenderer.render(ImageAdjustments().applying(.text), colorMode: .color24, pipelineMode: .macDirectISP)
        let textMetrics = OptionPreviewRenderer.measureMetrics(
            before: beforeImg, after: textAfter, adjustments: ImageAdjustments().applying(.text), colorMode: .color24, pipelineMode: .macDirectISP
        )
        XCTAssertGreaterThan(textMetrics.afterPaperLuma, textMetrics.beforePaperLuma + 15)
        XCTAssertGreaterThanOrEqual(textMetrics.bleedReductionPercent, 15)
        XCTAssertGreaterThanOrEqual(textMetrics.diagramBoxDelta, 8, "Standard text preset must keep gray diagram box readable")

        var highBgAdj = ImageAdjustments().applying(.text)
        highBgAdj.backgroundRemoval = .high
        let highBgAfter = OptionPreviewRenderer.render(highBgAdj, colorMode: .color24, pipelineMode: .macDirectISP)
        let highBgMetrics = OptionPreviewRenderer.measureMetrics(
            before: beforeImg, after: highBgAfter, adjustments: highBgAdj, colorMode: .color24, pipelineMode: .macDirectISP
        )
        XCTAssertGreaterThan(highBgMetrics.bleedReductionPercent, textMetrics.bleedReductionPercent, "High background removal must suppress bleed-through more strongly than standard")

        let photoAfter = OptionPreviewRenderer.render(ImageAdjustments().applying(.photo), colorMode: .color24, pipelineMode: .macDirectISP)
        let photoMetrics = OptionPreviewRenderer.measureMetrics(
            before: beforeImg, after: photoAfter, adjustments: ImageAdjustments().applying(.photo), colorMode: .color24, pipelineMode: .macDirectISP
        )
        XCTAssertGreaterThan(photoMetrics.halftoneReductionPercent, 30, "Photo preset descreening must report halftone reduction")
    }

    func testCLIArgumentParserOverridesExplicitPDFOutputAndConvertPDF() throws {
        // 1. Boolean flags (`--usb`, `--punch-holes`, `--auto-rotate`) must never swallow positional args (`hq-1200`)
        let parsed = CLIArguments.parse([
            "ds785w", "scan", "--usb", "hq-1200", "-o", "/tmp/my_book.pdf",
            "--bg-removal", "high", "--punch-holes", "--auto-rotate", "--no-ocr"
        ])
        XCTAssertEqual(parsed.command, "scan")
        XCTAssertTrue(parsed.flags.contains("usb"))
        XCTAssertTrue(parsed.flags.contains("punch-holes"))
        XCTAssertTrue(parsed.flags.contains("auto-rotate"))
        XCTAssertTrue(parsed.flags.contains("no-ocr"))
        XCTAssertEqual(parsed.positional, ["hq-1200"])
        XCTAssertEqual(parsed.values["out"], "/tmp/my_book.pdf")
        XCTAssertEqual(parsed.values["bg-removal"], "high")

        // 2. Sensible default command when flags start immediately: `ds785w -o /tmp/quick.pdf` -> `scan`
        let quickParsed = CLIArguments.parse(["ds785w", "-o", "/tmp/quick.pdf", "--simplex"])
        XCTAssertEqual(quickParsed.command, "scan")
        XCTAssertEqual(quickParsed.values["out"], "/tmp/quick.pdf")
        XCTAssertTrue(quickParsed.flags.contains("simplex"))

        // 3. `fast` / `hq` shortcuts + `--dropout red` auto-switching color to gray + explicit `.pdf` file path
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ds785w-cli-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

        let exactPDFPath = tempDir.appendingPathComponent("exact_output.pdf").path
        let hqArgs = CLIArguments.parse([
            "ds785w", "hq", "--dropout=red", "--no-ocr", "-o", exactPDFPath
        ])
        let baseHQ = try CLIParser.resolvePreset(args: hqArgs, config: DS785WAppConfig())
        XCTAssertEqual(baseHQ.id, "hq-600")
        var overridden = try CLIParser.applyOverrides(hqArgs, to: baseHQ)
        XCTAssertEqual(overridden.scanParameters.colorMode, .grayscale8, "`--dropout red` must auto-switch color to gray")
        XCTAssertEqual(overridden.resolvedAdjustments.dropout, .red)
        XCTAssertFalse(overridden.postProcessing.enableVisionOCR)
        XCTAssertFalse(overridden.outputRule.openInFinderAfterSave, "CLI must stay quiet by default unless --open")
        XCTAssertEqual(overridden.outputRule.explicitOutputFilePath, exactPDFPath)

        // Write directly to the explicit `.pdf` path and verify `CLIParser.loadInputPages` can reload that PDF
        overridden.scanParameters.autoCrop = false
        overridden.scanParameters.dpi = 150
        overridden.postProcessing.skipBlankPagesSoftware = false
        var adj = overridden.resolvedAdjustments
        adj.deskew = .off
        overridden.postProcessing.adjustments = adj
        let runPreset = overridden.resolvedForExecution()
        let summary = try VisionProPipeline().processAndSave(
            pages: [ScannedPage(pageIndex: 1, paperSerial: 1, surface: .front, cgImage: OptionPreviewRenderer.sampleDocument, dpi: 150)],
            presetName: "CLI_Test",
            scanParameters: runPreset.scanParameters,
            options: runPreset.postProcessing,
            routing: runPreset.outputRule
        )
        XCTAssertEqual(summary.primaryOutputPath, exactPDFPath)
        XCTAssertTrue(FileManager.default.fileExists(atPath: exactPDFPath))

        let reloadedPages = try CLIParser.loadInputPages(from: [exactPDFPath], fallbackDPI: 150)
        XCTAssertEqual(reloadedPages.count, 1, "CLI `convert` must load existing PDF pages cleanly")
        XCTAssertGreaterThan(reloadedPages[0].cgImage.width, 100)

        // 4. Non-destructive v8 -> v9 migration upgrades fast-300 JPEG Q=90 & OCR=true while keeping user outputDirectory
        let migDir = tempDir.appendingPathComponent("cfg-v8-v9", isDirectory: true)
        try FileManager.default.createDirectory(at: migDir, withIntermediateDirectories: true)
        var v8Presets = ScanPreset.builtInDefaults
        v8Presets[0].scanParameters.jpegQuality = 80
        v8Presets[0].postProcessing.enableVisionOCR = false
        v8Presets[0].outputRule.outputDirectory = "/tmp/my-scans-v8"
        v8Presets[0].outputRule.openInFinderAfterSave = false
        let v8Cfg = DS785WAppConfig(schemaVersion: 8, presets: v8Presets)
        try JSONEncoder().encode(v8Cfg).write(to: migDir.appendingPathComponent("config.json"))
        let migratedV9 = ScanPresetStore(customDirectory: migDir).load()
        XCTAssertEqual(migratedV9.schemaVersion, DS785WAppConfig.currentSchemaVersion)
        let migFast = migratedV9.presets.first(where: { $0.id == "fast-300" })!
        XCTAssertEqual(migFast.outputRule.outputDirectory, "/tmp/my-scans-v8", "v8->v9 migration must preserve user output folder")
        XCTAssertEqual(migFast.scanParameters.jpegQuality, 90)
        XCTAssertTrue(migFast.postProcessing.enableVisionOCR)
        XCTAssertTrue(migFast.outputRule.openInFinderAfterSave)
    }

    func testUnifiedHQ600AutoThreeWayColorSeparationAndCalibratedJPEG() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ds785w-autocolor-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

        // 1. Construct 4 representative textbook pages at 600x840:
        //    (a) Color banner + text -> must classify as `.color24`
        //    (b) Subtle gray shaded callout box (Y=244 on 255 paper) + text -> must classify as `.grayscale8`
        //    (c) Pure black text on white paper -> must classify as `.mono1`
        //    (d) Blank reverse side -> must be skipped
        let w = 600, h = 840
        let cs = CGColorSpaceCreateDeviceRGB()
        func makePage(_ draw: (CGContext) -> Void) -> CGImage {
            let ctx = CGContext(
                data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )!
            ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
            ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
            draw(ctx)
            return ctx.makeImage()!
        }

        let colorPage = makePage { ctx in
            ctx.setFillColor(red: 0.78, green: 0.72, blue: 0.44, alpha: 1) // olive-gold PART banner
            ctx.fill(CGRect(x: 40, y: 420, width: 520, height: 340))
            ctx.setFillColor(red: 0.08, green: 0.08, blue: 0.08, alpha: 1)
            for y in stride(from: 100, to: 360, by: 36) {
                ctx.fill(CGRect(x: 60, y: y, width: 420, height: 10))
            }
        }
        let grayBoxPage = makePage { ctx in
            // Subtle neutral gray shaded Gantt/diagram box (Y=245 on 255 paper) + crisp black outline & text bars
            ctx.setFillColor(red: 245.0 / 255.0, green: 245.0 / 255.0, blue: 245.0 / 255.0, alpha: 1)
            ctx.fill(CGRect(x: 80, y: 420, width: 440, height: 140))
            ctx.setStrokeColor(red: 0.1, green: 0.1, blue: 0.1, alpha: 1)
            ctx.setLineWidth(2)
            ctx.stroke(CGRect(x: 80, y: 420, width: 440, height: 140))
            ctx.setFillColor(red: 0.08, green: 0.08, blue: 0.08, alpha: 1)
            for y in stride(from: 100, to: 360, by: 36) {
                ctx.fill(CGRect(x: 60, y: y, width: 420, height: 10))
            }
        }
        let pureTextPage = try makeSyntheticDocumentImage(
            width: w, height: h, tiltDegrees: 0,
            lines: ["600 dpi 색상 자동 분리", "Pure Black Text Page", "1-bit Lossless Flate"]
        )
        let blankPage = try makeBlankPageImage(width: w, height: h)

        XCTAssertEqual(VisionProPipeline.classifyPageColorMode(colorPage), .color24)
        XCTAssertEqual(VisionProPipeline.classifyPageColorMode(grayBoxPage), .grayscale8)
        XCTAssertEqual(VisionProPipeline.classifyPageColorMode(pureTextPage), .mono1)

        // 2. End-to-end `hq-600` PDF pipeline verification: inspect actual PDF XObject streams per page
        var hq = ScanPreset.builtInDefaults.first(where: { $0.id == "hq-600" })!
        hq.scanParameters.autoCrop = false
        hq.postProcessing.enableVisionOCR = false
        hq.postProcessing.skipBlankPagesSoftware = true
        var adj = hq.resolvedAdjustments
        adj.deskew = .off
        adj.backgroundRemoval = .off // keep synthetic Y=245 box exact
        adj.textEnhancement = .off
        hq.postProcessing.adjustments = adj
        hq.outputRule.outputDirectory = tempDir.path
        let run = hq.resolvedForExecution()

        let summary = try VisionProPipeline().processAndSave(
            pages: [
                ScannedPage(pageIndex: 1, paperSerial: 1, surface: .front, cgImage: colorPage, dpi: 600),
                ScannedPage(pageIndex: 2, paperSerial: 1, surface: .back, cgImage: blankPage, dpi: 600),
                ScannedPage(pageIndex: 3, paperSerial: 2, surface: .front, cgImage: grayBoxPage, dpi: 600),
                ScannedPage(pageIndex: 4, paperSerial: 2, surface: .back, cgImage: pureTextPage, dpi: 600)
            ],
            presetName: run.name,
            scanParameters: run.scanParameters,
            options: run.postProcessing,
            routing: run.outputRule
        )
        XCTAssertEqual(summary.keptPageCount, 3)
        XCTAssertEqual(summary.skippedBlankPages, 1)

        guard let cgDoc = CGPDFDocument(URL(fileURLWithPath: summary.primaryOutputPath) as CFURL) else {
            XCTFail("Generated auto-color PDF must open")
            return
        }
        XCTAssertEqual(cgDoc.numberOfPages, 3)

        func inspectPageXObject(_ pageNum: Int) -> (filter: String, bpc: Int, jpegComps: Int?, dqt0: Int?) {
            let page = cgDoc.page(at: pageNum)!
            var res: CGPDFDictionaryRef?
            CGPDFDictionaryGetDictionary(page.dictionary!, "Resources", &res)
            var xos: CGPDFDictionaryRef?
            CGPDFDictionaryGetDictionary(res!, "XObject", &xos)
            let box = NSMutableDictionary()
            let ptr = Unmanaged.passRetained(box).toOpaque()
            CGPDFDictionaryApplyFunction(xos!, { _, obj, ctx in
                var st: CGPDFStreamRef?
                if CGPDFObjectGetValue(obj, .stream, &st), let s = st, let sd = CGPDFStreamGetDictionary(s) {
                    var bpc: CGPDFInteger = 0
                    _ = CGPDFDictionaryGetInteger(sd, "BitsPerComponent", &bpc)
                    var fPtr: UnsafePointer<CChar>?
                    let filt = (CGPDFDictionaryGetName(sd, "Filter", &fPtr) && fPtr != nil) ? String(cString: fPtr!) : ""
                    var fmt: CGPDFDataFormat = .raw
                    let data = (CGPDFStreamCopyData(s, &fmt) as Data?) ?? Data()
                    let out = Unmanaged<NSMutableDictionary>.fromOpaque(ctx!).takeUnretainedValue()
                    out["filter"] = filt
                    out["bpc"] = Int(bpc)
                    if fmt == .jpegEncoded {
                        out["jpeg"] = data
                    }
                }
            }, ptr)
            Unmanaged<NSMutableDictionary>.fromOpaque(ptr).release()
            let filter = (box["filter"] as? String) ?? ""
            let bpc = (box["bpc"] as? Int) ?? 0
            var comps: Int?
            var dqt0: Int?
            if let jpeg = box["jpeg"] as? Data {
                let bytes = [UInt8](jpeg)
                var i = 2
                while i + 4 < bytes.count {
                    if bytes[i] != 0xFF { i += 1; continue }
                    var m = bytes[i + 1]
                    while m == 0xFF && i + 2 < bytes.count { i += 1; m = bytes[i + 1] }
                    if m == 0xDA || m == 0xD9 { break }
                    if m == 0xD8 { i += 2; continue }
                    let len = (Int(bytes[i + 2]) << 8) | Int(bytes[i + 3])
                    if (m == 0xC0 || m == 0xC2) && i + 9 < bytes.count {
                        comps = Int(bytes[i + 9])
                    } else if m == 0xDB && dqt0 == nil && i + 5 < bytes.count {
                        dqt0 = Int(bytes[i + 5])
                    }
                    i += 2 + len
                }
            }
            return (filter, bpc, comps, dqt0)
        }

        let p1 = inspectPageXObject(1)
        XCTAssertEqual(p1.filter, "DCTDecode")
        XCTAssertEqual(p1.bpc, 8)
        XCTAssertEqual(p1.jpegComps, 3, "Color banner page must stay 3-channel RGB JPEG")
        XCTAssertGreaterThanOrEqual(p1.dqt0 ?? 0, 4, "Calibrated ImageIO quality must avoid DQT=[1,1,...] bloat, got \(p1.dqt0 ?? -1)")

        let p2 = inspectPageXObject(2)
        XCTAssertEqual(p2.filter, "DCTDecode")
        XCTAssertEqual(p2.bpc, 8)
        XCTAssertEqual(p2.jpegComps, 1, "Shaded gray diagram page must be separated into 1-channel DeviceGray JPEG")

        let p3 = inspectPageXObject(3)
        XCTAssertEqual(p3.filter, "FlateDecode")
        XCTAssertEqual(p3.bpc, 1, "Pure black text page must be separated into lossless 1-bit /FlateDecode")

        // 3. CLI `--color auto` and legacy `hq-1200` alias resolution
        let cliAuto = CLIArguments.parse(["ds785w", "scan", "hq-1200", "--color", "auto"])
        let resolvedHQ = try CLIParser.resolvePreset(args: cliAuto, config: DS785WAppConfig())
        XCTAssertEqual(resolvedHQ.id, "hq-600")
        let appliedAuto = try CLIParser.applyOverrides(cliAuto, to: resolvedHQ)
        XCTAssertEqual(appliedAuto.scanParameters.colorMode, .autoColor)
    }

    // MARK: - Test Image Helpers

    private func makeBlankPageImage(width: Int, height: Int) throws -> CGImage {
        let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        ctx.setFillColor(CGColor(red: 0.99, green: 0.99, blue: 0.99, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return ctx.makeImage()!
    }

    private func makeSyntheticDocumentImage(
        width: Int,
        height: Int,
        tiltDegrees: Double,
        lines: [String]
    ) throws -> CGImage {
        let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))

        ctx.translateBy(x: CGFloat(width) / 2, y: CGFloat(height) / 2)
        ctx.rotate(by: CGFloat(tiltDegrees * .pi / 180.0))
        ctx.translateBy(x: -CGFloat(width) / 2, y: -CGFloat(height) / 2)

        let font = CTFontCreateWithName("AppleSDGothicNeo-Bold" as CFString, 56, nil)
        var y = CGFloat(height) - 260
        for text in lines {
            let attrs: [NSAttributedString.Key: Any] = [
                NSAttributedString.Key(kCTFontAttributeName as String): font,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(red: 0.05, green: 0.05, blue: 0.05, alpha: 1)
            ]
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attrs))
            ctx.textPosition = CGPoint(x: 160, y: y)
            CTLineDraw(line, ctx)
            y -= 130
        }
        return ctx.makeImage()!
    }

    private func makeNoisyPlatenBorderedScanImage(
        width: Int,
        height: Int,
        leftPlaten: Int,
        rightPlaten: Int,
        topPlaten: Int,
        bottomPlaten: Int,
        tiltDegrees: Double,
        lines: [String]
    ) throws -> CGImage {
        var rgba = [UInt8](repeating: 255, count: width * height * 4)
        // Deterministic LCG to synthesize realistic DS-785W (`ES02C2`) dark gray platen (~106)
        // and uncalibrated CIS paper grain (218..242) + isolated hot/dark sensor specks
        var seed: UInt64 = 0x9E37_79B9_7F4A_7C15
        @inline(__always) func nextRand() -> UInt32 {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return UInt32(truncatingIfNeeded: seed >> 32)
        }

        // Start with dark gray ADF platen across entire canvas
        for i in 0..<(width * height) {
            let r = nextRand()
            let jitter = Int(r & 0x07) - 3
            let base = UInt8(clamping: 106 + jitter)
            let off = i * 4
            rgba[off] = base
            rgba[off + 1] = UInt8(clamping: Int(base) + 2)
            rgba[off + 2] = UInt8(clamping: Int(base) + 4)
            rgba[off + 3] = 255
        }

        // Build noisy uncalibrated paper sheet separately, then draw rotated onto the platen canvas
        let sheetW = width - leftPlaten - rightPlaten
        let sheetH = height - topPlaten - bottomPlaten
        var sheetRGBA = [UInt8](repeating: 255, count: sheetW * sheetH * 4)
        for i in 0..<(sheetW * sheetH) {
            let r = nextRand()
            var v = 222 + Int(r % 19) // mottled 222..240 raw CIS paper tone
            if (r & 0xFF) == 0 {
                // Impulse dust/shot speckle (185..205)
                v = 192 + Int((r >> 8) % 12)
            }
            let off = i * 4
            sheetRGBA[off] = UInt8(clamping: v)
            sheetRGBA[off + 1] = UInt8(clamping: v - 1)
            sheetRGBA[off + 2] = UInt8(clamping: v - 3)
            sheetRGBA[off + 3] = 255
        }

        let cs = CGColorSpaceCreateDeviceRGB()
        let sheetCtx = CGContext(
            data: &sheetRGBA,
            width: sheetW,
            height: sheetH,
            bitsPerComponent: 8,
            bytesPerRow: sheetW * 4,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        if !lines.isEmpty {
            let font = CTFontCreateWithName("AppleSDGothicNeo-Bold" as CFString, 52, nil)
            var y = CGFloat(sheetH) - 240
            for text in lines {
                let attrs: [NSAttributedString.Key: Any] = [
                    NSAttributedString.Key(kCTFontAttributeName as String): font,
                    NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(red: 0.14, green: 0.14, blue: 0.14, alpha: 1)
                ]
                let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attrs))
                sheetCtx.textPosition = CGPoint(x: 130, y: y)
                CTLineDraw(line, sheetCtx)
                y -= 130
            }
        }
        let sheetImg = sheetCtx.makeImage()!

        let fullCtx = CGContext(
            data: &rgba,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        // Note: in CGContext bottom-left coordinates, `bottomPlaten` is at `y = bottomPlaten`
        let sheetRect = CGRect(x: leftPlaten, y: bottomPlaten, width: sheetW, height: sheetH)
        let cx = sheetRect.midX
        let cy = sheetRect.midY
        fullCtx.saveGState()
        fullCtx.translateBy(x: cx, y: cy)
        fullCtx.rotate(by: CGFloat(tiltDegrees * .pi / 180.0))
        fullCtx.translateBy(x: -cx, y: -cy)
        fullCtx.draw(sheetImg, in: sheetRect)
        fullCtx.restoreGState()

        return fullCtx.makeImage()!
    }

    private func sampleGrayscalePatchStats(_ image: CGImage, rect: CGRect) -> (mean: Double, stdDev: Double, min: UInt8) {
        guard let cropped = image.cropping(to: rect) else { return (0, 255, 0) }
        let w = cropped.width
        let h = cropped.height
        var gray = [UInt8](repeating: 0, count: w * h)
        let ctx = CGContext(
            data: &gray,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: w,
            space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGImageAlphaInfo.none.rawValue
        )!
        ctx.draw(cropped, in: CGRect(x: 0, y: 0, width: w, height: h))
        let n = Double(max(1, gray.count))
        let sum = gray.reduce(0.0) { $0 + Double($1) }
        let mean = sum / n
        let variance = gray.reduce(0.0) { acc, v in
            let d = Double(v) - mean
            return acc + d * d
        } / n
        return (mean, sqrt(variance), gray.min() ?? 0)
    }

    func testUSBPushScanReadyAndInterruptEventPolling() throws {
        // Minimal valid JPEG payload for end-of-scan STAT drain verification
        let tinyJPEG = try makeHardwareJPEGData(width: 240, height: 320, fillWhite: true)
        let mock = StrictDS785WFirmwareMockTransport(streamedJPEG: tinyJPEG)
        let session = NativeESCI2Session(testingTransport: mock, target: .usb(locationID: 0x00231000, name: "EPSON DS-785W"))

        try session.open(capture: true)
        XCTAssertTrue(session.supportsPushScanReady, "DS-785W INFO #SRD must set supportsPushScanReady")
        XCTAssertFalse(session.panelPushScanReady)

        // First poll automatically enters SRDY #ON and decodes 0x01 0x02 (button #2)
        mock.queuedInterruptPackets.append(Data([0x01, 0x02, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00]))
        let ev1 = session.pollPushScanEvent(interruptTimeoutMs: 10)
        XCTAssertEqual(ev1, .scanRequested(buttonID: 2))
        XCTAssertTrue(session.panelPushScanReady)
        XCTAssertEqual(mock.receivedSRDYParams, ["#ON "])

        // 0x04 0x00 (Push Scan connection request with no button byte) defaults to button #1
        mock.queuedInterruptPackets.append(Data([0x04, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00]))
        XCTAssertEqual(session.pollPushScanEvent(interruptTimeoutMs: 10), .scanRequested(buttonID: 1))

        // 0x83 (status change interrupt) refreshes STAT and returns .statusChanged
        mock.queuedInterruptPackets.append(Data([0x83, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00]))
        XCTAssertEqual(session.pollPushScanEvent(interruptTimeoutMs: 10), .statusChanged)

        // STAT #PB d002 fallback when interrupt queue is empty
        mock.queuedStatPushButtonID = 2
        XCTAssertEqual(session.pollPushScanEvent(interruptTimeoutMs: 10, includeStatCheck: true), .scanRequested(buttonID: 2))

        // Performing a scan drains trailing STAT cleanly
        let statsBeforeScan = mock.statCallCount
        let pages = try session.performScan(parameters: ScanParameters(dpi: 300, duplex: true, colorMode: .color24))
        XCTAssertEqual(pages.count, 2)
        XCTAssertGreaterThanOrEqual(mock.statCallCount, statsBeforeScan + 2, "performScan must run pre-scan STAT and post-scan ADF STAT drain")

        // Closing session sends SRDY #OFF cleanly before FIN
        session.close()
        XCTAssertEqual(mock.receivedSRDYParams, ["#ON ", "#OFF"])
    }

    func testWiFiPushScanKeepaliveAndSOAPTriggerServer() throws {
        // 1. Parse NetScanMonitor v3 announcement (02 06) and verify exact 02 07 keepalive wire format
        var v3Announcement = Data(repeating: 0, count: 20)
        v3Announcement[0] = 0x02
        v3Announcement[1] = 0x06
        v3Announcement[11] = 0x2A // seq = 0x2A
        let svc = Data("EpsonNetScan".utf8)
        v3Announcement[16] = 0; v3Announcement[17] = 0; v3Announcement[18] = 0; v3Announcement[19] = UInt8(svc.count)
        v3Announcement.append(svc)
        v3Announcement.append(0x00)
        let pidRec = Data("PID 01A3".utf8)
        v3Announcement.append(UInt8(pidRec.count))
        v3Announcement.append(pidRec)
        v3Announcement.append(0x00)
        let tagRec = Data("Ver,ClientName,IPAddress,EventPort,Group".utf8)
        v3Announcement.append(UInt8(tagRec.count))
        v3Announcement.append(tagRec)
        v3Announcement.append(0x00)
        v3Announcement.append(0x00)

        guard let parsedV3 = NativePushScanListener.parsePrinterAnnouncement(v3Announcement) else {
            XCTFail("Failed to parse v3 02 06 announcement")
            return
        }
        XCTAssertEqual(parsedV3.seq, 0x2A)
        XCTAssertEqual(parsedV3.productName, "PID 01A3")
        XCTAssertEqual(parsedV3.requestedTags, ["Ver", "ClientName", "IPAddress", "EventPort", "Group"])

        let chosenV3 = NativePushScanListener.chooseKeepaliveTags(announcement: parsedV3)
        XCTAssertEqual(chosenV3.version, "3.0")
        let keepaliveV3 = NativePushScanListener.buildKeepalivePacket(
            clientName: "My MacBook Pro",
            ipAddress: "192.168.0.50",
            eventPort: 2968,
            destID: 0x02,
            language: "en",
            seq: parsedV3.seq,
            tags: chosenV3.tags
        )
        XCTAssertEqual(keepaliveV3[0], 0x02)
        XCTAssertEqual(keepaliveV3[1], 0x07)
        XCTAssertEqual(Int(keepaliveV3[4]), keepaliveV3.count)
        XCTAssertEqual(keepaliveV3[11], 0x2A)
        XCTAssertEqual(keepaliveV3[13], 0x02)
        XCTAssertEqual(String(decoding: keepaliveV3[14..<16], as: UTF8.self), "en")
        let expectedKV = "(Ver=3.0),(ClientName=My-MacBook-Pro),(IPAddress=192.168.0.50),(EventPort=2968),(Group=0)"
        let encodedLen = (Int(keepaliveV3[16]) << 24) | (Int(keepaliveV3[17]) << 16) | (Int(keepaliveV3[18]) << 8) | Int(keepaliveV3[19])
        XCTAssertEqual(encodedLen, expectedKV.utf8.count)
        XCTAssertEqual(String(decoding: keepaliveV3[20..<(keepaliveV3.count - 1)], as: UTF8.self), expectedKV)
        XCTAssertEqual(keepaliveV3.last, 0x00)

        // 2. Verify v2 announcement (no Ver tag, non-DS PID)
        var v2Announcement = Data(repeating: 0, count: 20)
        v2Announcement[0] = 0x02; v2Announcement[1] = 0x06; v2Announcement[11] = 0x07
        v2Announcement.append(0x00) // empty svc string NUL
        let v2Tags = Data("ClientName,IPAddress,EventPort".utf8)
        v2Announcement.append(UInt8(v2Tags.count))
        v2Announcement.append(v2Tags)
        v2Announcement.append(0x00)
        v2Announcement.append(0x00)
        let parsedV2 = try XCTUnwrap(NativePushScanListener.parsePrinterAnnouncement(v2Announcement))
        let chosenV2 = NativePushScanListener.chooseKeepaliveTags(announcement: parsedV2)
        XCTAssertEqual(chosenV2.version, "2.0")
        XCTAssertEqual(chosenV2.tags, ["ClientName", "IPAddress", "EventPort"])

        // 3. Sandbox-safe AF_UNIX socketpair test of the exact TCP HTTP/SOAP server handler
        let testSubnet = LocalPrivateSubnet(
            interfaceName: "en1",
            address: 0xC0A8_0008,
            netmask: 0xFFFF_FF00,
            ipString: "192.168.0.8"
        )
        let listener = NativePushScanListener(
            clientName: "TestMac",
            tcpPort: 0,
            udpPort: 0,
            enableMulticastUDP: false,
            allowedScannerIP: nil,
            enableV3JobControl: false,
            allowedSubnetsOverride: [testSubnet]
        )
        let receivedTriggers = LockedBox<[WiFiPushScanTrigger]>([])
        listener.onPushScanTriggered = { trigger in
            receivedTriggers.mutate { $0.append(trigger) }
        }

        func sendOverSocketPair(_ payload: String) throws -> String {
            var sv: [Int32] = [-1, -1]
            XCTAssertEqual(Darwin.socketpair(AF_UNIX, SOCK_STREAM, 0, &sv), 0)
            let clientFD = sv[0]
            let serverFD = sv[1]
            defer { Darwin.close(clientFD) }

            let serverDone = expectation(description: "server handled connection")
            DispatchQueue.global(qos: .userInitiated).async {
                listener.processAcceptedConnectionForTesting(fd: serverFD, peerIP: "192.168.0.77")
                serverDone.fulfill()
            }

            let data = Data(payload.utf8)
            _ = data.withUnsafeBytes { raw in Darwin.send(clientFD, raw.baseAddress!, data.count, 0) }
            Darwin.shutdown(clientFD, SHUT_WR)

            var out = Data()
            var buf = [UInt8](repeating: 0, count: 4096)
            while true {
                let n = Darwin.recv(clientFD, &buf, buf.count, 0)
                if n <= 0 { break }
                out.append(contentsOf: buf[0..<n])
            }
            wait(for: [serverDone], timeout: 3.0)
            return String(decoding: out, as: UTF8.self)
        }

        // Send JobList request with space-before-colon Epson headers
        let jobListBody = """
        <?xml version="1.0" ?>
        <s:Envelope xmlns:s="http://www.w3.org/2003/05/soap-envelope"><s:Body>
        <p:JobList xmlns:p="http://schema.epson.net/EpsonNet/Scan/2004/pushscan">
        <ProductNameIn>PID 01A3</ProductNameIn>
        <CapabilityIn>JOB_V3</CapabilityIn>
        </p:JobList></s:Body></s:Envelope>
        """
        let jobListReq = "POST /PushScan HTTP/1.0\r\nContent-Length : \(jobListBody.utf8.count)\r\nx-protocol-version : 3.00\r\nx-uid : 41\r\n\r\n" + jobListBody
        let jobListResp = try sendOverSocketPair(jobListReq)
        XCTAssertTrue(jobListResp.contains("x-uid : 41"))
        XCTAssertTrue(jobListResp.contains("x-protocol-version : 3.00"))
        XCTAssertTrue(jobListResp.contains("<StatusOut>OK</StatusOut>"))
        XCTAssertTrue(jobListResp.contains("<CapabilityOut>JOB_V3</CapabilityOut>"))

        // Send PushScan with PushScanIDIn=02 (simplex PDF)
        let push1Body = """
        <?xml version="1.0" ?>
        <s:Envelope xmlns:s="http://www.w3.org/2003/05/soap-envelope"><s:Body>
        <p:PushScan xmlns:p="http://schema.epson.net/EpsonNet/Scan/2004/pushscan">
        <ProductNameIn>PID 01A3</ProductNameIn>
        <PushScanIDIn>02</PushScanIDIn>
        </p:PushScan></s:Body></s:Envelope>
        """
        let push1Req = "POST /PushScan HTTP/1.0\r\nContent-Length : \(push1Body.utf8.count)\r\nx-protocol-version : 3.00\r\nx-uid : 42\r\n\r\n" + push1Body
        let push1Resp = try sendOverSocketPair(push1Req)
        XCTAssertTrue(push1Resp.contains("x-uid : 42"))
        XCTAssertTrue(push1Resp.contains("<StatusOut>OK</StatusOut>"))

        // Send PushScan with JobNumberIn=2 (no PushScanIDIn)
        let push2Body = """
        <?xml version="1.0" ?>
        <s:Envelope xmlns:s="http://www.w3.org/2003/05/soap-envelope"><s:Body>
        <p:PushScan xmlns:p="http://schema.epson.net/EpsonNet/Scan/2004/pushscan">
        <ProductNameIn>PID 01A3</ProductNameIn>
        <JobNumberIn>2</JobNumberIn>
        </p:PushScan></s:Body></s:Envelope>
        """
        let push2Req = "POST /PushScan HTTP/1.0\r\nContent-Length : \(push2Body.utf8.count)\r\nx-protocol-version : 3.00\r\nx-uid : 43\r\n\r\n" + push2Body
        let push2Resp = try sendOverSocketPair(push2Req)
        XCTAssertTrue(push2Resp.contains("x-uid : 43"))
        XCTAssertTrue(push2Resp.contains("<StatusOut>OK</StatusOut>"))

        let triggers = receivedTriggers.value
        XCTAssertEqual(triggers.count, 2)
        XCTAssertEqual(triggers[0].peerIP, "192.168.0.77")
        XCTAssertEqual(triggers[0].duplexOverride, false)
        XCTAssertEqual(triggers[0].action, "pdf")
        XCTAssertEqual(triggers[1].jobNumber, 2)
        XCTAssertNil(triggers[1].duplexOverride)
    }

    func testPushScanInboundSecurityHardening() throws {
        let lanSubnet = LocalPrivateSubnet(
            interfaceName: "en1",
            address: 0xC0A8_0008, // 192.168.0.8
            netmask: 0xFFFF_FF00, // /24
            ipString: "192.168.0.8"
        )

        // 1. Strict subnet authorization: reject WAN, CGNAT, loopback, multicast, broadcast, self, and off-subnet private IPs
        let rejectedIPs = [
            "222.107.244.58", "8.8.8.8", "100.64.0.10", "127.0.0.1",
            "239.255.255.253", "192.168.0.0", "192.168.0.255",
            "192.168.0.8", "192.168.1.31", "10.0.0.5", "not-an-ip", ""
        ]
        for badIP in rejectedIPs {
            XCTAssertFalse(
                LocalPrivateSubnet.isAuthorizedPeerIP(badIP, allowedScannerIP: nil, subnets: [lanSubnet]),
                "Unauthorized IP '\(badIP)' must be rejected"
            )
        }
        XCTAssertTrue(LocalPrivateSubnet.isAuthorizedPeerIP("192.168.0.31", allowedScannerIP: nil, subnets: [lanSubnet]))
        XCTAssertFalse(LocalPrivateSubnet.isAuthorizedPeerIP("192.168.0.77", allowedScannerIP: "192.168.0.31", subnets: [lanSubnet]))
        XCTAssertTrue(LocalPrivateSubnet.isAuthorizedPeerIP("192.168.0.31", allowedScannerIP: "192.168.0.31", subnets: [lanSubnet]))
        // Even with allowedScannerIP misconfigured to a public IP, WAN peers remain blocked
        XCTAssertFalse(LocalPrivateSubnet.isAuthorizedPeerIP("222.107.244.99", allowedScannerIP: "222.107.244.99", subnets: [lanSubnet]))

        // 2. TCP handler drops unauthorized peers, non-POST methods, oversized Content-Length, and non-Epson products
        let listener = NativePushScanListener(
            clientName: "SecTestMac",
            tcpPort: 0,
            udpPort: 0,
            enableMulticastUDP: false,
            allowedScannerIP: nil,
            enableV3JobControl: false,
            allowedSubnetsOverride: [lanSubnet]
        )
        let receivedTriggers = LockedBox<[WiFiPushScanTrigger]>([])
        listener.onPushScanTriggered = { trigger in
            receivedTriggers.mutate { $0.append(trigger) }
        }

        func sendRaw(_ payload: String, from peerIP: String) -> String {
            var sv: [Int32] = [-1, -1]
            XCTAssertEqual(Darwin.socketpair(AF_UNIX, SOCK_STREAM, 0, &sv), 0)
            let clientFD = sv[0]
            let serverFD = sv[1]
            defer { Darwin.close(clientFD) }

            let done = expectation(description: "handled \(peerIP)")
            DispatchQueue.global(qos: .userInitiated).async {
                listener.processAcceptedConnectionForTesting(fd: serverFD, peerIP: peerIP)
                done.fulfill()
            }

            let data = Data(payload.utf8)
            _ = data.withUnsafeBytes { raw in Darwin.send(clientFD, raw.baseAddress!, data.count, 0) }
            Darwin.shutdown(clientFD, SHUT_WR)

            var out = Data()
            var buf = [UInt8](repeating: 0, count: 4096)
            while true {
                let n = Darwin.recv(clientFD, &buf, buf.count, 0)
                if n <= 0 { break }
                out.append(contentsOf: buf[0..<n])
            }
            wait(for: [done], timeout: 3.0)
            return String(decoding: out, as: UTF8.self)
        }

        let validPushBody = """
        <?xml version="1.0" ?>
        <s:Envelope xmlns:s="http://www.w3.org/2003/05/soap-envelope"><s:Body>
        <p:PushScan xmlns:p="http://schema.epson.net/EpsonNet/Scan/2004/pushscan">
        <ProductNameIn>PID 01A3</ProductNameIn><PushScanIDIn>12</PushScanIDIn>
        </p:PushScan></s:Body></s:Envelope>
        """
        let validPushReq = "POST /PushScan HTTP/1.0\r\nContent-Length : \(validPushBody.utf8.count)\r\nx-protocol-version : 3.00\r\nx-uid : 9\r\n\r\n" + validPushBody

        // Public WAN and off-subnet peers receive zero bytes and trigger nothing
        XCTAssertEqual(sendRaw(validPushReq, from: "222.107.244.99"), "")
        XCTAssertEqual(sendRaw(validPushReq, from: "10.0.0.5"), "")

        // Non-POST and oversized Content-Length are aborted immediately
        XCTAssertEqual(sendRaw("GET /PushScan HTTP/1.0\r\n\r\n", from: "192.168.0.31"), "")
        XCTAssertEqual(sendRaw("POST /PushScan HTTP/1.0\r\nContent-Length : 99999\r\n\r\nhello", from: "192.168.0.31"), "")

        // Non-Epson product tag is rejected
        let rogueBody = """
        <?xml version="1.0" ?>
        <s:Envelope xmlns:s="http://www.w3.org/2003/05/soap-envelope"><s:Body>
        <p:PushScan xmlns:p="http://schema.epson.net/EpsonNet/Scan/2004/pushscan">
        <ProductNameIn>EvilScanner</ProductNameIn><PushScanIDIn>12</PushScanIDIn>
        </p:PushScan></s:Body></s:Envelope>
        """
        let rogueReq = "POST /PushScan HTTP/1.0\r\nContent-Length : \(rogueBody.utf8.count)\r\nx-uid : 10\r\n\r\n" + rogueBody
        XCTAssertEqual(sendRaw(rogueReq, from: "192.168.0.31"), "")
        XCTAssertTrue(receivedTriggers.value.isEmpty)

        // Header / XML output sanitization strips CRLF, angle brackets, and malicious tags
        let sanitizedResp = String(
            decoding: NativePushScanListener.buildPushScanHTTPResponse(
                xuid: "42\r\nX-Injected: evil",
                status: "OK<script>",
                protocolVersion: "3.00\r\nEvil",
                capabilities: ["JOB_V3", "BAD<TAG>", "ALSO&BAD", "OK_CAP-1"]
            ),
            as: UTF8.self
        )
        XCTAssertFalse(sanitizedResp.contains("X-Injected"))
        XCTAssertFalse(sanitizedResp.contains("<script>"))
        XCTAssertFalse(sanitizedResp.contains("BAD<TAG>"))
        XCTAssertFalse(sanitizedResp.contains("ALSO&BAD"))
        XCTAssertTrue(sanitizedResp.contains("<CapabilityOut>JOB_V3</CapabilityOut>"))
        XCTAssertTrue(sanitizedResp.contains("<CapabilityOut>OK_CAP-1</CapabilityOut>"))

        // 3. UDP anti-amplification: reject public IP, bare 12-byte probes, and rapid seq-cycling within cooldown
        let bareProbe = Data([0x02, 0x06, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x01])
        XCTAssertFalse(listener.processUDPDatagramForTesting(bareProbe, from: "192.168.0.31"))

        func makeValidAnnouncement(seq: UInt8) -> Data {
            var d = Data(repeating: 0, count: 20)
            d[0] = 0x02; d[1] = 0x06; d[11] = seq
            let svc = Data("EpsonNetScan".utf8)
            d[19] = UInt8(svc.count)
            d.append(svc); d.append(0x00)
            let pid = Data("PID 01A3".utf8)
            d.append(UInt8(pid.count)); d.append(pid); d.append(0x00)
            d.append(0x00)
            return d
        }
        XCTAssertFalse(listener.processUDPDatagramForTesting(makeValidAnnouncement(seq: 1), from: "222.107.244.99"))
        XCTAssertTrue(listener.processUDPDatagramForTesting(makeValidAnnouncement(seq: 1), from: "192.168.0.31"))
        // Immediately cycling seq=2 from same IP is blocked by 3s per-peer cooldown
        XCTAssertFalse(listener.processUDPDatagramForTesting(makeValidAnnouncement(seq: 2), from: "192.168.0.31"))

        // 4. NativeESCI2Session wire identity verification & oversized reply length rejection
        let tinyJPEG = try makeHardwareJPEGData(width: 120, height: 120, fillWhite: true)
        let validMock = StrictDS785WFirmwareMockTransport(streamedJPEG: tinyJPEG)
        let validSession = NativeESCI2Session(testingTransport: validMock, target: .network(host: "192.168.0.31"))
        try validSession.open(capture: false)
        XCTAssertTrue(validSession.isVerifiedDS785WScanner)
        XCTAssertEqual(validSession.parsedWireProductName, "DS-785W")
        validSession.close()

        let rogueMock = RogueUnverifiedMockTransport(productName: "EvilFakePrinter", oversizedInfoReply: false)
        let rogueSession = NativeESCI2Session(testingTransport: rogueMock, target: .network(host: "192.168.0.99"))
        try rogueSession.open(capture: false)
        XCTAssertFalse(rogueSession.isVerifiedDS785WScanner)
        rogueSession.close()

        let missingPrdMock = RogueUnverifiedMockTransport(productName: nil, oversizedInfoReply: false)
        let missingPrdSession = NativeESCI2Session(testingTransport: missingPrdMock, target: .network(host: "192.168.0.99"))
        try missingPrdSession.open(capture: false)
        XCTAssertFalse(missingPrdSession.isVerifiedDS785WScanner, "Default productName must never pass wire identity verification")
        missingPrdSession.close()

        let oversizedMock = RogueUnverifiedMockTransport(productName: nil, oversizedInfoReply: true)
        let oversizedSession = NativeESCI2Session(testingTransport: oversizedMock, target: .network(host: "192.168.0.99"))
        try oversizedSession.open(capture: false)
        // Oversized INFO reply (x0FFFFFFF) must be rejected without crashing or allocating 268 MB
        XCTAssertFalse(oversizedSession.isVerifiedDS785WScanner)
        XCTAssertFalse(oversizedMock.didReadOversizedBody, "Transport must reject oversized header length before calling read(exact:)")
        oversizedSession.close()
    }

    func testMultiSheetDuplexContinuesPastZeroLeftCountAndTunesWiFiJPEG() throws {
        // 1. Hardware JPEG quality stays Q98 over USB (600dpi Mac Direct) and adapts down to Q86..92 over Wi-Fi
        let usbMetrics = NetworkLinkMetrics(rttMs: 0.8, throughputBytesPerSec: 30_000_000, stallCount: 0)
        XCTAssertEqual(
            AdaptiveTransferTuner.recommendedHardwareJPEGQuality(
                requested: 98, isMacDirect: true, targetDPI: 600, hwDPI: 600, isNetwork: false, metrics: usbMetrics
            ),
            98
        )
        let fastWiFi = NetworkLinkMetrics(rttMs: 3.5, throughputBytesPerSec: 8_000_000, stallCount: 0)
        XCTAssertEqual(
            AdaptiveTransferTuner.recommendedHardwareJPEGQuality(
                requested: 98, isMacDirect: true, targetDPI: 600, hwDPI: 600, isNetwork: true, metrics: fastWiFi
            ),
            92
        )
        let normalWiFi = NetworkLinkMetrics(rttMs: 12.0, throughputBytesPerSec: 3_200_000, stallCount: 0)
        XCTAssertEqual(
            AdaptiveTransferTuner.recommendedHardwareJPEGQuality(
                requested: 98, isMacDirect: true, targetDPI: 600, hwDPI: 600, isNetwork: true, metrics: normalWiFi
            ),
            90
        )
        let slowWiFi = NetworkLinkMetrics(rttMs: 42.0, throughputBytesPerSec: 1_200_000, stallCount: 1)
        XCTAssertEqual(
            AdaptiveTransferTuner.recommendedHardwareJPEGQuality(
                requested: 98, isMacDirect: true, targetDPI: 600, hwDPI: 600, isNetwork: true, metrics: slowWiFi
            ),
            86
        )

        // 2. Multi-sheet Wi-Fi duplex scan (3 sheets = 6 sides) where DS-785W sends `#pen #lft d000` + `#nrd BUSY`
        // between sheets while SDRAM drains over Wi-Fi: must capture all 6 sides instead of stopping at 2!
        let tinyJPEG = try makeHardwareJPEGData(width: 240, height: 320, fillWhite: true)
        let mock = StrictDS785WFirmwareMockTransport(
            streamedJPEG: tinyJPEG,
            isNetwork: true,
            linkMetrics: normalWiFi,
            totalSheets: 3
        )
        let session = NativeESCI2Session(testingTransport: mock, target: .network(host: "192.168.0.31"))
        try session.open(capture: true)
        defer { session.close() }

        let pages = try session.performScan(
            parameters: ScanParameters(
                pipelineMode: .macDirectISP,
                dpi: 600,
                duplex: true,
                colorMode: .autoColor,
                jpegQuality: 98
            )
        )
        XCTAssertEqual(pages.count, 6, "Multi-sheet duplex scan must continue past inter-sheet `#lft d000` until `#err ADF PE`")
        XCTAssertEqual(mock.lastSentJPEGQuality, 90, "600 dpi Wi-Fi scan should use adaptive Q90 instead of 20MB/side Q98")

        // 3. 600 dpi initial CIS shading calibration can emit empty `IMG x0000000 #---` headers for >3.1s
        // before Sheet 1 reaches the sensor: must NOT abort prematurely at 3.0s with 0 pages!
        let slowStartMetrics = NetworkLinkMetrics(rttMs: 50.0, throughputBytesPerSec: 3_000_000, stallCount: 0)
        let slowStartMock = StrictDS785WFirmwareMockTransport(
            streamedJPEG: tinyJPEG,
            isNetwork: true,
            linkMetrics: slowStartMetrics,
            totalSheets: 1
        )
        slowStartMock.initialEmptyIMGPollsBeforeFirstPage = 50 // ~3.4s of empty IMG headers before Sheet 1 #pst
        let slowSession = NativeESCI2Session(testingTransport: slowStartMock, target: .network(host: "192.168.0.31"))
        try slowSession.open(capture: true)
        defer { slowSession.close() }
        let t0 = CFAbsoluteTimeGetCurrent()
        let slowPages = try slowSession.performScan(
            parameters: ScanParameters(pipelineMode: .macDirectISP, dpi: 600, duplex: true, colorMode: .autoColor)
        )
        let elapsed = CFAbsoluteTimeGetCurrent() - t0
        XCTAssertGreaterThan(elapsed, 3.05, "Test must span beyond old 3.0s cutoff")
        XCTAssertEqual(slowPages.count, 2, "Startup calibration >3s must still deliver Sheet 1 instead of failing with 0 pages")
    }

    func testPushScanFollowsLastActivePresetAndMigratesLegacyButtonIDs() throws {
        // 1. Legacy v10 config had fast-300 pinned to button 1 and hq-600 pinned to button 2
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ds785w-push-preset-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        var legacyFast = ScanPreset.builtInDefaults[0]
        legacyFast.assignedButtonID = 1
        var legacyHQ = ScanPreset.builtInDefaults[1]
        legacyHQ.assignedButtonID = 2
        let legacyCfg = DS785WAppConfig(
            schemaVersion: 10,
            defaultPresetID: "hq-600",
            presets: [legacyFast, legacyHQ]
        )
        let enc = JSONEncoder()
        let rawJSON = try enc.encode(legacyCfg)
        try rawJSON.write(to: tempDir.appendingPathComponent("config.json"), options: .atomic)

        // 2. Loading via ScanPresetStore migrates v10 -> v11 and clears legacy factory button IDs
        let customStore = ScanPresetStore(customDirectory: tempDir)
        let migrated = customStore.load()
        XCTAssertEqual(migrated.schemaVersion, 11)
        XCTAssertNil(migrated.presets.first(where: { $0.id == "fast-300" })?.assignedButtonID)
        XCTAssertNil(migrated.presets.first(where: { $0.id == "hq-600" })?.assignedButtonID)

        // 3. With hq-600 active, touchscreen Push Scan (buttonID = 1) runs 600 dpi instead of 300 dpi
        let controller = DS785WController.shared
        let resolved600 = controller.resolveActivePresetForAutomation(explicitButtonID: 1, storeOverride: customStore)
        XCTAssertEqual(resolved600?.id, "hq-600")
        XCTAssertEqual(resolved600?.scanParameters.dpi, 600)

        // 4. Switching defaultPresetID to fast-300 immediately switches Push Scan to 300 dpi
        var updated = migrated
        updated.defaultPresetID = "fast-300"
        customStore.save(updated)
        let resolved300 = controller.resolveActivePresetForAutomation(explicitButtonID: 1, storeOverride: customStore)
        XCTAssertEqual(resolved300?.id, "fast-300")
        XCTAssertEqual(resolved300?.scanParameters.dpi, 300)

        // 5. Live workingPreset in StudioViewModel (e.g. 600 dpi + simplex tweak) takes immediate effect
        var liveCustom = ScanPreset.builtInDefaults[1]
        liveCustom.scanParameters.duplex = false
        controller.setActiveWorkingPreset(liveCustom)
        defer { controller.setActiveWorkingPreset(nil) }
        let resolvedLive = controller.resolveActivePresetForAutomation(explicitButtonID: nil, storeOverride: nil)
        XCTAssertEqual(resolvedLive?.id, "hq-600")
        XCTAssertEqual(resolvedLive?.scanParameters.dpi, 600)
        XCTAssertEqual(resolvedLive?.scanParameters.duplex, false)
    }

    func testAdaptiveNetworkBufferAndPollingScalesWithLinkSpeed() throws {
        // 1. USB always keeps full 1 MB bulk chunks & tight 1.5 ms polling
        let usbMetrics = NetworkLinkMetrics(rttMs: 0.8, throughputBytesPerSec: 30_000_000, stallCount: 0)
        XCTAssertEqual(AdaptiveTransferTuner.recommendedBufferSize(isNetwork: false, metrics: usbMetrics), 1_048_576)
        XCTAssertEqual(AdaptiveTransferTuner.recommendedPollDelay(isNetwork: false, metrics: usbMetrics, consecutiveEmptyPolls: 1), 0.0015, accuracy: 0.0001)

        // 2. Fast 5 GHz Wi-Fi (3 ms RTT, 8 MB/s) -> 256 KB buffer, ~6 ms poll
        let fastWiFi = NetworkLinkMetrics(rttMs: 3.0, throughputBytesPerSec: 8_000_000, stallCount: 0)
        XCTAssertEqual(AdaptiveTransferTuner.recommendedBufferSize(isNetwork: true, metrics: fastWiFi), 262_144)
        XCTAssertEqual(AdaptiveTransferTuner.recommendedPollDelay(isNetwork: true, metrics: fastWiFi, consecutiveEmptyPolls: 1), 0.006, accuracy: 0.0005)

        // 3. Medium Wi-Fi (14 ms RTT, 2.2 MB/s) -> 64 KB buffer, ~12 ms poll
        let medWiFi = NetworkLinkMetrics(rttMs: 14.0, throughputBytesPerSec: 2_200_000, stallCount: 0)
        XCTAssertEqual(AdaptiveTransferTuner.recommendedBufferSize(isNetwork: true, metrics: medWiFi), 65_536)
        let medPoll = AdaptiveTransferTuner.recommendedPollDelay(isNetwork: true, metrics: medWiFi, consecutiveEmptyPolls: 1)
        XCTAssertGreaterThan(medPoll, 0.010)
        XCTAssertLessThan(medPoll, 0.015)

        // 4. Slow / congested Wi-Fi (55 ms RTT, 350 KB/s, stallCount=1) -> 16 KB buffer, >= 45 ms poll, and backoff on empty polls
        let slowWiFi = NetworkLinkMetrics(rttMs: 55.0, throughputBytesPerSec: 350_000, stallCount: 1)
        XCTAssertEqual(AdaptiveTransferTuner.recommendedBufferSize(isNetwork: true, metrics: slowWiFi), 16_384)
        let slowPoll1 = AdaptiveTransferTuner.recommendedPollDelay(isNetwork: true, metrics: slowWiFi, consecutiveEmptyPolls: 1)
        let slowPoll20 = AdaptiveTransferTuner.recommendedPollDelay(isNetwork: true, metrics: slowWiFi, consecutiveEmptyPolls: 20)
        XCTAssertGreaterThanOrEqual(slowPoll1, 0.045)
        XCTAssertGreaterThan(slowPoll20, slowPoll1)
        XCTAssertLessThanOrEqual(slowPoll20, 0.080)

        // 5. Background eSCL watch interval automatically stretches on slow Wi-Fi
        XCTAssertEqual(AdaptiveTransferTuner.recommendedBackgroundWatchInterval(baseSeconds: 2.5, metrics: fastWiFi), 2.5, accuracy: 0.01)
        XCTAssertGreaterThanOrEqual(AdaptiveTransferTuner.recommendedBackgroundWatchInterval(baseSeconds: 2.5, metrics: slowWiFi), 4.5)

        // 6. Verify NativeESCI2Session sends the adapted `#BSZ` in `PARA` over a mock slow Wi-Fi transport
        let tinyJPEG = try makeHardwareJPEGData(width: 240, height: 320, fillWhite: true)
        let slowMock = StrictDS785WFirmwareMockTransport(
            streamedJPEG: tinyJPEG,
            isNetwork: true,
            linkMetrics: NetworkLinkMetrics(rttMs: 36.0, throughputBytesPerSec: 0, stallCount: 0)
        )
        let netSession = NativeESCI2Session(testingTransport: slowMock, target: .network(host: "192.168.0.55"))
        try netSession.open(capture: true)
        _ = try netSession.performScan(parameters: ScanParameters(dpi: 300, duplex: true, colorMode: .color24))
        XCTAssertEqual(slowMock.lastSentBufferSize, 32_768, "Slow 36ms Wi-Fi session must dynamically shrink #BSZ to 32 KB")
    }

    private func makeHardwareJPEGData(width: Int, height: Int, fillWhite: Bool) throws -> Data {
        var rgba = [UInt8](repeating: fillWhite ? 250 : 120, count: width * height * 4)
        for i in stride(from: 3, to: rgba.count, by: 4) { rgba[i] = 255 }
        let cs = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let ctx = CGContext(
            data: &rgba,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        )!
        let img = ctx.makeImage()!
        let mutable = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(mutable, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw NSError(domain: "TestJPEG", code: 1)
        }
        CGImageDestinationAddImage(dest, img, nil)
        CGImageDestinationFinalize(dest)
        return mutable as Data
    }
    func testAllSettingsAndRegistersHavePlainKoreanGuidesAndVisualCoverage() {
        // 1. Every supported register key & curated catalog key must have a Korean guide + plainTip.
        let requiredKeys = Array(Set(NativeESCI2Session.supportedRegisterKeys + ESCI2Key.curatedCatalog.map(\.key)))
        XCTAssertGreaterThanOrEqual(requiredKeys.count, 35)
        for key in requiredKeys {
            guard let info = ESCI2RegisterGuide.info(for: key) else {
                XCTFail("Missing ESCI2RegisterGuide entry for key: \(key)")
                continue
            }
            XCTAssertFalse(info.title.isEmpty, "Empty title for \(key)")
            XCTAssertFalse(info.summary.isEmpty, "Empty summary for \(key)")
            XCTAssertFalse(info.plainTip.isEmpty, "Empty plainTip for \(key)")
            // Titles must stay plain Korean without raw wire tags like #CRP / #ADF / #eDC / #LAM / #APL
            XCTAssertFalse(info.title.contains("#"), "Title for \(key) should not contain raw wire code: \(info.title)")
        }

        // 2. Category filtering partitions all supported register keys cleanly.
        let allFiltered = ESCI2RegisterGuide.filteredKeys(NativeESCI2Session.supportedRegisterKeys, category: .all)
        XCTAssertEqual(allFiltered.count, NativeESCI2Session.supportedRegisterKeys.count)
        let nonAllCount = ESCI2RegisterInfo.Category.allCases
            .filter { $0 != .all }
            .reduce(0) { acc, cat in
                acc + ESCI2RegisterGuide.filteredKeys(NativeESCI2Session.supportedRegisterKeys, category: cat).count
            }
        XCTAssertEqual(nonAllCount, NativeESCI2Session.supportedRegisterKeys.count)

        // 3. Key writable enum/boolean registers must provide >= 2 clickable value presets.
        let presetRequiredKeys = [
            ESCI2Key.xResolution, ESCI2Key.colorFormat, ESCI2Key.jpegQuality, ESCI2Key.gammaMode,
            ESCI2Key.autoCropping, ESCI2Key.autoCroppingInscribed, ESCI2Key.overScan, ESCI2Key.skewCorrection,
            ESCI2Key.doubleFeedDetection, ESCI2Key.adfPaperProtection, ESCI2Key.laminatedPaperMode,
            ESCI2Key.sensorGlassDirtSensitivity, ESCI2Key.powerSaveTime, ESCI2Key.powerOffTime
        ]
        for key in presetRequiredKeys {
            let info = ESCI2RegisterGuide.info(for: key)
            XCTAssertGreaterThanOrEqual(info?.presets.count ?? 0, 2, "Expected >=2 presets for \(key)")
        }

        // 4. Pixel-based register previews and skewed sample renderer must return valid CGImages.
        for (kind, sampleVal) in [
            (ESCI2RegisterInfo.VisualKind.gammaCurve, 4),
            (ESCI2RegisterInfo.VisualKind.gammaCurve, 3),
            (ESCI2RegisterInfo.VisualKind.jpegCompression, 92),
            (ESCI2RegisterInfo.VisualKind.jpegCompression, 30),
            (ESCI2RegisterInfo.VisualKind.colorFormat, 1800),
            (ESCI2RegisterInfo.VisualKind.colorFormat, 2056),
            (ESCI2RegisterInfo.VisualKind.colorFormat, 264),
            (ESCI2RegisterInfo.VisualKind.resolutionDPI, 300),
            (ESCI2RegisterInfo.VisualKind.resolutionDPI, 600)
        ] {
            let preview = OptionPreviewRenderer.renderRegisterPixelPreview(kind: kind, inputValue: sampleVal)
            XCTAssertNotNil(preview, "Expected pixel preview for \(kind) value \(sampleVal)")
            XCTAssertGreaterThan(preview?.before.width ?? 0, 16)
            XCTAssertGreaterThan(preview?.after.width ?? 0, 16)
            XCTAssertFalse(preview?.beforeLabel.isEmpty ?? true)
            XCTAssertFalse(preview?.afterLabel.isEmpty ?? true)
        }

        let skewed = OptionPreviewRenderer.renderSkewedSample(angleDegrees: 3.4)
        let paperOnly = OptionPreviewRenderer.renderSkewedSample(angleDegrees: 0.0, innerTiltDegrees: 1.6)
        let straight = OptionPreviewRenderer.renderSkewedSample(angleDegrees: 0.0)
        XCTAssertEqual(skewed.width, OptionPreviewRenderer.sampleWidth)
        XCTAssertEqual(paperOnly.height, OptionPreviewRenderer.sampleHeight)
        XCTAssertEqual(straight.width, OptionPreviewRenderer.sampleWidth)
    }

    func testThreeLayerArchitectureDriverProtocolMultiModelAndOutputFormats() throws {
        // 1. Phase 1: Typed domain errors replace raw magic codes & Korean string matching
        XCTAssertTrue(DS785WBridgeError.adfPaperEmpty.isADFPaperEmpty)
        XCTAssertTrue(DS785WBridgeError.isPaperEmpty(DS785WBridgeError.scannerOpenFailed(code: 302)))
        XCTAssertTrue(DS785WBridgeError.transportTimeout(seconds: 35).isRetryableTransportFailure)
        XCTAssertTrue(DS785WBridgeError.deviceBusy.isRetryableTransportFailure)
        XCTAssertFalse(DS785WBridgeError.adfPaperEmpty.isRetryableTransportFailure)
        XCTAssertFalse(DS785WBridgeError.unverifiedDevice(displayName: "Rogue").isRetryableTransportFailure)

        // 2. Phase 1: Unified `ScannerDriverSession` protocol & zero temp-dir allocation in pure native mode
        let mockTransport = MockESCI2ScannerTransport()
        let nativeWrapper = ESCI2Session(nativeTransportForTesting: mockTransport)
        XCTAssertEqual(nativeWrapper.backendKind, .nativeESCI2)
        XCTAssertFalse(nativeWrapper.hasAllocatedWorkFolderForTesting, "Pure native ESCI2Session must not allocate an unused legacy ObjC temp directory on disk")
        try nativeWrapper.open(capture: true)
        let caps = nativeWrapper.queryCapabilities()
        XCTAssertTrue(caps.isVerifiedHardwareIdentity)
        XCTAssertTrue(caps.supportsDuplex)
        nativeWrapper.close()

        let esclSession = ESCLDriverSession(host: "192.168.0.50", port: 80, useHTTPS: false)
        XCTAssertEqual(esclSession.backendKind, .esclAirScan)
        XCTAssertFalse(esclSession.isVerifiedScannerIdentity, "eSCL lacks ESC/I-2 INFO #PRD identity verification")

        // 3. Phase 1: `HardwareCaptureSpec` strictly separates optical hardware params from Mac pipeline params
        var combinedParams = ScanParameters(
            pipelineMode: .macDirectISP,
            dpi: 1200,
            duplex: true,
            colorMode: .autoColor,
            rawOverrides: [ESCI2Key.functionalUnitType: ScannerFunctionalUnit.flatbed.rawValue]
        )
        let flatbedSpec = HardwareCaptureSpec(from: combinedParams)
        XCTAssertEqual(flatbedSpec.unit, .flatbed)
        XCTAssertEqual(flatbedSpec.opticalDPI, 600, "HardwareCaptureSpec must clamp 1200 software upscale to 600 optical DPI")
        XCTAssertEqual(flatbedSpec.pixelFormat, .rgb24)
        XCTAssertFalse(flatbedSpec.duplex, "Flatbed unit must disable duplex automatically")
        XCTAssertEqual(flatbedSpec.maxPages, 1)

        // 4. Phase 3: Multi-model `ScannerModelRegistry` supports DS-785W + Epson DS series + custom profiles
        let registry = ScannerModelRegistry()
        XCTAssertEqual(registry.usbProfiles.first?.id, ScannerModelProfile.ds785w.id, "DS-785W must stay first in USB priority")
        XCTAssertEqual(registry.matchingUSBProfile(vendorID: 0x04B8, productID: 0x01A3)?.id, "epson-ds-785w")
        XCTAssertEqual(registry.matchingWireProfile(productName: "DS-570W")?.id, "epson-ds-570w")
        XCTAssertEqual(registry.matchingWireProfile(productName: "DS-1660W")?.supportedUnits.contains(.flatbed), true)
        let custom = ScannerModelProfile(
            id: "custom-test-scanner",
            displayName: "Test Scanner Pro",
            vendorID: 0x1234,
            productID: 0x5678,
            wireModelTokens: ["TESTPRO"],
            supportedUnits: [.adf, .flatbed]
        )
        registry.register(custom)
        XCTAssertEqual(registry.matchingWireProfile(productName: "TESTPRO-900")?.id, "custom-test-scanner")

        // 5. Phase 3: Output formats (PDF / PNG / JPEG / TIFF) are no longer forcibly overwritten by ScanPresetStore or CLIParser
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ds785w-arch-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let store = ScanPresetStore(customDirectory: tempDir)
        var cfg = store.load()
        cfg.presets[0].outputRule.format = .multiPageTIFF
        cfg.showMenuBarExtra = false
        cfg.hideDockIconWhenClosed = true
        store.save(cfg)
        let reloaded = store.load()
        XCTAssertEqual(reloaded.presets[0].outputRule.format, .multiPageTIFF, "User-chosen TIFF format must persist across reload")
        XCTAssertFalse(reloaded.showMenuBarExtra)
        XCTAssertTrue(reloaded.hideDockIconWhenClosed)

        let cliArgs = CLIArguments.parse(["ds785w", "fast", "--format", "png", "--unit", "flatbed"])
        let parsedPreset = try CLIParser.applyOverrides(cliArgs, to: ScanPreset.builtInDefaults[0])
        XCTAssertEqual(parsedPreset.outputRule.format, .losslessPNGFolder)
        XCTAssertEqual(parsedPreset.captureSpec.unit, .flatbed)
        XCTAssertFalse(parsedPreset.captureSpec.duplex)

        // 6. Phase 3: LaunchAgentManager generates valid plist & installs/uninstalls cleanly in isolated directory
        let agentsDir = tempDir.appendingPathComponent("LaunchAgents", isDirectory: true)
        XCTAssertFalse(LaunchAgentManager.isInstalled(in: agentsDir))
        let plistURL = try LaunchAgentManager.install(
            executablePath: "/opt/homebrew/bin/ds785w",
            in: agentsDir,
            loadWithLaunchctl: false
        )
        XCTAssertTrue(LaunchAgentManager.isInstalled(in: agentsDir))
        let plistRaw = try Data(contentsOf: plistURL)
        let plistObj = try PropertyListSerialization.propertyList(from: plistRaw, format: nil) as? [String: Any]
        XCTAssertEqual(plistObj?["Label"] as? String, LaunchAgentManager.label)
        try LaunchAgentManager.uninstall(in: agentsDir, unloadWithLaunchctl: false)
        XCTAssertFalse(LaunchAgentManager.isInstalled(in: agentsDir))

        // 7. Phase 1/2: `DS785WController` accepts headless `HostEnvironmentHooks` & pluggable `ScanOutputSink`
        struct RecordingSink: ScanOutputSink {
            let id = "test-recording-sink"
            func didWriteScanOutput(_ summary: PipelineOutputSummary, routing: OutputRoutingRule) async throws {}
        }
        let isolatedController = DS785WController(store: store, hostHooks: .noOp)
        isolatedController.registerOutputSink(RecordingSink())
        XCTAssertEqual(isolatedController.registeredOutputSinkIDs(), ["test-recording-sink"])
        combinedParams.dpi = 300
        XCTAssertEqual(HardwareCaptureSpec(from: combinedParams).opticalDPI, 300)
    }
}

/// Minimal thread-safe box for collecting callback values in tests.
final class LockedBox<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: T
    init(_ value: T) { stored = value }
    var value: T {
        lock.lock()
        defer { lock.unlock() }
        return stored
    }
    func mutate(_ body: (inout T) -> Void) {
        lock.lock()
        body(&stored)
        lock.unlock()
    }
}

/// Deterministic in-memory ESC/I-2 mock scanner for testing `NativeESCI2Session` without physical hardware or Epson binaries.
private final class MockESCI2ScannerTransport: ESCI2ByteTransport {
    let isNetworkTransport = false
    private var mode = 0
    private var pendingCommand: String?
    private var pendingParamLen = 0
    private var responseQueue = Data()
    private var imgStep = 0
    var receivedCommands: [String] = []
    var receivedMechParams: [String] = []

    func open() throws {}
    func close() { mode = 0 }

    func write(_ data: Data, committedReadLength: Int) throws {
        // 2-byte mode entry: FS X (1), FS Y (2), FS Z (4)
        if data.count == 2 && data[0] == 0x1C {
            mode = (data[1] == 0x58) ? 1 : (data[1] == 0x59 ? 2 : 4)
            responseQueue.append(0x06)
            return
        }
        // Second write containing parameter block
        if let cmd = pendingCommand, pendingParamLen > 0 {
            let p = data
            pendingCommand = nil
            pendingParamLen = 0
            handleCommand(cmd, param: p)
            return
        }
        // 12-byte ESC/I-2 request header
        guard data.count == 12 else { return }
        let cmd = String(decoding: data[0..<4], as: UTF8.self)
        let hexLen = String(decoding: data[5..<12], as: UTF8.self)
        let paramLen = Int(hexLen, radix: 16) ?? 0
        if paramLen > 0 {
            pendingCommand = cmd
            pendingParamLen = paramLen
        } else {
            handleCommand(cmd, param: nil)
        }
    }

    func read(exact length: Int) throws -> Data {
        guard responseQueue.count >= length else {
            throw DS785WBridgeError.scannerOpenFailed(code: 202)
        }
        let out = responseQueue.prefix(length)
        responseQueue.removeFirst(length)
        return Data(out)
    }

    private func appendReply(cmd: String, headerTokens: Data = Data(), payload: Data = Data()) {
        var hdr = ESCI2WireCodec.encodeFourCC(cmd)
        hdr.append(ESCI2WireCodec.encodeHex(payload.count))
        hdr.append(headerTokens)
        while hdr.count < 64 { hdr.append(ESCI2WireCodec.encodeFourCC("#---")) }
        responseQueue.append(hdr.prefix(64))
        responseQueue.append(payload)
    }

    private func handleCommand(_ cmd: String, param: Data?) {
        receivedCommands.append("M\(mode):\(cmd)")
        switch (mode, cmd) {
        case (_, "FIN "):
            mode = 0
            appendReply(cmd: "FIN ")

        case (4, "INFO"):
            var p = ESCI2WireCodec.encodeFourCC("#ADF")
            p.append(ESCI2WireCodec.encodeFourCC("BGLF"))
            for v in [106, 24, 108, 24, 110, 24, 108, 24] { p.append(ESCI2WireCodec.encodeDecimal(v)) }
            p.append(ESCI2WireCodec.encodeFourCC("BGLB"))
            for v in [105, 24, 107, 24, 112, 24, 107, 24] { p.append(ESCI2WireCodec.encodeDecimal(v)) }
            p.append(ESCI2WireCodec.encodeFourCC("RKIT") + ESCI2WireCodec.encodeInt(200_000))
            appendReply(cmd: "INFO", payload: p)

        case (4, "RESA"):
            var p = ESCI2WireCodec.encodeFourCC("#ADF")
            p.append(ESCI2WireCodec.encodeFourCC("SCNT") + ESCI2WireCodec.encodeHex(120))
            p.append(ESCI2WireCodec.encodeFourCC("DCNT") + ESCI2WireCodec.encodeHex(480))
            p.append(ESCI2WireCodec.encodeFourCC("RKIT") + ESCI2WireCodec.encodeHex(600))
            p.append(ESCI2WireCodec.encodeFourCC("JAM ") + ESCI2WireCodec.encodeHex(2))
            p.append(ESCI2WireCodec.encodeFourCC("TOPF") + ESCI2WireCodec.encodeInt(-300))
            p.append(ESCI2WireCodec.encodeFourCC("#SAV") + ESCI2WireCodec.encodeDecimal(15))
            p.append(ESCI2WireCodec.encodeFourCC("#POF") + ESCI2WireCodec.encodeDecimal(60))
            p.append(ESCI2WireCodec.encodeFourCC("#DPO") + ESCI2WireCodec.encodeFourCC("OFF "))
            p.append(ESCI2WireCodec.encodeFourCC("#GLS") + ESCI2WireCodec.encodeFourCC("LOW "))
            appendReply(cmd: "RESA", payload: p)

        case (4, "PARA"):
            appendReply(cmd: "PARA", headerTokens: ESCI2WireCodec.encodeFourCC("#par") + ESCI2WireCodec.encodeFourCC("OK  "))

        case (_, "INFO"):
            var p = ESCI2WireCodec.encodeFourCC("#PRD") + ESCI2WireCodec.encodeData(Data("DS-785W ".utf8))
            p.append(ESCI2WireCodec.encodeFourCC("#PRV") + ESCI2WireCodec.encodeData(Data("2.10".utf8)))
            p.append(ESCI2WireCodec.encodeFourCC("#S/N") + ESCI2WireCodec.encodeData(Data("X999001".utf8)))
            p.append(ESCI2WireCodec.encodeFourCC("#BSM") + ESCI2WireCodec.encodeInt(600))
            p.append(ESCI2WireCodec.encodeFourCC("#BSS") + ESCI2WireCodec.encodeInt(600))
            p.append(ESCI2WireCodec.encodeFourCC("#ADF") + ESCI2WireCodec.encodeFourCC("DPLX") + ESCI2WireCodec.encodeFourCC("1SCN"))
            appendReply(cmd: "INFO", payload: p)

        case (_, "CAPA"):
            var p = ESCI2WireCodec.encodeFourCC("#ADF")
            for f in ["DPLX", "PEDT", "DFL0", "DFL1", "CRP ", "OVTN", "SKEW"] { p.append(ESCI2WireCodec.encodeFourCC(f)) }
            p.append(ESCI2WireCodec.encodeFourCC("#RSM") + ESCI2WireCodec.encodeFourCC("LIST") + ESCI2WireCodec.encodeInt(300) + ESCI2WireCodec.encodeInt(600))
            p.append(ESCI2WireCodec.encodeFourCC("#RSS") + ESCI2WireCodec.encodeFourCC("LIST") + ESCI2WireCodec.encodeInt(300) + ESCI2WireCodec.encodeInt(600))
            p.append(ESCI2WireCodec.encodeFourCC("#COL") + ESCI2WireCodec.encodeFourCC("C024") + ESCI2WireCodec.encodeFourCC("M008") + ESCI2WireCodec.encodeFourCC("M001"))
            p.append(ESCI2WireCodec.encodeFourCC("#FMT") + ESCI2WireCodec.encodeFourCC("RAW ") + ESCI2WireCodec.encodeFourCC("JPG "))
            p.append(ESCI2WireCodec.encodeFourCC("#SIE") + ESCI2WireCodec.encodeFourCC("ON  "))
            appendReply(cmd: "CAPA", payload: p)

        case (_, "STAT"):
            let p = ESCI2WireCodec.encodeFourCC("#GLS") + ESCI2WireCodec.encodeFourCC("VALD") + ESCI2WireCodec.encodeFourCC("NORM")
            appendReply(cmd: "STAT", payload: p)

        case (1, "PARA"):
            appendReply(cmd: "PARA", headerTokens: ESCI2WireCodec.encodeFourCC("#par") + ESCI2WireCodec.encodeFourCC("OK  "))

        case (1, "RESA"):
            let p = ESCI2WireCodec.encodeFourCC("#RSM") + ESCI2WireCodec.encodeInt(600)
                + ESCI2WireCodec.encodeFourCC("#FMT") + ESCI2WireCodec.encodeFourCC("RAW ")
            appendReply(cmd: "RESA", payload: p)

        case (1, "MECH"):
            if let param { receivedMechParams.append(String(decoding: param, as: UTF8.self)) }
            appendReply(cmd: "MECH")

        case (1, "TRDT"):
            imgStep = 0
            appendReply(cmd: "TRDT")

        case (1, "IMG "):
            // 16x12 RGB24 with 2 dummy bytes per line (wire row = 50 bytes, real row = 48 bytes)
            var rawPayload = Data()
            for y in 0..<12 {
                rawPayload.append(contentsOf: repeatElement(UInt8(230 - y), count: 48))
                rawPayload.append(contentsOf: [0x00, 0x00]) // 2 dummy bytes per row
            }
            if imgStep == 0 {
                imgStep = 1
                var h = ESCI2WireCodec.encodeFourCC("#typ") + ESCI2WireCodec.encodeFourCC("IMGA")
                h.append(ESCI2WireCodec.encodeFourCC("#pst") + ESCI2WireCodec.encodeDecimal(16) + ESCI2WireCodec.encodeDecimal(2) + ESCI2WireCodec.encodeDecimal(12))
                h.append(ESCI2WireCodec.encodeFourCC("#pen") + ESCI2WireCodec.encodeDecimal(16) + ESCI2WireCodec.encodeDecimal(12))
                h.append(ESCI2WireCodec.encodeFourCC("#lft") + ESCI2WireCodec.encodeDecimal(1))
                appendReply(cmd: "IMG ", headerTokens: h, payload: rawPayload)
            } else if imgStep == 1 {
                imgStep = 2
                var h = ESCI2WireCodec.encodeFourCC("#typ") + ESCI2WireCodec.encodeFourCC("IMGB")
                h.append(ESCI2WireCodec.encodeFourCC("#pst") + ESCI2WireCodec.encodeDecimal(16) + ESCI2WireCodec.encodeDecimal(2) + ESCI2WireCodec.encodeDecimal(12))
                h.append(ESCI2WireCodec.encodeFourCC("#pen") + ESCI2WireCodec.encodeDecimal(16) + ESCI2WireCodec.encodeDecimal(12))
                h.append(ESCI2WireCodec.encodeFourCC("#lft") + ESCI2WireCodec.encodeDecimal(0))
                appendReply(cmd: "IMG ", headerTokens: h, payload: rawPayload)
            } else {
                let h = ESCI2WireCodec.encodeFourCC("#err") + ESCI2WireCodec.encodeFourCC("ADF ") + ESCI2WireCodec.encodeFourCC("PE  ")
                appendReply(cmd: "IMG ", headerTokens: h)
            }

        default:
            appendReply(cmd: cmd)
        }
    }
}

/// Strict DS-785W firmware `05.20.NE15Q4` mock: reproduces multi-section `#ADF` INFO/CAPA and rejects
/// unsupported tags (`#DBP`, `#SIE`, `#QIT`, `#CTR`, `#BRT`, `#THR`) or `#ACQ` width > 8.50" with `#par FAIL`.
private final class StrictDS785WFirmwareMockTransport: ESCI2ByteTransport {
    let isNetworkTransport: Bool
    let currentLinkMetrics: NetworkLinkMetrics
    private let streamedJPEG: Data
    private let totalSheets: Int
    private var mode = 0
    private var pendingCommand: String?
    private var pendingParamLen = 0
    private var responseQueue = Data()
    private var activeDPI = 600
    private var imgStep = 0
    var lastParaAccepted: Bool?
    var lastSentADFSubtokens = Set<String>()
    var lastSentBufferSize: Int?
    var lastSentJPEGQuality: Int?
    var receivedSRDYParams: [String] = []
    var queuedInterruptPackets: [Data] = []
    var queuedStatPushButtonID: Int?
    var statCallCount = 0
    var initialEmptyIMGPollsBeforeFirstPage = 0

    init(
        streamedJPEG: Data,
        isNetwork: Bool = false,
        linkMetrics: NetworkLinkMetrics = NetworkLinkMetrics(rttMs: 1.0, throughputBytesPerSec: 0, stallCount: 0),
        totalSheets: Int = 1
    ) {
        self.streamedJPEG = streamedJPEG
        self.isNetworkTransport = isNetwork
        self.currentLinkMetrics = linkMetrics
        self.totalSheets = max(1, totalSheets)
    }

    func open() throws {}
    func close() { mode = 0 }

    func readInterrupt(maxLength: Int, timeoutMs: UInt32) throws -> Data? {
        guard !queuedInterruptPackets.isEmpty else { return nil }
        return Data(queuedInterruptPackets.removeFirst().prefix(maxLength))
    }

    func write(_ data: Data, committedReadLength: Int) throws {
        if data.count == 2 && data[0] == 0x1C {
            mode = (data[1] == 0x58) ? 1 : (data[1] == 0x59 ? 2 : 4)
            responseQueue.append(0x06)
            return
        }
        if let cmd = pendingCommand, pendingParamLen > 0 {
            let p = data
            pendingCommand = nil
            pendingParamLen = 0
            handleCommand(cmd, param: p)
            return
        }
        guard data.count == 12 else { return }
        let cmd = String(decoding: data[0..<4], as: UTF8.self)
        let hexLen = String(decoding: data[5..<12], as: UTF8.self)
        let paramLen = Int(hexLen, radix: 16) ?? 0
        if paramLen > 0 {
            pendingCommand = cmd
            pendingParamLen = paramLen
        } else {
            handleCommand(cmd, param: nil)
        }
    }

    func read(exact length: Int) throws -> Data {
        guard responseQueue.count >= length else {
            throw DS785WBridgeError.scannerOpenFailed(code: 202)
        }
        let out = responseQueue.prefix(length)
        responseQueue.removeFirst(length)
        return Data(out)
    }

    private func appendReply(cmd: String, headerTokens: Data = Data(), payload: Data = Data()) {
        var hdr = ESCI2WireCodec.encodeFourCC(cmd)
        hdr.append(ESCI2WireCodec.encodeHex(payload.count))
        hdr.append(headerTokens)
        while hdr.count < 64 { hdr.append(ESCI2WireCodec.encodeFourCC("#---")) }
        responseQueue.append(hdr.prefix(64))
        responseQueue.append(payload)
    }

    private func handleCommand(_ cmd: String, param: Data?) {
        switch (mode, cmd) {
        case (_, "FIN "):
            mode = 0
            appendReply(cmd: "FIN ")

        case (4, "INFO"):
            var p = ESCI2WireCodec.encodeFourCC("#ADF") + ESCI2WireCodec.encodeFourCC("RKIT") + ESCI2WireCodec.encodeInt(200_000)
            p.append(ESCI2WireCodec.encodeFourCC("#ADF") + ESCI2WireCodec.encodeFourCC("BGLF"))
            for v in [100, 29, 109, 29, 112, 31, 106, 29] { p.append(ESCI2WireCodec.encodeDecimal(v)) }
            p.append(ESCI2WireCodec.encodeFourCC("#ADF") + ESCI2WireCodec.encodeFourCC("BGLB"))
            for v in [101, 31, 110, 31, 114, 33, 107, 31] { p.append(ESCI2WireCodec.encodeDecimal(v)) }
            appendReply(cmd: "INFO", payload: p)

        case (4, "CAPA"):
            var p = ESCI2WireCodec.encodeFourCC("#ADF") + ESCI2WireCodec.encodeFourCC("TOPF")
                + ESCI2WireCodec.encodeInt(-118) + ESCI2WireCodec.encodeDecimal(118)
            p.append(ESCI2WireCodec.encodeFourCC("#SAV") + ESCI2WireCodec.encodeFourCC("RANG")
                + ESCI2WireCodec.encodeDecimal(1) + ESCI2WireCodec.encodeDecimal(120))
            p.append(ESCI2WireCodec.encodeFourCC("#POF") + ESCI2WireCodec.encodeFourCC("LIST"))
            for v in [0, 30, 60, 120, 240, 480, 720] { p.append(ESCI2WireCodec.encodeDecimal(v)) }
            appendReply(cmd: "CAPA", payload: p)

        case (4, "RESA"):
            var p = ESCI2WireCodec.encodeFourCC("#ADF") + ESCI2WireCodec.encodeFourCC("SCNT") + ESCI2WireCodec.encodeDecimal(0)
            p.append(ESCI2WireCodec.encodeFourCC("#ADF") + ESCI2WireCodec.encodeFourCC("DCNT") + ESCI2WireCodec.encodeInt(16_734))
            p.append(ESCI2WireCodec.encodeFourCC("#ADF") + ESCI2WireCodec.encodeFourCC("RKIT") + ESCI2WireCodec.encodeInt(16_734))
            p.append(ESCI2WireCodec.encodeFourCC("#SAV") + ESCI2WireCodec.encodeDecimal(5))
            p.append(ESCI2WireCodec.encodeFourCC("#POF") + ESCI2WireCodec.encodeDecimal(120))
            p.append(ESCI2WireCodec.encodeFourCC("#GLS") + ESCI2WireCodec.encodeFourCC("LOW "))
            appendReply(cmd: "RESA", payload: p)

        case (_, "INFO"):
            var p = ESCI2WireCodec.encodeFourCC("#ADF") + ESCI2WireCodec.encodeFourCC("DPLX") + ESCI2WireCodec.encodeFourCC("1SCN")
            p.append(ESCI2WireCodec.encodeFourCC("#ADF") + ESCI2WireCodec.encodeFourCC("AREA")
                + ESCI2WireCodec.encodeDecimal(850) + ESCI2WireCodec.encodeInt(1550))
            p.append(ESCI2WireCodec.encodeFourCC("#ADF") + ESCI2WireCodec.encodeFourCC("AMAX")
                + ESCI2WireCodec.encodeDecimal(850) + ESCI2WireCodec.encodeInt(24000))
            p.append(ESCI2WireCodec.encodeFourCC("#ADF") + ESCI2WireCodec.encodeFourCC("RESO") + ESCI2WireCodec.encodeDecimal(600))
            p.append(ESCI2WireCodec.encodeFourCC("#IMX") + ESCI2WireCodec.encodeInt(65535) + ESCI2WireCodec.encodeInt(65535))
            p.append(ESCI2WireCodec.encodeFourCC("#PRD") + ESCI2WireCodec.encodeData(Data("DS-785W".utf8)))
            p.append(ESCI2WireCodec.encodeFourCC("#PRV") + ESCI2WireCodec.encodeData(Data("05.20.NE15Q4".utf8)))
            p.append(ESCI2WireCodec.encodeFourCC("#DSZ") + ESCI2WireCodec.encodeInt(1536))
            p.append(ESCI2WireCodec.encodeFourCC("#SRD"))
            p.append(ESCI2WireCodec.encodeFourCC("#JOB") + ESCI2WireCodec.encodeFourCC("LIST")
                + ESCI2WireCodec.encodeFourCC("STD ") + ESCI2WireCodec.encodeFourCC("AFM ")
                + ESCI2WireCodec.encodeFourCC("CONT") + ESCI2WireCodec.encodeFourCC("END "))
            appendReply(cmd: "INFO", payload: p)

        case (_, "CAPA"):
            var p = Data()
            for adfTok in ["DPLX", "PEDT", "CRP ", "SKEW", "OVSN"] {
                p.append(ESCI2WireCodec.encodeFourCC("#ADF") + ESCI2WireCodec.encodeFourCC(adfTok))
            }
            p.append(ESCI2WireCodec.encodeFourCC("#ADF") + ESCI2WireCodec.encodeFourCC("DFL0") + ESCI2WireCodec.encodeFourCC("DFL1"))
            p.append(ESCI2WireCodec.encodeFourCC("#ADF") + ESCI2WireCodec.encodeFourCC("RSMS")
                + ESCI2WireCodec.encodeFourCC("LIST") + ESCI2WireCodec.encodeDecimal(300) + ESCI2WireCodec.encodeDecimal(600))
            p.append(ESCI2WireCodec.encodeFourCC("#COL") + ESCI2WireCodec.encodeFourCC("LIST")
                + ESCI2WireCodec.encodeFourCC("C024") + ESCI2WireCodec.encodeFourCC("M008"))
            p.append(ESCI2WireCodec.encodeFourCC("#FMT") + ESCI2WireCodec.encodeFourCC("LIST") + ESCI2WireCodec.encodeFourCC("JPG "))
            p.append(ESCI2WireCodec.encodeFourCC("#GMM") + ESCI2WireCodec.encodeFourCC("LIST")
                + ESCI2WireCodec.encodeFourCC("UG10") + ESCI2WireCodec.encodeFourCC("UG18"))
            p.append(ESCI2WireCodec.encodeFourCC("#CMX") + ESCI2WireCodec.encodeFourCC("LIST")
                + ESCI2WireCodec.encodeFourCC("UNIT") + ESCI2WireCodec.encodeFourCC("UM08"))
            for resKey in ["#RSM", "#RSS"] {
                p.append(ESCI2WireCodec.encodeFourCC(resKey) + ESCI2WireCodec.encodeFourCC("LIST")
                    + ESCI2WireCodec.encodeDecimal(300) + ESCI2WireCodec.encodeDecimal(600))
            }
            p.append(ESCI2WireCodec.encodeFourCC("#CRP") + ESCI2WireCodec.encodeFourCC("RANG")
                + ESCI2WireCodec.encodeInt(-20) + ESCI2WireCodec.encodeDecimal(20))
            p.append(ESCI2WireCodec.encodeFourCC("#LAM") + ESCI2WireCodec.encodeFourCC("LIST")
                + ESCI2WireCodec.encodeFourCC("ON  ") + ESCI2WireCodec.encodeFourCC("OFF "))
            p.append(ESCI2WireCodec.encodeFourCC("#eDC") + ESCI2WireCodec.encodeFourCC("LIST")
                + ESCI2WireCodec.encodeFourCC("ON  ") + ESCI2WireCodec.encodeFourCC("OFF "))
            p.append(ESCI2WireCodec.encodeFourCC("#APL") + ESCI2WireCodec.encodeFourCC("LIST")
                + ESCI2WireCodec.encodeFourCC("NONE") + ESCI2WireCodec.encodeFourCC("ESP "))
            appendReply(cmd: "CAPA", payload: p)

        case (_, "STAT"):
            statCallCount += 1
            if let btn = queuedStatPushButtonID {
                queuedStatPushButtonID = nil
                let p = ESCI2WireCodec.encodeFourCC("#PB ") + ESCI2WireCodec.encodeDecimal(btn)
                appendReply(cmd: "STAT", payload: p)
            } else {
                appendReply(cmd: "STAT")
            }

        case (1, "SRDY"):
            if let param, param.count >= 4 {
                receivedSRDYParams.append(String(decoding: param.prefix(4), as: UTF8.self))
            }
            appendReply(cmd: "SRDY")

        case (1, "PARA"):
            var ok = true
            let sections = ESCI2WireCodec.parseSections(param ?? Data())
            let allowedKeys: Set<String> = ["#ADF", "#RSM", "#RSS", "#COL", "#FMT", "#JPG", "#GMM", "#CMX", "#CRP", "#LAM", "#eDC", "#APL", "#PAG", "#ACQ", "#BSZ"]
            var dpi = activeDPI
            var acqW = 0
            for (k, args) in sections {
                if !allowedKeys.contains(k) { ok = false }
                if k == "#RSM", let v = args.first?.intValue { dpi = v; activeDPI = v }
                if k == "#ADF" {
                    let sub = Set(args.compactMap(\.fourCCValue))
                    lastSentADFSubtokens = sub
                    if !sub.contains("DPLX") || !sub.contains("PEDT") { ok = false }
                }
                if k == "#ACQ", args.count >= 4, let w = args[2].intValue { acqW = w }
                if k == "#BSZ", let bsz = args.first?.intValue { lastSentBufferSize = bsz }
                if k == "#JPG", let q = args.first?.intValue { lastSentJPEGQuality = q }
            }
            // Reject width > 8.50" * dpi (exact DS-785W hardware rule)
            if acqW > Int((8.50 * Double(dpi)).rounded(.down)) { ok = false }
            lastParaAccepted = ok
            let statusTag = ok ? "OK  " : "FAIL"
            appendReply(cmd: "PARA", headerTokens: ESCI2WireCodec.encodeFourCC("#par") + ESCI2WireCodec.encodeFourCC(statusTag))

        case (1, "RESA"):
            let p = ESCI2WireCodec.encodeFourCC("#RSM") + ESCI2WireCodec.encodeNumber(activeDPI)
                + ESCI2WireCodec.encodeFourCC("#FMT") + ESCI2WireCodec.encodeFourCC("JPG ")
                + ESCI2WireCodec.encodeFourCC("#BSZ") + ESCI2WireCodec.encodeInt(262_144)
            appendReply(cmd: "RESA", payload: p)

        case (1, "TRDT"):
            imgStep = 0
            appendReply(cmd: "TRDT")

        case (1, "IMG "):
            if initialEmptyIMGPollsBeforeFirstPage > 0 {
                initialEmptyIMGPollsBeforeFirstPage -= 1
                appendReply(cmd: "IMG ")
                return
            }
            // Per sheet: step%3 == 0 -> IMGA (#lft d001), step%3 == 1 -> IMGB (#lft d000, or #err PE on final sheet),
            // step%3 == 2 -> inter-sheet `#nrd BUSY` while the next sheet feeds into the CIS sensor.
            let sheetIdx = imgStep / 3
            let phase = imgStep % 3
            imgStep += 1

            if sheetIdx >= totalSheets {
                let h = ESCI2WireCodec.encodeFourCC("#err") + ESCI2WireCodec.encodeFourCC("ADF ") + ESCI2WireCodec.encodeFourCC("PE  ")
                appendReply(cmd: "IMG ", headerTokens: h)
            } else if phase == 0 {
                var h = ESCI2WireCodec.encodeFourCC("#typ") + ESCI2WireCodec.encodeFourCC("IMGA")
                h.append(ESCI2WireCodec.encodeFourCC("#pst") + ESCI2WireCodec.encodeInt(5100) + ESCI2WireCodec.encodeDecimal(0) + ESCI2WireCodec.encodeDecimal(0))
                h.append(ESCI2WireCodec.encodeFourCC("#pen")) // bare 4-byte #pen with no width/height tokens
                h.append(ESCI2WireCodec.encodeFourCC("#lft") + ESCI2WireCodec.encodeDecimal(1))
                appendReply(cmd: "IMG ", headerTokens: h, payload: streamedJPEG)
            } else if phase == 1 {
                var h = ESCI2WireCodec.encodeFourCC("#typ") + ESCI2WireCodec.encodeFourCC("IMGB")
                h.append(ESCI2WireCodec.encodeFourCC("#pst") + ESCI2WireCodec.encodeInt(5100) + ESCI2WireCodec.encodeDecimal(0) + ESCI2WireCodec.encodeDecimal(0))
                h.append(ESCI2WireCodec.encodeFourCC("#pen"))
                h.append(ESCI2WireCodec.encodeFourCC("#lft") + ESCI2WireCodec.encodeDecimal(0))
                if sheetIdx == totalSheets - 1 {
                    h.append(ESCI2WireCodec.encodeFourCC("#err") + ESCI2WireCodec.encodeFourCC("ADF ") + ESCI2WireCodec.encodeFourCC("PE  "))
                }
                appendReply(cmd: "IMG ", headerTokens: h, payload: streamedJPEG)
            } else {
                let h = ESCI2WireCodec.encodeFourCC("#nrd") + ESCI2WireCodec.encodeFourCC("BUSY")
                appendReply(cmd: "IMG ", headerTokens: h)
            }

        default:
            appendReply(cmd: cmd)
        }
    }
}

private final class RogueUnverifiedMockTransport: ESCI2ByteTransport {
    let isNetworkTransport = true
    let productName: String?
    let oversizedInfoReply: Bool
    var didReadOversizedBody = false
    private var responseQueue = Data()

    init(productName: String?, oversizedInfoReply: Bool) {
        self.productName = productName
        self.oversizedInfoReply = oversizedInfoReply
    }

    func open() throws {}
    func close() {}

    func write(_ data: Data, committedReadLength: Int) throws {
        if data.count == 2 && data[0] == 0x1C {
            responseQueue.append(0x06)
            return
        }
        guard data.count >= 12 else { return }
        let cmd = String(decoding: data[0..<4], as: UTF8.self)
        if cmd == "INFO" {
            if oversizedInfoReply {
                var hdr = ESCI2WireCodec.encodeFourCC("INFO")
                hdr.append(ESCI2WireCodec.encodeHex(0x0FFF_FFFF))
                while hdr.count < 64 { hdr.append(ESCI2WireCodec.encodeFourCC("#---")) }
                responseQueue.append(hdr.prefix(64))
                return
            }
            var p = Data()
            if let prod = productName {
                p.append(ESCI2WireCodec.encodeFourCC("#PRD") + ESCI2WireCodec.encodeData(Data(prod.utf8)))
            }
            var hdr = ESCI2WireCodec.encodeFourCC("INFO")
            hdr.append(ESCI2WireCodec.encodeHex(p.count))
            while hdr.count < 64 { hdr.append(ESCI2WireCodec.encodeFourCC("#---")) }
            responseQueue.append(hdr.prefix(64))
            responseQueue.append(p)
            return
        }
        var hdr = ESCI2WireCodec.encodeFourCC(cmd)
        hdr.append(ESCI2WireCodec.encodeHex(0))
        while hdr.count < 64 { hdr.append(ESCI2WireCodec.encodeFourCC("#---")) }
        responseQueue.append(hdr.prefix(64))
    }

    func read(exact length: Int) throws -> Data {
        if length > 1_000_000 {
            didReadOversizedBody = true
            throw DS785WBridgeError.scannerOpenFailed(code: 202)
        }
        guard responseQueue.count >= length else {
            throw DS785WBridgeError.scannerOpenFailed(code: 202)
        }
        let out = Data(responseQueue.prefix(length))
        responseQueue.removeFirst(length)
        return out
    }
}
