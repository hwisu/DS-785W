import Accelerate
import Foundation
import CoreGraphics
import CoreText
import ImageIO
import UniformTypeIdentifiers
import Vision

public struct RecognizedTextBox: Codable, Sendable {
    public let text: String
    public let confidence: Float
    /// Normalized bottom-left origin bounding box (0...1) matching PDF/Vision coordinate space.
    public let normalizedRect: CGRect

    public init(text: String, confidence: Float, normalizedRect: CGRect) {
        self.text = text
        self.confidence = confidence
        self.normalizedRect = normalizedRect
    }
}

public struct ProcessedPageResult: @unchecked Sendable {
    public let pageNumber: Int
    public let cgImage: CGImage
    public let dpi: Int
    public let textBoxes: [RecognizedTextBox]
    public let fullText: String
    public let preEncodedJPEGData: Data?

    public init(
        pageNumber: Int,
        cgImage: CGImage,
        dpi: Int,
        textBoxes: [RecognizedTextBox],
        fullText: String,
        preEncodedJPEGData: Data? = nil
    ) {
        self.pageNumber = pageNumber
        self.cgImage = cgImage
        self.dpi = dpi
        self.textBoxes = textBoxes
        self.fullText = fullText
        self.preEncodedJPEGData = preEncodedJPEGData
    }

    func withPageNumber(_ number: Int) -> ProcessedPageResult {
        ProcessedPageResult(
            pageNumber: number,
            cgImage: cgImage,
            dpi: dpi,
            textBoxes: textBoxes,
            fullText: fullText,
            preEncodedJPEGData: preEncodedJPEGData
        )
    }
}

public struct PipelineOutputSummary: Codable, Sendable {
    public let savedURLs: [URL]
    public let primaryOutputPath: String
    public let inputPageCount: Int
    public let keptPageCount: Int
    public let skippedBlankPages: Int
    public let extractedTitle: String?
    public let combinedTextPreview: String
}

/// High-performance macOS optical restoration & Korean Vision OCR pipeline.
/// Supports both real-time streaming overlap during physical ADF feeding (`processStreamAndSave`)
/// and multi-core parallel batch execution (`processAndSave`).
public final class VisionProPipeline: @unchecked Sendable {
    static let supportedLanguagesCache: Set<String> = {
        let probe = VNRecognizeTextRequest()
        probe.recognitionLevel = .accurate
        return Set((try? probe.supportedRecognitionLanguages()) ?? [])
    }()

    private enum PageWorkerOutcome: @unchecked Sendable {
        /// `fallbackPage` is only kept for the first blank page (used when every page is blank) to avoid
        /// retaining a full raw sensor frame (~100 MB at 600 dpi) for every blank back side of a long book.
        case blank(orderIndex: Int, fallbackPage: ScannedPage?)
        case processed(orderIndex: Int, result: ProcessedPageResult)

        var strippingBlankFallback: PageWorkerOutcome {
            if case let .blank(idx, _) = self { return .blank(orderIndex: idx, fallbackPage: nil) }
            return self
        }

        var hasBlankFallback: Bool {
            if case .blank(_, .some) = self { return true }
            return false
        }
    }

    public init() {}

    /// Concurrent page workers: bounded by CPU (half the cores, 2...6) and by RAM (~1.5 GB budget per 600 dpi worker).
    static let pageWorkerConcurrency: Int = {
        let cpuBound = min(6, max(2, ProcessInfo.processInfo.activeProcessorCount / 2))
        let memBound = max(2, Int(ProcessInfo.processInfo.physicalMemory / (1_536 * 1024 * 1024)))
        return max(1, min(cpuBound, memBound))
    }()

    /// Streams raw packets directly from `ESCI2Session` while the ADF is still feeding sheets,
    /// running JPEG/RAW decode + Metal 32-bit ISP + single-pass Vision OCR + PDF JPEG encoding concurrently.
    public func processStreamAndSave(
        packetStream: AsyncThrowingStream<RawScannedPagePacket, Error>,
        presetName: String,
        scanParameters: ScanParameters? = nil,
        options: PostProcessingOptions,
        routing: OutputRoutingRule,
        onProgress: ((String) -> Void)? = nil,
        onPageEvent: ((PipelineProgressEvent) -> Void)? = nil
    ) async throws -> PipelineOutputSummary {
        let maxConcurrency = Self.pageWorkerConcurrency
        var outcomes: [PageWorkerOutcome] = []
        var totalInputCount = 0
        var keptBlankFallback = false
        func collect(_ outcome: PageWorkerOutcome) {
            if case .blank = outcome {
                onPageEvent?(.pageFinished(blank: true))
            } else {
                onPageEvent?(.pageFinished(blank: false))
            }
            if outcome.hasBlankFallback {
                if keptBlankFallback {
                    outcomes.append(outcome.strippingBlankFallback)
                    return
                }
                keptBlankFallback = true
            }
            outcomes.append(outcome)
        }

        try await withThrowingTaskGroup(of: PageWorkerOutcome?.self) { group in
            var inFlight = 0

            for try await packet in packetStream {
                totalInputCount += 1
                if inFlight >= maxConcurrency {
                    if let finished = try await group.next(), let outcome = finished {
                        collect(outcome)
                    }
                    inFlight -= 1
                }

                inFlight += 1
                group.addTask { [self] in
                    if let fastOutcome = self.tryFastHardwareJPEGPassthrough(
                        packet: packet,
                        scanParameters: scanParameters,
                        options: options,
                        routing: routing
                    ) {
                        return fastOutcome
                    }
                    let pageIdx = packet.pageIndex
                    guard let decodedPage = ESCI2Session.decodeRawPacket(packet) else {
                        return nil
                    }
                    let outcome = self.processSinglePage(
                        decodedPage,
                        orderIndex: pageIdx,
                        scanParameters: scanParameters,
                        options: options,
                        routing: routing
                    )
                    return outcome
                }
            }

            while let finished = try await group.next() {
                if let outcome = finished {
                    collect(outcome)
                }
            }
        }

        guard totalInputCount > 0, !outcomes.isEmpty else {
            throw DS785WBridgeError.scanFailed(message: "수신된 페이지가 없습니다. 급지대(ADF)에 용지를 넣어주세요.")
        }

        return try finalizeAndSave(
            outcomes: outcomes,
            inputPageCount: totalInputCount,
            presetName: presetName,
            options: options,
            routing: routing,
            onProgress: onProgress,
            onPageEvent: onPageEvent
        )
    }

    public func processAndSave(
        pages: [ScannedPage],
        presetName: String,
        scanParameters: ScanParameters? = nil,
        options: PostProcessingOptions,
        routing: OutputRoutingRule,
        onProgress: ((String) -> Void)? = nil,
        onPageEvent: ((PipelineProgressEvent) -> Void)? = nil
    ) throws -> PipelineOutputSummary {
        guard !pages.isEmpty else {
            throw DS785WBridgeError.scanFailed(message: "처리할 페이지가 없습니다.")
        }

        onProgress?("총 \(pages.count)페이지 병렬 현상 및 OCR 분석 중...")
        let slotBuffer = UnsafeMutablePointer<PageWorkerOutcome?>.allocate(capacity: pages.count)
        slotBuffer.initialize(repeating: nil, count: pages.count)
        defer {
            slotBuffer.deinitialize(count: pages.count)
            slotBuffer.deallocate()
        }

        DispatchQueue.concurrentPerform(iterations: pages.count) { idx in
            let outcome = self.processSinglePage(
                pages[idx],
                orderIndex: idx + 1,
                scanParameters: scanParameters,
                options: options,
                routing: routing
            )
            slotBuffer[idx] = outcome
            if case .blank = outcome {
                onPageEvent?(.pageFinished(blank: true))
            } else {
                onPageEvent?(.pageFinished(blank: false))
            }
        }

        var outcomes: [PageWorkerOutcome] = []
        outcomes.reserveCapacity(pages.count)
        var keptBlankFallback = false
        for idx in 0..<pages.count {
            if let outcome = slotBuffer[idx] {
                if outcome.hasBlankFallback {
                    if keptBlankFallback {
                        outcomes.append(outcome.strippingBlankFallback)
                        continue
                    }
                    keptBlankFallback = true
                }
                outcomes.append(outcome)
            }
        }

        return try finalizeAndSave(
            outcomes: outcomes,
            inputPageCount: pages.count,
            presetName: presetName,
            options: options,
            routing: routing,
            onProgress: onProgress,
            onPageEvent: onPageEvent
        )
    }

    /// Zero-redecode / zero-reencode fast path for `300 dpi 고속` (`scannerHardware` JPEG -> PDF):
    /// Uses DCT 1/8-scale thumbnail (~0.4ms) for blank detection and attaches a `CGDataProvider` JPEG source
    /// (`CGImage(jpegDataProviderSource:)`) so CoreGraphics streams `/DCTDecode` bytes straight into the PDF without pixel decoding.
    private func tryFastHardwareJPEGPassthrough(
        packet: RawScannedPagePacket,
        scanParameters: ScanParameters?,
        options: PostProcessingOptions,
        routing: OutputRoutingRule
    ) -> PageWorkerOutcome? {
        guard (scanParameters?.pipelineMode ?? .macDirectISP) == .scannerHardware,
              routing.format == .searchablePDF || routing.format == .jpegFolder,
              !packet.upsideDown,
              (scanParameters?.colorMode ?? .color24) != .mono1,
              !options.bleedThroughSuppression,
              !options.enableSoftwareDeskew,
              options.edgeCleanupPx == 0,
              options.outputColorMode == nil,
              !(options.adjustments?.requiresMacProcessing ?? false),
              (scanParameters?.dpi == nil || scanParameters?.dpi == packet.dpi),
              (packet.imageFormat == 1 || (packet.rawData.count > 2 && packet.rawData[0] == 0xFF && packet.rawData[1] == 0xD8)) else {
            return nil
        }

        let noCache = [kCGImageSourceShouldCache: false] as CFDictionary
        let directJPEGImage: CGImage? = {
            if let provider = CGDataProvider(data: packet.rawData as CFData),
               let img = CGImage(jpegDataProviderSource: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) {
                return img
            }
            if let src = CGImageSourceCreateWithData(packet.rawData as CFData, noCache) {
                return CGImageSourceCreateImageAtIndex(src, 0, noCache)
            }
            return nil
        }()
        guard let uncachedImage = directJPEGImage else { return nil }
        let src = CGImageSourceCreateWithData(packet.rawData as CFData, noCache)

        if options.skipBlankPagesSoftware {
            let thumbOpts: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: 96,
                kCGImageSourceShouldCacheImmediately: true
            ]
            let checkImage = src.flatMap { CGImageSourceCreateThumbnailAtIndex($0, 0, thumbOpts as CFDictionary) } ?? uncachedImage
            if Self.isBlankPage(
                checkImage,
                stdDevThreshold: options.blankPageStdDevThreshold,
                outlierRatio: options.adjustments?.blankSensitivity.outlierRatio ?? 0.0025
            ) {
                let fallback = ScannedPage(
                    pageIndex: packet.pageIndex,
                    paperSerial: packet.paperSerial,
                    surface: packet.surface,
                    cgImage: uncachedImage,
                    dpi: packet.dpi,
                    doubleFeedDetected: packet.doubleFeedDetected,
                    platenBGLevel: packet.platenBGLevel
                )
                return .blank(orderIndex: packet.pageIndex, fallbackPage: fallback)
            }
        }

        // In 3-way auto color mode, classify on a fast 720px DCT thumbnail:
        // color pages keep zero-reencode RGB passthrough, while gray/B&W pages fall through to processSinglePage
        // for 1-channel DeviceGray JPEG or lossless 1-bit /FlateDecode encoding.
        if (scanParameters?.colorMode ?? .color24) == .autoColor {
            let classifyOpts: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: 720,
                kCGImageSourceShouldCacheImmediately: true
            ]
            let classifyImg = src.flatMap { CGImageSourceCreateThumbnailAtIndex($0, 0, classifyOpts as CFDictionary) } ?? uncachedImage
            if Self.classifyPageColorMode(classifyImg) != .color24 {
                return nil
            }
        }

        var boxes: [RecognizedTextBox] = []
        if options.enableVisionOCR {
            let fastOCRThumbOpts: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: 1600,
                kCGImageSourceShouldCacheImmediately: true
            ]
            let ocrImg = src.flatMap { CGImageSourceCreateThumbnailAtIndex($0, 0, fastOCRThumbOpts as CFDictionary) }
                ?? src.flatMap { CGImageSourceCreateImageAtIndex($0, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary) }
                ?? uncachedImage
            boxes = recognizeQuadsAndEstimateSkew(
                image: ocrImg,
                languages: options.ocrLanguages,
                runFullOCR: true,
                useLanguageCorrection: false
            ).boxes.sorted { a, b in
                if abs(a.normalizedRect.midY - b.normalizedRect.midY) > 0.018 {
                    return a.normalizedRect.midY > b.normalizedRect.midY
                }
                return a.normalizedRect.minX < b.normalizedRect.minX
            }
        }

        let fullText = boxes.map(\.text).joined(separator: "\n")
        let optimizedJPEG = LosslessJPEGOptimizer.optimize(
            packet.rawData,
            keepJFIF: routing.format == .jpegFolder
        )
        let finalImage: CGImage = {
            if optimizedJPEG.count < packet.rawData.count,
               let provider = CGDataProvider(data: optimizedJPEG as CFData),
               let img = CGImage(jpegDataProviderSource: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) {
                return img
            }
            return uncachedImage
        }()
        return .processed(
            orderIndex: packet.pageIndex,
            result: ProcessedPageResult(
                pageNumber: packet.pageIndex,
                cgImage: finalImage,
                dpi: packet.dpi,
                textBoxes: boxes,
                fullText: fullText,
                preEncodedJPEGData: optimizedJPEG
            )
        )
    }

    private func processSinglePage(
        _ rawPage: ScannedPage,
        orderIndex: Int,
        scanParameters: ScanParameters?,
        options: PostProcessingOptions,
        routing: OutputRoutingRule
    ) -> PageWorkerOutcome {
        let isMacDirectISP = (scanParameters?.pipelineMode ?? .macDirectISP) == .macDirectISP
        let shouldAutoCrop = scanParameters?.autoCrop ?? true
        let targetDPI = scanParameters?.dpi
        let requestedColorMode = scanParameters?.colorMode ?? .color24
        let adjustments = options.adjustments
        // Final color mode can differ from the capture mode (color capture -> gray/B&W output for dropout or autoColor).
        let configuredFinalMode = options.outputColorMode ?? requestedColorMode
        let ispColorMode: ScanColorMode = (requestedColorMode == .autoColor) ? .color24 : requestedColorMode
        let adjustmentColorMode: ScanColorMode = (configuredFinalMode == .autoColor) ? .color24 : configuredFinalMode
        let pageDPI = rawPage.dpi
        var rawCG: CGImage? = rawPage.cgImage
        var workingImage = rawPage.cgImage

        // Stage 0: Chebyshev Chromatic Background Segmentation + Cast-Shadow Plateau Crop
        // Runs before blank-page detection so feeder backing borders never skew page statistics.
        let effectivePlatenBG = Self.resolvePlatenBG(for: workingImage, hardwareHint: rawPage.platenBGLevel)
        var firstCropRect: CGRect?
        if shouldAutoCrop, let rect = Self.paperSheetCropRect(workingImage, dpi: pageDPI, platenBG: effectivePlatenBG),
           let cropped = workingImage.cropping(to: rect) {
            firstCropRect = rect
            workingImage = cropped
        }

        // Fast-reject blank pages via area-averaged modal reflectance & outlier statistics
        if options.skipBlankPagesSoftware && Self.isBlankPage(
            workingImage,
            stdDevThreshold: options.blankPageStdDevThreshold,
            outlierRatio: adjustments?.blankSensitivity.outlierRatio ?? 0.0025
        ) {
            return .blank(orderIndex: orderIndex, fallbackPage: rawPage)
        }

        // Stage 1: Radon/Hough & Theil-Sen 4-Edge Boundary Regression + Inscribed Re-Crop
        if options.enableSoftwareDeskew, let sourceRaw = rawCG {
            let skewAngleRad = estimateSkewAngleRadians(
                rawImage: sourceRaw,
                croppedImage: workingImage,
                platenBG: effectivePlatenBG,
                languages: options.ocrLanguages,
                allowContent: adjustments?.deskew != .paper
            )
            // Rotate for any measurable skew >= 0.04° (sub-pixel edge fits are accurate to ~0.02°)
            if abs(skewAngleRad) >= 0.0007, abs(skewAngleRad) < 0.22 {
                if shouldAutoCrop, let rect = firstCropRect {
                    let bgFill: (CGFloat, CGFloat, CGFloat) = {
                        if let bg = effectivePlatenBG {
                            return (CGFloat(bg.red) / 255.0, CGFloat(bg.green) / 255.0, CGFloat(bg.blue) / 255.0)
                        }
                        return (0.415, 0.423, 0.431)
                    }()
                    // Rotate only the region around the sheet (first crop + tilt sweep + 10 mm backing margin)
                    // instead of the full overscan window: less memory and fewer interpolated pixels.
                    let roiImage: CGImage = {
                        let sweep = abs(sin(skewAngleRad)) * Double(max(rect.width, rect.height))
                        let margin = CGFloat(sweep + Double(max(75, pageDPI)) * 10.0 / 25.4)
                        let roi = rect.insetBy(dx: -margin, dy: -margin)
                            .intersection(CGRect(x: 0, y: 0, width: sourceRaw.width, height: sourceRaw.height))
                            .integral
                        guard roi.width >= 64, roi.height >= 64 else { return sourceRaw }
                        return sourceRaw.cropping(to: roi) ?? sourceRaw
                    }()
                    let rotated = rotateImage(roiImage, radians: -skewAngleRad, exteriorRGB: bgFill)
                    workingImage = Self.cropToPaperSheet(rotated, dpi: pageDPI, platenBG: effectivePlatenBG)
                } else {
                    // Already cropped to the sheet (e.g. hardware `#ADF CRP `): fill tiny rotation slivers with
                    // the sheet's own paper tone instead of re-cropping inward into tight margins.
                    let paperFill = Self.estimateSheetPaperFillRGB(workingImage)
                    workingImage = rotateImage(workingImage, radians: -skewAngleRad, exteriorRGB: paperFill)
                }
            }
        }
        // Release the uncropped overscan frame (~100-140 MB at 600 dpi) before ISP, OCR and 1200 dpi Lanczos.
        rawCG = nil

        // Punch holes show the gray ADF backing: fill them with paper tone before tone/illumination processing.
        if adjustments?.punchHoleRemoval == true {
            workingImage = Self.removePunchHoles(workingImage, dpi: pageDPI).image
        }

        // Descreening runs before the ISP so halftone dots are smoothed before any sharpening.
        if adjustments?.descreening == true {
            workingImage = Self.descreen(workingImage, dpi: pageDPI)
        }

        // Stage 2/3: Clean-room optical ISP + content-safe residual bevel fringe polish
        // (never blindly overwrites tight edge ink or full-bleed colored chapter banners).
        let hardwareModeNeedsISP = adjustments.map { $0.backgroundRemoval != .off || $0.textEnhancement != .off } ?? false
        if isMacDirectISP || hardwareModeNeedsISP {
            workingImage = developSensorRAWOnMac(
                workingImage,
                dpi: pageDPI,
                toneProfile: options.macToneProfile,
                colorMode: ispColorMode,
                unsharpIntensity: options.macUnsharpIntensity,
                extraBleedSuppression: options.bleedThroughSuppression ? options.bleedThroughStrength : 0.0,
                whiteBorderPx: 0
            )
        } else if options.bleedThroughSuppression && options.bleedThroughStrength > 0.01 {
            workingImage = applyBleedThroughSuppression(workingImage, strength: options.bleedThroughStrength)
        }
        if (firstCropRect != nil || options.edgeCleanupPx > 0) && (adjustments?.edgeFill ?? ImageAdjustments.EdgeFill.none) == ImageAdjustments.EdgeFill.none {
            let maxFringePx = max(options.edgeCleanupPx, firstCropRect != nil ? Int((Double(pageDPI) * 0.9 / 25.4).rounded()) : 0)
            if maxFringePx > 0 {
                workingImage = Self.polishResidualEdgeFringeIfSafe(workingImage, maxBorderPx: maxFringePx)
            }
        }

        // Stage 3b: Epson Scan 2-style finishing (color dropout/enhance, brightness/contrast/gamma, edge fill)
        if let adjustments {
            workingImage = Self.applyFinishingAdjustments(
                workingImage,
                adjustments: adjustments,
                finalColorMode: adjustmentColorMode,
                dpi: pageDPI
            )
        }
        if (configuredFinalMode == .grayscale8 || configuredFinalMode == .mono1), !Self.isGrayImage(workingImage) {
            workingImage = Self.convertToGray(workingImage)
        }

        // Post-ISP blank page check: catches blank reverse sides whose faint show-through or CIS grain
        // passed the pre-ISP variance check but leveled to clean uniform paper after ISP / channel dropout.
        if options.skipBlankPagesSoftware && (isMacDirectISP || hardwareModeNeedsISP || (adjustments?.hasChannelMix == true)) {
            if Self.isBlankPage(
                workingImage,
                stdDevThreshold: options.blankPageStdDevThreshold,
                outlierRatio: adjustments?.blankSensitivity.outlierRatio ?? 0.0025
            ) {
                let fallback = ScannedPage(
                    pageIndex: rawPage.pageIndex,
                    paperSerial: rawPage.paperSerial,
                    surface: rawPage.surface,
                    cgImage: workingImage,
                    dpi: pageDPI,
                    doubleFeedDetected: rawPage.doubleFeedDetected,
                    platenBGLevel: rawPage.platenBGLevel
                )
                return .blank(orderIndex: orderIndex, fallbackPage: fallback)
            }
        }

        // Auto rotation (90° steps) by text orientation, before OCR so the text layer matches the page.
        if adjustments?.autoRotate == true {
            let rotation = Self.detectUprightRotation(workingImage, languages: options.ocrLanguages)
            if rotation != 0 {
                workingImage = Self.rotateQuarterTurns(workingImage, clockwiseDegrees: rotation)
            }
        }

        // Stage 4: Single-pass Apple Vision OCR on the cropped, deskewed, denoised image
        var recognizedBoxes: [RecognizedTextBox] = []
        if options.enableVisionOCR {
            recognizedBoxes = recognizeText(image: workingImage, languages: options.ocrLanguages)
        }

        // Stage 4b: Resolve 3-way automatic per-page color mode (`color24` / `grayscale8` / `mono1`)
        // after ISP and OCR so color banners stay RGB, shaded diagrams/photos become 8-bit DeviceGray,
        // and pure black-on-white text pages become crisp lossless 1-bit `/FlateDecode`.
        let effectiveFinalColorMode: ScanColorMode = {
            if configuredFinalMode == .autoColor {
                return Self.classifyPageColorMode(workingImage)
            }
            return configuredFinalMode
        }()
        if effectiveFinalColorMode == .grayscale8 && !Self.isGrayImage(workingImage) {
            workingImage = Self.convertToGray(workingImage)
        }

        // Stage 5: Lanczos-5 resampling to requested target DPI (e.g. 600 -> 1200 dpi) on continuous-tone data
        // BEFORE binarization so B&W strokes stay crisp 0/255 without gray Lanczos ringing.
        var finalDPI = max(DS785WConstants.minResolution, pageDPI)
        if let targetDPI, targetDPI >= DS785WConstants.minResolution, targetDPI != finalDPI {
            let scale = Double(targetDPI) / Double(finalDPI)
            workingImage = ESCI2Session.resampleLanczos(workingImage, scaleX: scale, scaleY: scale)
            finalDPI = targetDPI
        }

        // Stage 6: Sauvola-Pietikainen O(N) Adaptive Binarization + true 1-bit packing for lossless `/FlateDecode` PDF
        if effectiveFinalColorMode == .mono1 && workingImage.bitsPerComponent > 1 {
            let thresh = Double(scanParameters?.threshold ?? 128) / 255.0
            let binary8 = applyCleanBinarization(workingImage, threshold: thresh, dpi: finalDPI)
            workingImage = (routing.format == .jpegFolder) ? binary8 : Self.packOneBitMonochrome(binary8)
        }

        // Stage 7: Pre-encode output JPEG in parallel inside worker (1-bit mono stays lossless `/FlateDecode`, never JPEG).
        let preEncodedJPEG: Data? = {
            guard workingImage.bitsPerComponent > 1 else { return nil }
            let needsPDFJPEG = (routing.format == .searchablePDF && options.pdfJPEGCompressionQuality < 0.999)
            let needsFolderJPEG = (routing.format == .jpegFolder)
            guard needsPDFJPEG || needsFolderJPEG else { return nil }
            return Self.encodeJPEGData(
                workingImage,
                dpi: finalDPI,
                quality: options.pdfJPEGCompressionQuality,
                keepJFIF: needsFolderJPEG
            )
        }()

        let sortedBoxes = recognizedBoxes.sorted { a, b in
            if abs(a.normalizedRect.midY - b.normalizedRect.midY) > 0.018 {
                return a.normalizedRect.midY > b.normalizedRect.midY
            }
            return a.normalizedRect.minX < b.normalizedRect.minX
        }
        let fullText = sortedBoxes.map(\.text).joined(separator: "\n")

        // Keep only the compressed JPEG for finished pages: a lazily-decoded `CGImage` backed by the JPEG bytes
        // replaces the ~400 MB decoded 1200 dpi bitmap until PDF assembly (which embeds the bytes as `/DCTDecode`).
        let retainedImage: CGImage = {
            guard let jpeg = preEncodedJPEG,
                  let provider = CGDataProvider(data: jpeg as CFData),
                  let lazy = CGImage(jpegDataProviderSource: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent),
                  lazy.width == workingImage.width, lazy.height == workingImage.height else {
                return workingImage
            }
            return lazy
        }()

        return .processed(
            orderIndex: orderIndex,
            result: ProcessedPageResult(
                pageNumber: orderIndex,
                cgImage: retainedImage,
                dpi: finalDPI,
                textBoxes: sortedBoxes,
                fullText: fullText,
                preEncodedJPEGData: preEncodedJPEG
            )
        )
    }

    private func finalizeAndSave(
        outcomes: [PageWorkerOutcome],
        inputPageCount: Int,
        presetName: String,
        options: PostProcessingOptions,
        routing: OutputRoutingRule,
        onProgress: ((String) -> Void)?,
        onPageEvent: ((PipelineProgressEvent) -> Void)? = nil
    ) throws -> PipelineOutputSummary {
        let sortedOutcomes = outcomes.sorted { lhs, rhs in
            let lIdx: Int = {
                switch lhs {
                case let .blank(i, _): return i
                case let .processed(i, _): return i
                }
            }()
            let rIdx: Int = {
                switch rhs {
                case let .blank(i, _): return i
                case let .processed(i, _): return i
                }
            }()
            return lIdx < rIdx
        }

        var processedPages: [ProcessedPageResult] = []
        processedPages.reserveCapacity(sortedOutcomes.count)
        var skippedBlanks = 0
        var firstFallbackBlank: ScannedPage?

        for outcome in sortedOutcomes {
            switch outcome {
            case let .blank(_, fallback):
                skippedBlanks += 1
                if firstFallbackBlank == nil, let fallback {
                    firstFallbackBlank = fallback
                }
            case let .processed(_, res):
                processedPages.append(res.withPageNumber(processedPages.count + 1))
            }
        }

        // Keep at least 1 page if every single page was blank
        if processedPages.isEmpty, let first = firstFallbackBlank {
            processedPages.append(
                ProcessedPageResult(
                    pageNumber: 1,
                    cgImage: first.cgImage,
                    dpi: max(50, first.dpi),
                    textBoxes: [],
                    fullText: ""
                )
            )
            skippedBlanks = max(0, skippedBlanks - 1)
        }

        let extractedTitle = Self.extractSmartTitle(from: processedPages.first?.fullText ?? "")
        let outDir = routing.resolvedDirectoryURL
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

        let baseFilename = Self.buildBaseFilename(
            template: routing.filenameTemplate,
            presetName: presetName,
            ocrTitle: extractedTitle,
            pageCount: processedPages.count
        )

        onProgress?("최종 파일 생성 중 (\(routing.format.displayName))...")
        onPageEvent?(.writingOutput(pages: processedPages.count))
        let savedURLs = try writeOutputs(
            pages: processedPages,
            directory: outDir,
            baseName: baseFilename,
            format: routing.format,
            pdfJPEGQuality: options.pdfJPEGCompressionQuality,
            explicitOutputFilePath: routing.explicitOutputFilePath
        )

        var combinedPreview = ""
        combinedPreview.reserveCapacity(520)
        for p in processedPages where !p.fullText.isEmpty {
            if !combinedPreview.isEmpty { combinedPreview.append("\n") }
            let remaining = 500 - combinedPreview.count
            if remaining <= 0 { break }
            combinedPreview.append(contentsOf: p.fullText.prefix(remaining))
            if combinedPreview.count >= 500 { break }
        }

        return PipelineOutputSummary(
            savedURLs: savedURLs,
            primaryOutputPath: savedURLs.first?.path ?? outDir.path,
            inputPageCount: inputPageCount,
            keptPageCount: processedPages.count,
            skippedBlankPages: skippedBlanks,
            extractedTitle: extractedTitle,
            combinedTextPreview: combinedPreview
        )
    }

    // MARK: - Clean-Room Optical CIS Restoration & Document Image Processing Pipeline

    /// Clean-room SIMD optical restoration pipeline grounded in peer-reviewed imaging literature (zero proprietary lookup tables):
    /// 1. **Isolated Diffuse-Background Impulse Filter**: Smooths isolated CMOS/CIS dust & shot-noise specks inside bright paper
    ///    while preserving 100% of 1-pixel serif tips, punctuation, and halftone dots.
    /// 2. **$O(N)$ Self-Guided Edge-Preserving Filter** (*He, Sun & Tang, "Guided Image Filtering", IEEE TPAMI, 35(6):1397–1409, 2013*):
    ///    Uses local linear ridge regression $q_k = \mu_k + \frac{\sigma_k^2}{\sigma_k^2 + \epsilon}(I_k - \mu_k)$ via SIMD box/tent convolution
    ///    to suppress paper grain & DCT mosquito ripple without bilateral gradient-reversal or staircase artifacts.
    /// 3. **2D Retinex Illumination-Reflectance Decomposition & von Kries Chromatic Adaptation**
    ///    (*Land & McCann, JOSA 1971; Buchsbaum, J. Franklin Inst. 1980; Su, Lu & Tan, IJDAR 2010*):
    ///    Estimates the smooth 2D diffuse illumination surface $B_c(x,y)$ from local upper-quantile paper envelopes to remove
    ///    CIS LED lightguide unevenness, shallow-DOF paper-curl shading, warm/yellowish paper cast, and reverse-side bleed-through.
    /// 4. **Selfoc GRIN Lens Array MTF Restoration via Cubic-Weighted Adaptive Unsharp Masking**
    ///    (*Polesel, Ramponi & Mathews, "Image Enhancement via Adaptive Unsharp Masking", IEEE TIP, 9(3):505–510, 2000*):
    ///    Compensates 1:1 GRIN microlens + paper subsurface-scattering MTF loss using a nonlinear cubic detail-activity modulator
    ///    and Weber-Fechner highlight/shadow roll-off so strokes sharpen cleanly with zero background noise amplification or overshoot halos.
    public func developSensorRAWOnMac(
        _ rawImage: CGImage,
        dpi: Int,
        toneProfile: MacToneProfile,
        colorMode: ScanColorMode,
        unsharpIntensity: Double,
        extraBleedSuppression: Double = 0.0,
        whiteBorderPx: Int = 0
    ) -> CGImage {
        let w = rawImage.width
        let h = rawImage.height
        guard w > 4, h > 4 else { return rawImage }

        let rowBytes = w * 4
        let totalBytes = h * rowBytes
        // Every buffer below is fully overwritten, so skip the zero/255 fill (~140 MB memset per buffer at 600 dpi).
        var srcRGBA = [UInt8](unsafeUninitializedCapacity: totalBytes) { _, count in count = totalBytes }
        let sRGB = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue

        guard let inCtx = CGContext(
            data: &srcRGBA,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: rowBytes,
            space: sRGB,
            bitmapInfo: bitmapInfo
        ) else {
            return rawImage
        }
        inCtx.setBlendMode(.copy)
        inCtx.draw(rawImage, in: CGRect(x: 0, y: 0, width: w, height: h))

        // Row bands for multi-core execution (single-page latency matters for the last pages of a batch)
        let bandCount = max(1, min(h / 64, ProcessInfo.processInfo.activeProcessorCount * 2))
        @inline(__always) func bandRange(_ band: Int, _ lo: Int, _ hi: Int) -> Range<Int> {
            let span = hi - lo
            return (lo + span * band / bandCount)..<(lo + span * (band + 1) / bandCount)
        }

        // Stage 1: Isolated diffuse-background impulse despeckle (preserves every 1px hairline tip & dark halftone dot `<135`).
        // Allocate `despeckled` uninitialized instead of `var despeckled = srcRGBA` to avoid a ~140 MB single-threaded CoW copy.
        var despeckled: [UInt8]
        if min(w, h) >= 32 {
            despeckled = [UInt8](unsafeUninitializedCapacity: totalBytes) { _, count in count = totalBytes }
            srcRGBA.withUnsafeBufferPointer { srcPtr in
                despeckled.withUnsafeMutableBufferPointer { dstPtr in
                    guard let sBase = srcPtr.baseAddress, let dBase = dstPtr.baseAddress else { return }
                    // Copy top and bottom border rows once
                    dBase.update(from: sBase, count: rowBytes)
                    (dBase + (h - 1) * rowBytes).update(from: sBase + (h - 1) * rowBytes, count: rowBytes)

                    DispatchQueue.concurrentPerform(iterations: bandCount) { band in
                    for y in bandRange(band, 1, h - 1) {
                        let rPrev = (y - 1) * rowBytes
                        let rCurr = y * rowBytes
                        let rNext = (y + 1) * rowBytes
                        // Left & right border pixels
                        (dBase + rCurr).update(from: sBase + rCurr, count: 4)
                        (dBase + rCurr + (w - 1) * 4).update(from: sBase + rCurr + (w - 1) * 4, count: 4)

                        for x in 1..<(w - 1) {
                            let off = rCurr + x * 4
                            let xm = (x - 1) * 4
                            let xc = x * 4
                            let xp = (x + 1) * 4
                            for c in 0..<3 {
                                let center = sBase[off + c]
                                let n0 = sBase[rPrev + xm + c]
                                let n1 = sBase[rPrev + xc + c]
                                let n2 = sBase[rPrev + xp + c]
                                let n3 = sBase[rCurr + xm + c]
                                let n4 = sBase[rCurr + xp + c]
                                let n5 = sBase[rNext + xm + c]
                                let n6 = sBase[rNext + xc + c]
                                let n7 = sBase[rNext + xp + c]

                                let min1 = min(min(min(n0, n1), min(n2, n3)), min(min(n4, n5), min(n6, n7)))
                                let max1 = max(max(max(n0, n1), max(n2, n3)), max(max(n4, n5), max(n6, n7)))

                                if min1 >= 172 && center >= 135 && (Int(min1) - Int(center) >= 4 || Int(center) - Int(max1) >= 4) {
                                    let sum8 = Int(n0) + Int(n1) + Int(n2) + Int(n3) + Int(n4) + Int(n5) + Int(n6) + Int(n7)
                                    dBase[off + c] = UInt8((sum8 + 4) >> 3)
                                } else if Int(center) - Int(max1) >= 8 {
                                    dBase[off + c] = max1
                                } else {
                                    dBase[off + c] = center
                                }
                            }
                            dBase[off + 3] = 255
                        }
                    }
                    }
                }
            }
        } else {
            despeckled = srcRGBA
        }
        // Release `srcRGBA` immediately before allocating `meanRGBA` to minimize peak worker memory footprint!
        srcRGBA = []

        // Stage 2: Hardware SIMD `vImageTentConvolve_ARGB8888` local mean `mu_k` for He-Sun-Tang Guided Filter & GRIN PSF scale
        var meanRGBA = [UInt8](unsafeUninitializedCapacity: totalBytes) { _, count in count = totalBytes }
        let kernelSize: UInt32 = (dpi >= 500) ? 7 : 5
        despeckled.withUnsafeMutableBufferPointer { srcPtr in
            meanRGBA.withUnsafeMutableBufferPointer { dstPtr in
                guard let sBase = srcPtr.baseAddress, let dBase = dstPtr.baseAddress else { return }
                var vSrc = vImage_Buffer(data: sBase, height: vImagePixelCount(h), width: vImagePixelCount(w), rowBytes: rowBytes)
                var vDst = vImage_Buffer(data: dBase, height: vImagePixelCount(h), width: vImagePixelCount(w), rowBytes: rowBytes)
                _ = vImageTentConvolve_ARGB8888(
                    &vSrc,
                    &vDst,
                    nil,
                    0,
                    0,
                    kernelSize,
                    kernelSize,
                    nil,
                    vImage_Flags(kvImageEdgeExtend)
                )
            }
        }

        // Stage 3: 2D Spatial Illumination Envelope `B_c(x, y)` (Su, Lu & Tan 2010 + Retinex, Land & McCann 1971)
        let illuminationMesh: IlluminationGainMesh? = (toneProfile == .adaptiveWhitePaper)
            ? Self.estimateSpatialIlluminationMesh(rgba: despeckled, width: w, height: h, dpi: dpi, extraBleed: extraBleedSuppression)
            : nil
        let naturalGainFP: Int = (toneProfile == .faithfulNatural && extraBleedSuppression <= 0.01)
            ? Self.estimateNaturalPaperGain(rgba: despeckled, width: w, height: h)
            : 16384
        let reflectanceLUT = Self.buildReflectanceToneLUT(profile: toneProfile, extraBleedSuppression: extraBleedSuppression)

        // He, Sun & Tang (TPAMI 2013) regularization `epsilon` (variance units in 0..255^2)
        let guidedEpsilon: Int = {
            switch toneProfile {
            case .adaptiveWhitePaper: return 240 // sigma ~15.5: strong flat-paper shot/DCT suppression, crisp edge preservation
            case .documentBalanced:   return 150
            case .faithfulNatural:    return 75
            }
        }()

        // Polesel, Ramponi & Mathews (IEEE TIP 2000) cubic adaptive USM parameters
        let usmStrengthFP = Int((max(0.0, min(0.95, unsharpIntensity)) * 1.65 * 256.0).rounded())
        let usmNoiseGate = 6
        let usmMaxExcursion = 14

        let outCount = colorMode == .grayscale8 ? (w * h) : totalBytes
        guard let outRaw = malloc(outCount) else { return rawImage }
        let oBase = outRaw.assumingMemoryBound(to: UInt8.self)
        let isGray = (colorMode == .grayscale8)
        let columnTable = illuminationMesh?.columnTable(imageWidth: w)

        despeckled.withUnsafeBufferPointer { srcPtr in
            meanRGBA.withUnsafeBufferPointer { muPtr in
                reflectanceLUT.withUnsafeBufferPointer { lutPtr in
                    guard let sBase = srcPtr.baseAddress,
                          let mBase = muPtr.baseAddress,
                          let lut = lutPtr.baseAddress else { return }

                    DispatchQueue.concurrentPerform(iterations: bandCount) { band in
                        // Per-band scanline gain buffers (16384 = 1.0 identity, or gentle natural white-point gain)
                        var rowGainR = [Int](repeating: naturalGainFP, count: w)
                        var rowGainG = [Int](repeating: naturalGainFP, count: w)
                        var rowGainB = [Int](repeating: naturalGainFP, count: w)
                        var meshScratch = IlluminationGainMesh.RowScratch(cols: illuminationMesh?.cols ?? 1)

                        for y in bandRange(band, 0, h) {
                            if let mesh = illuminationMesh, let table = columnTable {
                                mesh.interpolateRowGains(
                                    y: y,
                                    imageHeight: h,
                                    table: table,
                                    scratch: &meshScratch,
                                    gainR: &rowGainR,
                                    gainG: &rowGainG,
                                    gainB: &rowGainB
                                )
                            }
                            let rCurr = y * rowBytes
                            let rUp = max(0, y - 1) * rowBytes
                            let rDn = min(h - 1, y + 1) * rowBytes

                            for x in 0..<w {
                                let off = rCurr + x * 4
                                let sr = Int(sBase[off])
                                let sg = Int(sBase[off + 1])
                                let sb = Int(sBase[off + 2])
                                let mr = Int(mBase[off])
                                let mg = Int(mBase[off + 1])
                                let mb = Int(mBase[off + 2])

                                // He, Sun & Tang (TPAMI 2013): 5-point local spatial variance `sigma_k^2` around `mu_k`
                                let xL = max(0, x - 1) * 4
                                let xR = min(w - 1, x + 1) * 4
                                let xC = x * 4
                                let sY = (77 * sr + 150 * sg + 29 * sb) >> 8
                                let mY = (77 * mr + 150 * mg + 29 * mb) >> 8
                                let lY = (77 * Int(sBase[rCurr + xL]) + 150 * Int(sBase[rCurr + xL + 1]) + 29 * Int(sBase[rCurr + xL + 2])) >> 8
                                let rY = (77 * Int(sBase[rCurr + xR]) + 150 * Int(sBase[rCurr + xR + 1]) + 29 * Int(sBase[rCurr + xR + 2])) >> 8
                                let uY = (77 * Int(sBase[rUp + xC])   + 150 * Int(sBase[rUp + xC + 1])   + 29 * Int(sBase[rUp + xC + 2])) >> 8
                                let dY = (77 * Int(sBase[rDn + xC])   + 150 * Int(sBase[rDn + xC + 1])   + 29 * Int(sBase[rDn + xC + 2])) >> 8

                                let d0 = sY - mY, d1 = lY - mY, d2 = rY - mY, d3 = uY - mY, d4 = dY - mY
                                let chromaVar = max(abs(sr - mr), max(abs(sg - mg), abs(sb - mb)))
                                let sigmaSq = max(chromaVar * chromaVar, (2 * d0 * d0 + d1 * d1 + d2 * d2 + d3 * d3 + d4 * d4) / 6)

                                // Closed-form Guided Filter gain `a_k = sigma_k^2 / (sigma_k^2 + epsilon)` in [0..256]
                                let aFP = (sigmaSq * 256) / max(1, sigmaSq + guidedEpsilon)
                                let qR = mr + (((sr - mr) * aFP + 128) >> 8)
                                let qG = mg + (((sg - mg) * aFP + 128) >> 8)
                                let qB = mb + (((sb - mb) * aFP + 128) >> 8)

                                // 2D Retinex / von Kries local diffuse reflectance normalization (`I_c * gain_c(x,y) >> 14`)
                                let gR = rowGainR[x]
                                let gG = rowGainG[x]
                                let gB = rowGainB[x]
                                let normR = max(0, min(255, (qR * gR + 8192) >> 14))
                                let normG = max(0, min(255, (qG * gG + 8192) >> 14))
                                let normB = max(0, min(255, (qB * gB + 8192) >> 14))

                                var tr = Int(lut[normR])
                                var tg = Int(lut[normG])
                                var tb = Int(lut[normB])

                                // Stage 4: Polesel, Ramponi & Mathews (IEEE TIP 2000) Cubic-Weighted Adaptive USM
                                if usmStrengthFP > 0 && sigmaSq > usmNoiseGate * usmNoiseGate {
                                    let curLuma = (77 * tr + 150 * tg + 29 * tb + 128) >> 8
                                    // Weber-Fechner perceptual highlight/shadow roll-off (zero haloing on bright paper & deep ink)
                                    let wLuma: Int
                                    if curLuma >= 250 || curLuma <= 2 {
                                        wLuma = 0
                                    } else if curLuma > 228 {
                                        wLuma = ((250 - curLuma) * 256) / 22
                                    } else if curLuma < 24 {
                                        wLuma = ((curLuma - 2) * 256) / 22
                                    } else {
                                        wLuma = 256
                                    }

                                    if wLuma > 0 {
                                        let muNormR = Int(lut[max(0, min(255, (mr * gR + 8192) >> 14))])
                                        let muNormG = Int(lut[max(0, min(255, (mg * gG + 8192) >> 14))])
                                        let muNormB = Int(lut[max(0, min(255, (mb * gB + 8192) >> 14))])
                                        let muLuma = (77 * muNormR + 150 * muNormG + 29 * muNormB + 128) >> 8
                                        let detail = curLuma - muLuma
                                        let absDetail = abs(detail)
                                        if absDetail > usmNoiseGate {
                                            // Cubic activity modulator: peaks on medium-contrast GRIN-blurred strokes, tapers on max steps
                                            let zFP = min(256, ((absDetail - usmNoiseGate) * 256) / 42)
                                            let wCubicFP = (zFP * (512 - ((zFP * 166) >> 8))) >> 8 // ~ [0..346] smooth bell
                                            let rawDelta = ((((absDetail - usmNoiseGate) * usmStrengthFP) >> 8) * wCubicFP >> 8) * wLuma >> 8
                                            let clampedDelta = min(usmMaxExcursion, rawDelta)
                                            let signedDelta = (detail > 0) ? clampedDelta : -clampedDelta
                                            tr = max(0, min(255, tr + signedDelta))
                                            tg = max(0, min(255, tg + signedDelta))
                                            tb = max(0, min(255, tb + signedDelta))
                                        }
                                    }
                                }

                                if isGray {
                                    // ITU-R BT.601 / CIE photopic luminance
                                    oBase[y * w + x] = UInt8(clamping: (77 * tr + 150 * tg + 29 * tb + 128) >> 8)
                                } else {
                                    oBase[off] = UInt8(tr)
                                    oBase[off + 1] = UInt8(tg)
                                    oBase[off + 2] = UInt8(tb)
                                    oBase[off + 3] = 255
                                }
                            }
                        }
                        }

                        // Fused border polish: paint a clean white frame (replaces a separate full-frame redraw)
                        let b = max(0, min(whiteBorderPx, min(w, h) / 48))
                        if b > 0 {
                            let bpp = isGray ? 1 : 4
                            let rowStride = w * bpp
                            for y in 0..<h {
                                let row = oBase + y * rowStride
                                if y < b || y >= h - b {
                                    row.update(repeating: 255, count: rowStride)
                                } else {
                                    row.update(repeating: 255, count: b * bpp)
                                    (row + (w - b) * bpp).update(repeating: 255, count: b * bpp)
                                }
                            }
                        }
                }
            }
        }
        // Release intermediate 140 MB buffers immediately and wrap `outRaw` zero-copy into CGImage!
        despeckled = []
        meanRGBA = []

        guard let provider = CGDataProvider(
            dataInfo: nil,
            data: outRaw,
            size: outCount,
            releaseData: { _, data, _ in free(UnsafeMutableRawPointer(mutating: data)) }
        ) else {
            free(outRaw)
            return rawImage
        }

        if isGray {
            return CGImage(
                width: w,
                height: h,
                bitsPerComponent: 8,
                bitsPerPixel: 8,
                bytesPerRow: w,
                space: CGColorSpaceCreateDeviceGray(),
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                provider: provider,
                decode: nil,
                shouldInterpolate: true,
                intent: .defaultIntent
            ) ?? rawImage
        } else {
            return CGImage(
                width: w,
                height: h,
                bitsPerComponent: 8,
                bitsPerPixel: 32,
                bytesPerRow: rowBytes,
                space: sRGB,
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue),
                provider: provider,
                decode: nil,
                shouldInterpolate: true,
                intent: .defaultIntent
            ) ?? rawImage
        }
    }

    /// Coarse 2D spatial reciprocal illumination mesh (`16384 = 1.0`) for Retinex / Su-Lu-Tan background normalization.
    private struct IlluminationGainMesh {
        let cols: Int
        let rows: Int
        let gainR: [Int]
        let gainG: [Int]
        let gainB: [Int]

        struct ColumnTable {
            let x0: [Int32]
            let x1: [Int32]
            let wx: [Int32]
        }

        struct RowScratch {
            var r: [Int]
            var g: [Int]
            var b: [Int]
            init(cols: Int) {
                r = [Int](repeating: 16384, count: max(1, cols))
                g = r
                b = r
            }
        }

        /// Horizontal bilinear taps depend only on the column, so they are computed once per image instead of per row.
        func columnTable(imageWidth: Int) -> ColumnTable {
            var x0s = [Int32](repeating: 0, count: imageWidth)
            var x1s = [Int32](repeating: 0, count: imageWidth)
            var wxs = [Int32](repeating: 0, count: imageWidth)
            let invW = Double(cols) / Double(max(1, imageWidth))
            for x in 0..<imageWidth {
                let fx = (Double(x) + 0.5) * invW - 0.5
                let x0 = max(0, min(cols - 1, Int(floor(fx))))
                x0s[x] = Int32(x0)
                x1s[x] = Int32(max(0, min(cols - 1, x0 + 1)))
                wxs[x] = Int32(max(0, min(256, Int(((fx - floor(fx)) * 256.0).rounded()))))
            }
            return ColumnTable(x0: x0s, x1: x1s, wx: wxs)
        }

        func interpolateRowGains(
            y: Int,
            imageHeight: Int,
            table: ColumnTable,
            scratch: inout RowScratch,
            gainR outR: inout [Int],
            gainG outG: inout [Int],
            gainB outB: inout [Int]
        ) {
            let fy = (Double(y) + 0.5) * Double(rows) / Double(max(1, imageHeight)) - 0.5
            let y0 = max(0, min(rows - 1, Int(floor(fy))))
            let y1 = max(0, min(rows - 1, y0 + 1))
            let wy = max(0, min(256, Int(((fy - floor(fy)) * 256.0).rounded())))
            let wyInv = 256 - wy

            for c in 0..<cols {
                let i0 = y0 * cols + c
                let i1 = y1 * cols + c
                scratch.r[c] = (gainR[i0] * wyInv + gainR[i1] * wy + 128) >> 8
                scratch.g[c] = (gainG[i0] * wyInv + gainG[i1] * wy + 128) >> 8
                scratch.b[c] = (gainB[i0] * wyInv + gainB[i1] * wy + 128) >> 8
            }

            for x in 0..<table.x0.count {
                let x0 = Int(table.x0[x])
                let x1 = Int(table.x1[x])
                let wx = Int(table.wx[x])
                let wxInv = 256 - wx
                outR[x] = (scratch.r[x0] * wxInv + scratch.r[x1] * wx + 128) >> 8
                outG[x] = (scratch.g[x0] * wxInv + scratch.g[x1] * wx + 128) >> 8
                outB[x] = (scratch.b[x0] * wxInv + scratch.b[x1] * wx + 128) >> 8
            }
        }
    }

    /// Estimates the 2D diffuse illumination & paper-reflectance envelope $B_c(u, v)$ across a coarse spatial grid
    /// (*Su, Lu & Tan, IJDAR 2010; Land & McCann, JOSA 1971; Buchsbaum, J. Franklin Inst. 1980*).
    private static func estimateSpatialIlluminationMesh(
        rgba: [UInt8],
        width: Int,
        height: Int,
        dpi: Int,
        extraBleed: Double
    ) -> IlluminationGainMesh? {
        guard width >= 32, height >= 32 else { return nil }
        let targetTilePx = max(24, dpi / 4) // ~6.3mm spatial illumination cell
        let cols = max(3, min(24, width / targetTilePx))
        let rows = max(3, min(32, height / targetTilePx))
        let cellCount = cols * rows

        var envR = [Int](repeating: 0, count: cellCount)
        var envG = [Int](repeating: 0, count: cellCount)
        var envB = [Int](repeating: 0, count: cellCount)
        var valid = [Bool](repeating: false, count: cellCount)

        var validRs: [Int] = []
        var validGs: [Int] = []
        var validBs: [Int] = []
        let rowBytes = width * 4

        rgba.withUnsafeBufferPointer { ptr in
            guard let base = ptr.baseAddress else { return }
            var rs = [UInt8]()
            var gs = [UInt8]()
            var bs = [UInt8]()
            var ys = [UInt8]()
            rs.reserveCapacity(80); gs.reserveCapacity(80); bs.reserveCapacity(80); ys.reserveCapacity(80)

            for gy in 0..<rows {
                let y0 = (gy * height) / rows
                let y1 = max(y0 + 1, ((gy + 1) * height) / rows)
                let syStep = max(1, (y1 - y0) / 8)
                for gx in 0..<cols {
                    let x0 = (gx * width) / cols
                    let x1 = max(x0 + 1, ((gx + 1) * width) / cols)
                    let sxStep = max(1, (x1 - x0) / 8)
                    rs.removeAll(keepingCapacity: true)
                    gs.removeAll(keepingCapacity: true)
                    bs.removeAll(keepingCapacity: true)
                    ys.removeAll(keepingCapacity: true)

                    var sy = y0
                    while sy < y1 {
                        let rOff = sy * rowBytes
                        var sx = x0
                        while sx < x1 {
                            let p = rOff + sx * 4
                            let r = base[p], g = base[p + 1], b = base[p + 2]
                            rs.append(r); gs.append(g); bs.append(b)
                            ys.append(UInt8(clamping: (77 * Int(r) + 150 * Int(g) + 29 * Int(b) + 128) >> 8))
                            sx += sxStep
                        }
                        sy += syStep
                    }
                    guard ys.count >= 4 else { continue }
                    rs.sort(); gs.sort(); bs.sort(); ys.sort()
                    let p85Idx = min(ys.count - 1, (ys.count * 85) / 100)
                    let p85Y = Int(ys[p85Idx])
                    let cellIdx = gy * cols + gx
                    let pr = Int(rs[p85Idx]), pg = Int(gs[p85Idx]), pb = Int(bs[p85Idx])
                    let pChroma = max(pr, max(pg, pb)) - min(pr, min(pg, pb))
                    // Require neutral-to-warm bright paper (reject colored chapter banners like olive-gold PART headers).
                    if p85Y >= 185 && pChroma <= 34 {
                        envR[cellIdx] = pr
                        envG[cellIdx] = pg
                        envB[cellIdx] = pb
                        valid[cellIdx] = true
                        validRs.append(pr); validGs.append(pg); validBs.append(pb)
                    }
                }
            }
        }

        // Only normalize when at least 18% of spatial cells contain diffuse light paper background
        guard validRs.count * 100 >= cellCount * 18, !validRs.isEmpty else { return nil }

        // Reject localized step-darkened gray diagram boxes surrounded by bright white paper so their shading
        // is preserved (smooth page-curl gradients vary gradually across adjacent 6mm cells and are untouched).
        if cols >= 5 && rows >= 4 {
            var cellY = [Int](repeating: 0, count: cellCount)
            var sortedValidYs: [Int] = []
            sortedValidYs.reserveCapacity(validRs.count)
            for i in 0..<cellCount where valid[i] {
                let yv = (77 * envR[i] + 150 * envG[i] + 29 * envB[i] + 128) >> 8
                cellY[i] = yv
                sortedValidYs.append(yv)
            }
            sortedValidYs.sort()
            let brightPaperY = sortedValidYs[min(sortedValidYs.count - 1, (sortedValidYs.count * 80) / 100)]
            var toReject: [Int] = []
            for gy in 0..<rows {
                for gx in 0..<cols {
                    let idx = gy * cols + gx
                    guard valid[idx], cellY[idx] <= brightPaperY - 20 else { continue }
                    var hasBrightStepNeighbor = false
                    outer: for dy in -1...1 {
                        let ny = gy + dy
                        guard ny >= 0 && ny < rows else { continue }
                        for dx in -1...1 {
                            if dx == 0 && dy == 0 { continue }
                            let nx = gx + dx
                            guard nx >= 0 && nx < cols else { continue }
                            let nIdx = ny * cols + nx
                            if valid[nIdx], cellY[nIdx] - cellY[idx] >= 12 {
                                hasBrightStepNeighbor = true
                                break outer
                            }
                        }
                    }
                    if hasBrightStepNeighbor {
                        toReject.append(idx)
                    }
                }
            }
            if !toReject.isEmpty, (validRs.count - toReject.count) * 100 >= cellCount * 15 {
                for idx in toReject { valid[idx] = false }
            }
        }

        validRs.sort(); validGs.sort(); validBs.sort()
        let fallbackR = validRs[validRs.count / 2]
        let fallbackG = validGs[validGs.count / 2]
        let fallbackB = validBs[validBs.count / 2]

        // Propagate smooth paper illumination across any dark graphic/photo cells (morphological fill)
        for _ in 0..<4 {
            var changed = false
            var nextValid = valid
            for gy in 0..<rows {
                for gx in 0..<cols {
                    let idx = gy * cols + gx
                    guard !valid[idx] else { continue }
                    var sr = 0, sg = 0, sb = 0, cnt = 0
                    for dy in -1...1 {
                        let ny = gy + dy
                        guard ny >= 0 && ny < rows else { continue }
                        for dx in -1...1 {
                            let nx = gx + dx
                            guard nx >= 0 && nx < cols else { continue }
                            let nIdx = ny * cols + nx
                            if valid[nIdx] {
                                sr += envR[nIdx]; sg += envG[nIdx]; sb += envB[nIdx]; cnt += 1
                            }
                        }
                    }
                    if cnt > 0 {
                        envR[idx] = sr / cnt; envG[idx] = sg / cnt; envB[idx] = sb / cnt
                        nextValid[idx] = true
                        changed = true
                    }
                }
            }
            valid = nextValid
            if !changed { break }
        }
        for i in 0..<cellCount where !valid[i] {
            envR[i] = fallbackR; envG[i] = fallbackG; envB[i] = fallbackB
        }

        // Smooth illumination surface with two 3x3 Gaussian passes so local text density never perturbs `B_c(x,y)`
        func smoothGrid(_ grid: inout [Int]) {
            var tmp = grid
            for _ in 0..<2 {
                for gy in 0..<rows {
                    for gx in 0..<cols {
                        var sum = 0, wSum = 0
                        for dy in -1...1 {
                            let ny = max(0, min(rows - 1, gy + dy))
                            let wy = (dy == 0) ? 2 : 1
                            for dx in -1...1 {
                                let nx = max(0, min(cols - 1, gx + dx))
                                let w = wy * ((dx == 0) ? 2 : 1)
                                sum += grid[ny * cols + nx] * w
                                wSum += w
                            }
                        }
                        tmp[gy * cols + gx] = (sum + wSum / 2) / wSum
                    }
                }
                grid = tmp
            }
        }
        smoothGrid(&envR)
        smoothGrid(&envG)
        smoothGrid(&envB)

        // Convert `B_c(gx, gy)` to reciprocal 14-bit gain `255 * 16384 / knee_c`
        let bleed = max(0.0, min(1.0, extraBleed))
        let headroom = Int((6.0 + bleed * 26.0).rounded())
        var gR = [Int](repeating: 16384, count: cellCount)
        var gG = [Int](repeating: 16384, count: cellCount)
        var gB = [Int](repeating: 16384, count: cellCount)
        for i in 0..<cellCount {
            let kr = max(168, min(238, envR[i] - headroom))
            let kg = max(168, min(238, envG[i] - headroom))
            let kb = max(168, min(238, envB[i] - headroom))
            gR[i] = (255 * 16384) / kr
            gG[i] = (255 * 16384) / kg
            gB[i] = (255 * 16384) / kb
        }

        return IlluminationGainMesh(cols: cols, rows: rows, gainR: gR, gainG: gG, gainB: gB)
    }

    /// Estimates a gentle, uniform white-point lift (`16384 = 1.0`, capped at `1.10x`) for `.faithfulNatural`
    /// so neutral white CIS paper (~228..236 under `#SIE ON`) lands at crisp natural paper white (~249)
    /// without bleaching warm/cream paper (`chroma > 18`), light-gray diagram fills, or photographs.
    private static func estimateNaturalPaperGain(
        rgba: [UInt8],
        width: Int,
        height: Int
    ) -> Int {
        guard width >= 32, height >= 32 else { return 16384 }
        let cols = 8
        let rows = 10
        let totalCells = cols * rows
        let xStart = width / 10
        let xEnd = max(xStart + cols, width - width / 10)
        let yStart = height / 10
        let yEnd = max(yStart + rows, height - height / 10)
        let spanW = xEnd - xStart
        let spanH = yEnd - yStart
        let rowBytes = width * 4

        var neutralPaperYs: [Int] = []
        neutralPaperYs.reserveCapacity(totalCells)

        rgba.withUnsafeBufferPointer { ptr in
            guard let base = ptr.baseAddress else { return }
            var rs = [UInt8](), gs = [UInt8](), bs = [UInt8](), ys = [UInt8]()
            rs.reserveCapacity(80); gs.reserveCapacity(80); bs.reserveCapacity(80); ys.reserveCapacity(80)

            for gy in 0..<rows {
                let y0 = yStart + (gy * spanH) / rows
                let y1 = max(y0 + 1, yStart + ((gy + 1) * spanH) / rows)
                let syStep = max(1, (y1 - y0) / 8)
                for gx in 0..<cols {
                    let x0 = xStart + (gx * spanW) / cols
                    let x1 = max(x0 + 1, xStart + ((gx + 1) * spanW) / cols)
                    let sxStep = max(1, (x1 - x0) / 8)
                    rs.removeAll(keepingCapacity: true)
                    gs.removeAll(keepingCapacity: true)
                    bs.removeAll(keepingCapacity: true)
                    ys.removeAll(keepingCapacity: true)

                    var sy = y0
                    while sy < y1 {
                        let rOff = sy * rowBytes
                        var sx = x0
                        while sx < x1 {
                            let p = rOff + sx * 4
                            let r = base[p], g = base[p + 1], b = base[p + 2]
                            rs.append(r); gs.append(g); bs.append(b)
                            ys.append(UInt8(clamping: (77 * Int(r) + 150 * Int(g) + 29 * Int(b) + 128) >> 8))
                            sx += sxStep
                        }
                        sy += syStep
                    }
                    guard ys.count >= 4 else { continue }
                    rs.sort(); gs.sort(); bs.sort(); ys.sort()
                    let p85Idx = min(ys.count - 1, (ys.count * 85) / 100)
                    let p85Y = Int(ys[p85Idx])
                    let pr = Int(rs[p85Idx]), pg = Int(gs[p85Idx]), pb = Int(bs[p85Idx])
                    let chroma = max(pr, max(pg, pb)) - min(pr, min(pg, pb))
                    if p85Y >= 206 && p85Y <= 246 && chroma <= 18 {
                        neutralPaperYs.append(p85Y)
                    }
                }
            }
        }

        guard neutralPaperYs.count * 100 >= totalCells * 22, !neutralPaperYs.isEmpty else {
            return 16384
        }
        neutralPaperYs.sort()
        let medianY = neutralPaperYs[neutralPaperYs.count / 2]
        let gainFP = (249 * 16384) / max(206, medianY)
        return max(16384, min(18022, gainFP))
    }

    private static func buildReflectanceToneLUT(
        profile: MacToneProfile,
        extraBleedSuppression: Double
    ) -> [UInt8] {
        var lut = [UInt8](repeating: 0, count: 256)
        let bleed = max(0.0, min(1.0, extraBleedSuppression))
        for i in 0..<256 {
            let x = Double(i) / 255.0
            let y: Double
            switch profile {
            case .faithfulNatural:
                if bleed > 0.01 {
                    let whitePoint = max(0.88, 1.0 - bleed * 0.10)
                    let blackPoint = bleed * 0.04
                    y = max(0.0, min(1.0, (x - blackPoint) / max(0.1, whitePoint - blackPoint)))
                } else {
                    let blackPoint = 0.024
                    y = max(0.0, min(1.0, (x - blackPoint) / (1.0 - blackPoint)))
                }

            case .documentBalanced:
                // Preserves subtle pencil/stamp tones (~220/255 -> ~235/255 < 250) while gently cleaning >=244 highlights
                let blackKnee = 0.04 + bleed * 0.03
                let whiteKnee = max(0.86, 0.955 - bleed * 0.07)
                let t = max(0.0, min(1.0, (x - blackKnee) / max(0.1, whiteKnee - blackKnee)))
                let s = t * t * (3.0 - 2.0 * t)
                y = 0.70 * t + 0.30 * s

            case .adaptiveWhitePaper:
                // Applied AFTER 2D Retinex diffuse illumination division (`r_c = I_c / W_c(x,y)`):
                // maps normalized diffuse paper cleanly to 1.0 white while preserving light-gray textbook boxes at standard.
                let blackKnee = 0.082 + bleed * 0.038
                let whiteKnee = max(0.940, 0.980 - bleed * 0.055)
                let t = max(0.0, min(1.0, (x - blackKnee) / max(0.1, whiteKnee - blackKnee)))
                let s = t * t * (3.0 - 2.0 * t)
                y = 0.58 * t + 0.42 * s
            }
            lut[i] = UInt8(max(0, min(255, Int((y * 255.0).rounded()))))
        }
        return lut
    }

    /// Sauvola & Pietikäinen (*"Adaptive document image binarization", Pattern Recognition, 33(2):225–236, 2000*):
    /// $O(N)$ integral-image local mean & variance thresholding $T(x,y) = \mu(x,y)[1 + k(\frac{s(x,y)}{R} - 1)]$,
    /// preserving thin strokes under uneven lighting or shaded table cells where global thresholding fails.
    public func applyCleanBinarization(_ image: CGImage, threshold: Double, dpi: Int = 300) -> CGImage {
        let w = image.width
        let h = image.height
        guard w >= 8, h >= 8 else { return image }

        var gray = [UInt8](repeating: 255, count: w * h)
        guard let ctx = CGContext(
            data: &gray,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: w,
            space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGImageAlphaInfo.none.rawValue
        ) else {
            return image
        }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))

        let radius = max(7, min(64, dpi / 24))
        // Allow user `threshold` slider (default 0.50 -> k=0.20) to tune Sauvola sensitivity smoothly
        let k = max(0.08, min(0.38, 0.36 - (threshold - 0.30) * 0.40))
        let invR = 1.0 / 128.0

        // Sliding-window column sums of `I` and `I^2` (O(width) memory instead of two full-page Int64 integral
        // images, ~560 MB at 600 dpi). The output row `y` only depends on source rows `y-r ... y+r`, which are kept
        // intact because thresholded rows are written to a separate small ring buffer and flushed `r+1` rows later.
        let iw = w + 1
        var colSum = [Int64](repeating: 0, count: w)
        var colSq = [Int64](repeating: 0, count: w)
        var prefSum = [Int64](repeating: 0, count: iw)
        var prefSq = [Int64](repeating: 0, count: iw)
        let ringRows = radius + 1
        var ring = [UInt8](repeating: 255, count: ringRows * w)

        @inline(__always) func addRow(_ y: Int, _ sign: Int64) {
            let base = y * w
            for x in 0..<w {
                let v = Int64(gray[base + x])
                colSum[x] += sign * v
                colSq[x] += sign * v * v
            }
        }

        // Prime the window with rows 0...radius-1
        for y in 0..<min(h, radius) { addRow(y, 1) }

        for y in 0..<h {
            // Window rows: [y - radius, y + radius]
            let enter = y + radius
            if enter < h { addRow(enter, 1) }
            let leave = y - radius - 1
            if leave >= 0 { addRow(leave, -1) }
            let rowCount = Int64(min(h, y + radius + 1) - max(0, y - radius))

            for x in 0..<w {
                prefSum[x + 1] = prefSum[x] + colSum[x]
                prefSq[x + 1] = prefSq[x] + colSq[x]
            }

            let gRow = y * w
            let ringBase = (y % ringRows) * w
            // Flush the thresholded row that just left every future window
            if y >= ringRows {
                let flushY = y - ringRows
                let flushBase = (flushY % ringRows) * w
                for x in 0..<w { gray[flushY * w + x] = ring[flushBase + x] }
            }
            if dpi >= 800 {
                // At >=800 dpi (radius >= 33 px, window >= 67x67), localT varies negligibly between adjacent columns;
                // compute localT every 2 pixels while testing each pixel at full resolution.
                var x = 0
                while x < w {
                    let x0 = max(0, x - radius)
                    let x1 = min(w, x + radius + 1)
                    let area = Double(Int64(x1 - x0) * rowCount)
                    let s = Double(prefSum[x1] - prefSum[x0])
                    let sq = Double(prefSq[x1] - prefSq[x0])
                    let mean = s / area
                    let variance = max(0.0, (sq / area) - mean * mean)
                    let localT = mean * (1.0 + k * (sqrt(variance) * invR - 1.0))
                    ring[ringBase + x] = (Double(gray[gRow + x]) < localT) ? 0 : 255
                    if x + 1 < w {
                        ring[ringBase + x + 1] = (Double(gray[gRow + x + 1]) < localT) ? 0 : 255
                    }
                    x += 2
                }
            } else {
                for x in 0..<w {
                    let x0 = max(0, x - radius)
                    let x1 = min(w, x + radius + 1)
                    let area = Double(Int64(x1 - x0) * rowCount)
                    let s = Double(prefSum[x1] - prefSum[x0])
                    let sq = Double(prefSq[x1] - prefSq[x0])
                    let mean = s / area
                    let variance = max(0.0, (sq / area) - mean * mean)
                    let localT = mean * (1.0 + k * (sqrt(variance) * invR - 1.0))
                    ring[ringBase + x] = (Double(gray[gRow + x]) < localT) ? 0 : 255
                }
            }
        }
        // Flush the remaining buffered rows
        for flushY in max(0, h - ringRows)..<h {
            let flushBase = (flushY % ringRows) * w
            for x in 0..<w { gray[flushY * w + x] = ring[flushBase + x] }
        }
        return ctx.makeImage() ?? image
    }

    /// Packs a binary (0/255) grayscale image into a true 1-bit/pixel `DeviceGray` `CGImage` (`MSB first`),
    /// reducing RAM 8× and allowing `CGPDFContext` to embed 100% lossless `/FlateDecode` bitmaps (~15×–200× smaller than 8-bit JPEG).
    public static func packOneBitMonochrome(_ image: CGImage) -> CGImage {
        if image.bitsPerComponent == 1 && image.bitsPerPixel == 1 { return image }
        let w = image.width, h = image.height
        guard w > 0, h > 0 else { return image }

        var gray = [UInt8](unsafeUninitializedCapacity: w * h) { _, n in n = w * h }
        guard let ctx = CGContext(
            data: &gray, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
        ) else {
            return image
        }
        ctx.setBlendMode(.copy)
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))

        let bpr = (w + 7) >> 3
        let outBytes = bpr * h
        guard let rawBits = malloc(outBytes) else { return image }
        let dst = rawBits.assumingMemoryBound(to: UInt8.self)
        gray.withUnsafeBufferPointer { srcPtr in
            guard let src = srcPtr.baseAddress else { return }
            let bandCount = max(1, min(h / 128, ProcessInfo.processInfo.activeProcessorCount))
            DispatchQueue.concurrentPerform(iterations: bandCount) { band in
                let y0 = h * band / bandCount
                let y1 = h * (band + 1) / bandCount
                for y in y0..<y1 {
                    let sRow = src + y * w
                    let dRow = dst + y * bpr
                    var bx = 0
                    var x = 0
                    while x + 8 <= w {
                        var byte: UInt8 = 0
                        if sRow[x]     >= 128 { byte |= 0x80 }
                        if sRow[x + 1] >= 128 { byte |= 0x40 }
                        if sRow[x + 2] >= 128 { byte |= 0x20 }
                        if sRow[x + 3] >= 128 { byte |= 0x10 }
                        if sRow[x + 4] >= 128 { byte |= 0x08 }
                        if sRow[x + 5] >= 128 { byte |= 0x04 }
                        if sRow[x + 6] >= 128 { byte |= 0x02 }
                        if sRow[x + 7] >= 128 { byte |= 0x01 }
                        dRow[bx] = byte
                        bx += 1
                        x += 8
                    }
                    if x < w {
                        var byte: UInt8 = 0
                        var mask: UInt8 = 0x80
                        while x < w {
                            if sRow[x] >= 128 { byte |= mask }
                            mask >>= 1
                            x += 1
                        }
                        dRow[bx] = byte
                    }
                }
            }
        }

        guard let provider = CGDataProvider(
            dataInfo: nil,
            data: rawBits,
            size: outBytes,
            releaseData: { _, data, _ in free(UnsafeMutableRawPointer(mutating: data)) }
        ), let packed = CGImage(
            width: w,
            height: h,
            bitsPerComponent: 1,
            bitsPerPixel: 1,
            bytesPerRow: bpr,
            space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        ) else {
            free(rawBits)
            return image
        }
        return packed
    }

    // MARK: - Blank Page & Sheet Reflectance Statistics

    /// Area-averaged modal reflectance & outlier blank-page detector:
    /// Downsamples via box/area integration to `96x96` (`~50dpi` equivalent), excludes the outer `4%` border margin,
    /// estimates the sheet's dominant diffuse reflectance mode, and verifies both low global variance and near-zero
    /// dark/bright content outliers relative to the paper substrate.
    public static func isBlankPage(_ image: CGImage, stdDevThreshold: Double = 0.010, outlierRatio maxOutlierRatio: Double = 0.0025) -> Bool {
        let sampleSize = 96
        var pixels = [UInt8](repeating: 255, count: sampleSize * sampleSize)
        guard let ctx = CGContext(
            data: &pixels,
            width: sampleSize,
            height: sampleSize,
            bitsPerComponent: 8,
            bytesPerRow: sampleSize,
            space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGImageAlphaInfo.none.rawValue
        ) else {
            return false
        }
        ctx.interpolationQuality = .medium
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: sampleSize, height: sampleSize))

        // Ignore outer ~4% perimeter so minor edge bevels never trigger false content hits
        let margin = 4
        let innerCount = (sampleSize - 2 * margin) * (sampleSize - 2 * margin)

        var hist = [Int](repeating: 0, count: 64) // 4-level bins
        var sum = 0.0
        var sumSq = 0.0
        var samples: [UInt8] = []
        samples.reserveCapacity(innerCount)

        for y in margin..<(sampleSize - margin) {
            let row = y * sampleSize
            for x in margin..<(sampleSize - margin) {
                let p = pixels[row + x]
                samples.append(p)
                hist[Int(p) >> 2] += 1
                let v = Double(p) / 255.0
                sum += v
                sumSq += v * v
            }
        }

        // Paper substrate mode must represent bright reflective media (`>= 180`)
        var peakBin = 0
        var peakVotes = -1
        for b in 0..<64 {
            let prev = b > 0 ? hist[b - 1] : 0
            let next = b < 63 ? hist[b + 1] : 0
            let votes = prev + 2 * hist[b] + next
            if votes >= peakVotes {
                peakVotes = votes
                peakBin = b
            }
        }
        let baseLuma = peakBin * 4 + 2
        guard baseLuma >= 180 else { return false }

        // Count dark/light ink or graphic outliers departing significantly from `baseLuma`
        let darkCut = baseLuma - 24
        let lightCut = baseLuma + 18
        var outliers = 0
        for p in samples {
            let ip = Int(p)
            if ip < darkCut || ip > lightCut {
                outliers += 1
            }
        }

        let n = Double(innerCount)
        let mean = sum / n
        let variance = max(0.0, (sumSq / n) - mean * mean)
        let stdDev = sqrt(variance)
        let outlierRatio = Double(outliers) / n

        //Area-averaged blank paper (even with raw CIS grain 222..240) has stdDev <= ~0.014 and 0 outliers from `baseLuma`
        let effectiveStdLimit = max(stdDevThreshold, 0.015)
        return stdDev < effectiveStdLimit && outlierRatio < maxOutlierRatio
    }

    public static func cleanBorderEdges(_ image: CGImage, borderPx: Int) -> CGImage {
        let w = image.width
        let h = image.height
        let b = max(0, min(borderPx, min(w, h) / 48))
        guard b > 0,
              let ctx = CGContext(
                  data: nil,
                  width: w,
                  height: h,
                  bitsPerComponent: 8,
                  bytesPerRow: 0,
                  space: CGColorSpaceCreateDeviceRGB(),
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else {
            return image
        }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: b))
        ctx.fill(CGRect(x: 0, y: h - b, width: w, height: b))
        ctx.fill(CGRect(x: 0, y: 0, width: b, height: h))
        ctx.fill(CGRect(x: w - b, y: 0, width: b, height: h))
        return ctx.makeImage() ?? image
    }

    /// Estimates the sheet's neutral paper RGB for non-clipping deskew corner fills on already-cropped pages.
    static func estimateSheetPaperFillRGB(_ image: CGImage) -> (CGFloat, CGFloat, CGFloat) {
        let sw = min(160, max(16, image.width))
        let sh = min(220, max(16, Int((Double(image.height) * Double(sw) / Double(max(1, image.width))).rounded())))
        var rgba = [UInt8](repeating: 255, count: sw * sh * 4)
        guard let ctx = CGContext(
            data: &rgba, width: sw, height: sh, bitsPerComponent: 8, bytesPerRow: sw * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        ) else {
            return (1.0, 1.0, 1.0)
        }
        ctx.interpolationQuality = .low
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: sw, height: sh))
        var rs: [UInt8] = [], gs: [UInt8] = [], bs: [UInt8] = []
        for y in 0..<sh {
            for x in 0..<sw {
                let off = (y * sw + x) * 4
                let r = rgba[off], g = rgba[off + 1], b = rgba[off + 2]
                let luma = (77 * Int(r) + 150 * Int(g) + 29 * Int(b) + 128) >> 8
                let chroma = max(Int(r), max(Int(g), Int(b))) - min(Int(r), min(Int(g), Int(b)))
                if luma >= 180 && chroma <= 24 {
                    rs.append(r); gs.append(g); bs.append(b)
                }
            }
        }
        guard rs.count >= 16 else { return (1.0, 1.0, 1.0) }
        rs.sort(); gs.sort(); bs.sort()
        let mid = rs.count / 2
        return (CGFloat(rs[mid]) / 255.0, CGFloat(gs[mid]) / 255.0, CGFloat(bs[mid]) / 255.0)
    }

    /// Whitens ONLY neutral light-to-mid-gray residual paper-edge bevel fringe (`95 <= luma < 248`, `chroma < 24`)
    /// from each outer edge inward, stopping immediately before any tight dark ink (`luma < 95`), colored banner
    /// (`chroma >= 24`), or already-clean white paper.
    public static func polishResidualEdgeFringeIfSafe(_ image: CGImage, maxBorderPx: Int) -> CGImage {
        let w = image.width
        let h = image.height
        let b = max(0, min(maxBorderPx, min(w, h) / 48))
        guard b > 0, w > b * 8, h > b * 8 else { return image }

        let isGray = isGrayImage(image)
        if isGray {
            var gray = [UInt8](unsafeUninitializedCapacity: w * h) { _, n in n = w * h }
            guard let ctx = CGContext(
                data: &gray, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
            ) else { return image }
            ctx.setBlendMode(.copy)
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))

            func safeGrayDepth(lineCount: Int, lineLen: Int, pixelAt: (Int, Int) -> UInt8) -> Int {
                var depth = 0
                for d in 0..<lineCount {
                    var whiteCnt = 0
                    var minV: UInt8 = 255
                    var hasInk = false
                    for i in 0..<lineLen {
                        let v = pixelAt(d, i)
                        if v < 95 { hasInk = true; break }
                        if v < minV { minV = v }
                        if v >= 248 { whiteCnt += 1 }
                    }
                    if hasInk { break }
                    if whiteCnt * 100 >= lineLen * 92 && minV >= 232 { break }
                    depth = d + 1
                }
                return depth
            }

            let topD = safeGrayDepth(lineCount: b, lineLen: w) { d, x in gray[d * w + x] }
            let botD = safeGrayDepth(lineCount: b, lineLen: w) { d, x in gray[(h - 1 - d) * w + x] }
            let leftD = safeGrayDepth(lineCount: b, lineLen: h) { d, y in gray[y * w + d] }
            let rightD = safeGrayDepth(lineCount: b, lineLen: h) { d, y in gray[y * w + (w - 1 - d)] }
            guard topD > 0 || botD > 0 || leftD > 0 || rightD > 0 else { return image }

            if topD > 0 { for y in 0..<topD { for x in 0..<w { gray[y * w + x] = 255 } } }
            if botD > 0 { for y in (h - botD)..<h { for x in 0..<w { gray[y * w + x] = 255 } } }
            if leftD > 0 { for y in 0..<h { for x in 0..<leftD { gray[y * w + x] = 255 } } }
            if rightD > 0 { for y in 0..<h { for x in (w - rightD)..<w { gray[y * w + x] = 255 } } }
            return ctx.makeImage() ?? image
        }

        let rowBytes = w * 4
        var rgba = [UInt8](unsafeUninitializedCapacity: h * rowBytes) { _, n in n = h * rowBytes }
        let sRGB = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: &rgba, width: w, height: h, bitsPerComponent: 8, bytesPerRow: rowBytes,
            space: sRGB,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        ) else { return image }
        ctx.setBlendMode(.copy)
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))

        let (topD, botD, leftD, rightD): (Int, Int, Int, Int) = rgba.withUnsafeBufferPointer { ptr in
            guard let base = ptr.baseAddress else { return (0, 0, 0, 0) }
            func safeRGBADepth(lineCount: Int, lineLen: Int, offsetAt: (Int, Int) -> Int) -> Int {
                var depth = 0
                for d in 0..<lineCount {
                    var whiteCnt = 0
                    var colorCnt = 0
                    var minV = 255
                    var hasInk = false
                    for i in 0..<lineLen {
                        let o = offsetAt(d, i)
                        let r = Int(base[o]), g = Int(base[o + 1]), bl = Int(base[o + 2])
                        let y = (77 * r + 150 * g + 29 * bl + 128) >> 8
                        if y < 95 { hasInk = true; break }
                        if y < minV { minV = y }
                        if y >= 248 { whiteCnt += 1 }
                        let ch = max(r, max(g, bl)) - min(r, min(g, bl))
                        if ch >= 24 { colorCnt += 1 }
                    }
                    if hasInk { break }
                    if colorCnt * 100 >= lineLen * 3 { break }
                    if whiteCnt * 100 >= lineLen * 92 && minV >= 232 { break }
                    depth = d + 1
                }
                return depth
            }
            let t = safeRGBADepth(lineCount: b, lineLen: w) { d, x in d * rowBytes + x * 4 }
            let bt = safeRGBADepth(lineCount: b, lineLen: w) { d, x in (h - 1 - d) * rowBytes + x * 4 }
            let l = safeRGBADepth(lineCount: b, lineLen: h) { d, y in y * rowBytes + d * 4 }
            let r = safeRGBADepth(lineCount: b, lineLen: h) { d, y in y * rowBytes + (w - 1 - d) * 4 }
            return (t, bt, l, r)
        }
        guard topD > 0 || botD > 0 || leftD > 0 || rightD > 0 else { return image }

        rgba.withUnsafeMutableBufferPointer { ptr in
            guard let base = ptr.baseAddress else { return }
            if topD > 0 { for y in 0..<topD { (base + y * rowBytes).update(repeating: 255, count: rowBytes) } }
            if botD > 0 { for y in (h - botD)..<h { (base + y * rowBytes).update(repeating: 255, count: rowBytes) } }
            if leftD > 0 { for y in 0..<h { (base + y * rowBytes).update(repeating: 255, count: leftD * 4) } }
            if rightD > 0 { for y in 0..<h { (base + y * rowBytes + (w - rightD) * 4).update(repeating: 255, count: rightD * 4) } }
        }
        return ctx.makeImage() ?? image
    }

    public func applyBleedThroughSuppression(_ image: CGImage, strength: Double) -> CGImage {
        let clamped = max(0.0, min(1.0, strength))
        guard clamped > 0.01 else { return image }
        return developSensorRAWOnMac(
            image,
            dpi: 300,
            toneProfile: .faithfulNatural,
            colorMode: .color24,
            unsharpIntensity: 0.0,
            extraBleedSuppression: clamped
        )
    }

    // MARK: - Chebyshev Chromatic Segmentation, Cast-Shadow Plateau Crop & Theil-Sen Boundary Deskew

    /// Estimates the ADF backing RGB & interquartile tolerance from the outer 2-pixel perimeter when hardware
    /// `documentFeederBGLevelFront/Back` calibration metadata is absent (e.g. offline/synthetic images).
    public static func estimatePerimeterPlatenBG(_ image: CGImage) -> PlatenBGLevel? {
        let sw = min(240, image.width)
        let sh = max(48, min(360, Int((Double(image.height) * Double(sw) / Double(max(1, image.width))).rounded())))
        guard sw >= 48, sh >= 48 else { return nil }

        var rgba = [UInt8](repeating: 0, count: sw * sh * 4)
        guard let ctx = CGContext(
            data: &rgba,
            width: sw,
            height: sh,
            bitsPerComponent: 8,
            bytesPerRow: sw * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        ) else {
            return nil
        }
        ctx.interpolationQuality = .low
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: sw, height: sh))

        // Estimate interior 75th-percentile paper luma so gamma-1.8 (`UG18`) gray platens (~155..185) are
        // recognized whenever the interior sheet is clearly bright paper (>= 215).
        var interiorYs: [UInt8] = []
        let ix0 = sw / 4, ix1 = (sw * 3) / 4
        let iy0 = sh / 5, iy1 = (sh * 4) / 5
        let iStep = max(2, sw / 24)
        var iy = iy0
        while iy < iy1 {
            let rowBase = iy * sw
            var ix = ix0
            while ix < ix1 {
                let off = (rowBase + ix) * 4
                let y = UInt8(clamping: (77 * Int(rgba[off]) + 150 * Int(rgba[off + 1]) + 29 * Int(rgba[off + 2]) + 128) >> 8)
                interiorYs.append(y)
                ix += iStep
            }
            iy += iStep
        }
        let interiorP75: Int = {
            guard !interiorYs.isEmpty else { return 0 }
            interiorYs.sort()
            return Int(interiorYs[(interiorYs.count * 3) / 4])
        }()
        let maxPlatenLuma = (interiorP75 >= 215) ? min(188, interiorP75 - 30) : 160

        var rs: [UInt8] = []
        var gs: [UInt8] = []
        var bs: [UInt8] = []
        var ys: [UInt8] = []
        var totalPerimeter = 0

        @inline(__always)
        func samplePixel(_ x: Int, _ y: Int) {
            let off = (y * sw + x) * 4
            let r = rgba[off]
            let g = rgba[off + 1]
            let b = rgba[off + 2]
            let luma = UInt8(clamping: (77 * Int(r) + 150 * Int(g) + 29 * Int(b) + 128) >> 8)
            // Ignore pure digital `0xFF` lengthPadding rows
            if luma >= 252 && abs(Int(r) - Int(b)) <= 2 { return }
            totalPerimeter += 1
            // DS-785W gray/dark ADF platen lies in luma `50..160` (linear) or up to `188` under gamma 1.8 (`UG18`)
            let chroma = max(Int(r), max(Int(g), Int(b))) - min(Int(r), min(Int(g), Int(b)))
            if luma >= 50 && Int(luma) <= maxPlatenLuma && chroma <= 28 {
                rs.append(r)
                gs.append(g)
                bs.append(b)
                ys.append(luma)
            }
        }

        for x in stride(from: 1, to: sw - 1, by: 2) {
            samplePixel(x, 0)
            samplePixel(x, 1)
            samplePixel(x, sh - 2)
            samplePixel(x, sh - 1)
        }
        for y in stride(from: 2, to: sh - 2, by: 2) {
            samplePixel(0, y)
            samplePixel(1, y)
            samplePixel(sw - 2, y)
            samplePixel(sw - 1, y)
        }

        guard totalPerimeter >= 24, rs.count * 100 >= totalPerimeter * 25, ys.count >= 16 else {
            return nil
        }
        rs.sort(); gs.sort(); bs.sort(); ys.sort()
        let mid = ys.count / 2
        let iqr = Int(ys[(ys.count * 3) / 4]) - Int(ys[ys.count / 4])
        guard iqr <= 24 else { return nil }
        let tol = UInt8(clamping: max(18, min(32, iqr * 2 + 12)))
        return PlatenBGLevel(
            red: rs[mid],
            redWidth: tol,
            green: gs[mid],
            greenWidth: tol,
            blue: bs[mid],
            blueWidth: tol,
            mono: ys[mid],
            monoWidth: tol
        )
    }

    /// Reconciles hardware `BGLF`/`BGLB` calibration hints (measured in linear `UG10`) with the actual image perimeter:
    /// if the perimeter shows a clean platen border shifted by gamma (`UG18`/`UG22`, delta > 24 luma), prefer the empirical level.
    public static func resolvePlatenBG(for image: CGImage, hardwareHint: PlatenBGLevel?) -> PlatenBGLevel? {
        if let empirical = estimatePerimeterPlatenBG(image) {
            if let hint = hardwareHint {
                return abs(Int(empirical.lumaCenter) - Int(hint.lumaCenter)) > 24 ? empirical : hint
            }
            return empirical
        }
        return hardwareHint
    }

    /// Multi-scale Chebyshev chromatic segmentation & cast-shadow plateau auto-cropper:
    /// - Pass 1: Overlapping local window segmentation (`~27mm` blocks) in $L_\infty$ RGB space calibrated to `PlatenBGLevel`
    ///   (detects `50.8mm` business cards, narrow receipts, tinted forms, A4, and Legal sheets alike).
    /// - Pass 2: Sheet-relative inscribed boundary refinement (removes rotated backing corner wedges on any paper size).
    /// - Pass 3: Interior reflectance-plateau cast-shadow trim (steps past oblique LED paper-edge shadow bands).
    public static func cropToPaperSheet(
        _ image: CGImage,
        dpi: Int,
        platenBG: PlatenBGLevel? = nil
    ) -> CGImage {
        guard let rect = paperSheetCropRect(image, dpi: dpi, platenBG: platenBG) else { return image }
        return image.cropping(to: rect) ?? image
    }

    /// Paper sheet rectangle (pixel coordinates, top-left origin) or `nil` when no backing border is found.
    public static func paperSheetCropRect(
        _ image: CGImage,
        dpi: Int,
        platenBG: PlatenBGLevel? = nil
    ) -> CGRect? {
        let fullW = image.width
        let fullH = image.height
        guard fullW >= 120, fullH >= 120 else { return nil }

        let sw = min(720, fullW)
        let sh = max(64, min(1440, Int((Double(fullH) * Double(sw) / Double(fullW)).rounded())))
        var rgba = [UInt8](repeating: 0, count: sw * sh * 4)
        guard let ctx = CGContext(
            data: &rgba,
            width: sw,
            height: sh,
            bitsPerComponent: 8,
            bytesPerRow: sw * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        ) else {
            return nil
        }
        ctx.interpolationQuality = .medium
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: sw, height: sh))

        let resolvedBG = resolvePlatenBG(for: image, hardwareHint: platenBG)
        let isGraySource = isGrayImage(image)
        var luma = [UInt8](repeating: 0, count: sw * sh)
        var chroma = [UInt8](repeating: 0, count: sw * sh)
        // `nonPlaten[i]` is 255 when pixel `i` is definitely NOT ADF platen (bright paper, colored paper, or dark ink!), 0 when platen
        var nonPlaten = [UInt8](repeating: 0, count: sw * sh)
        rgba.withUnsafeBufferPointer { ptr in
            guard let base = ptr.baseAddress else { return }
            for i in 0..<(sw * sh) {
                let off = i * 4
                let r = base[off]
                let g = base[off + 1]
                let b = base[off + 2]
                let y = UInt8(clamping: (77 * Int(r) + 150 * Int(g) + 29 * Int(b) + 128) >> 8)
                luma[i] = y
                chroma[i] = UInt8(clamping: max(Int(r), max(Int(g), Int(b))) - min(Int(r), min(Int(g), Int(b))))
                if let bg = resolvedBG {
                    let isPlaten = isGraySource ? bg.isPlatenLuma(y) : bg.isPlatenPixel(r: r, g: g, b: b)
                    nonPlaten[i] = isPlaten ? 0 : 255
                } else {
                    nonPlaten[i] = (y >= 168 || y < 68) ? 255 : 0
                }
            }
        }

        let xGuard = max(1, sw / 60)

        let brightCut: UInt8 = resolvedBG.map { UInt8(clamping: max(168, min(204, Int($0.lumaUpperBound) + 12))) } ?? 168
        let coloredPaperMinP85 = max(135, Int(resolvedBG?.lumaCenter ?? 108) + 26)

        @inline(__always)
        func isSegmentPaper(lumaSeg: inout [UInt8], nonPlatenCount: Int, totalCount: Int, requiredPct: Int) -> Bool {
            guard !lumaSeg.isEmpty, totalCount > 0 else { return false }
            lumaSeg.sort()
            let n = lumaSeg.count
            let p10 = lumaSeg[max(0, min(n - 1, n / 10))]
            let pBright = lumaSeg[max(0, min(n - 1, (n * (100 - requiredPct)) / 100))]
            let p85 = lumaSeg[max(0, min(n - 1, (n * 85) / 100))]
            if pBright >= brightCut || (p10 < 70 && (Int(p85) - Int(p10)) >= 80) {
                return true
            }
            // Calibrated `PlatenBGLevel` path: catches colored/tinted/recycled paper whose RGB clearly differs from platen
            if resolvedBG != nil && nonPlatenCount * 100 >= totalCount * max(55, requiredPct + 20) && Int(p85) >= coloredPaperMinP85 {
                return true
            }
            return false
        }

        // Pass 1 (Coarse 2D Sheet Finder): Overlapping ~27mm segments detect small cards/receipts through A4 & Legal
        let segW = max(10, sw / 8)
        let segStepX = max(4, segW / 2)
        var rowHasPaper = [Bool](repeating: false, count: sh)
        var rowIsDigitalWhitePad = [Bool](repeating: false, count: sh)
        var scratch = [UInt8]()
        scratch.reserveCapacity(128)

        for y in 0..<sh {
            let rowBase = y * sw
            var minV: UInt8 = 255
            var maxV: UInt8 = 0
            let fullStep = max(1, (sw - 2 * xGuard) / 96)
            var fx = xGuard
            while fx < sw - xGuard {
                let v = luma[rowBase + fx]
                if v < minV { minV = v }
                if v > maxV { maxV = v }
                fx += fullStep
            }
            rowIsDigitalWhitePad[y] = (minV >= 252 && (Int(maxV) - Int(minV)) <= 2)

            var sx = xGuard
            while sx < sw - xGuard {
                let endX = min(sw - xGuard, sx + segW)
                if endX - sx >= 6 {
                    scratch.removeAll(keepingCapacity: true)
                    var npCnt = 0
                    let step = max(1, (endX - sx) / 32)
                    var x = sx
                    while x < endX {
                        let idx = rowBase + x
                        scratch.append(luma[idx])
                        if nonPlaten[idx] != 0 { npCnt += 1 }
                        x += step
                    }
                    if isSegmentPaper(lumaSeg: &scratch, nonPlatenCount: npCnt, totalCount: scratch.count, requiredPct: 35) {
                        rowHasPaper[y] = true
                        break
                    }
                }
                if endX == sw - xGuard { break }
                sx += segStepX
            }
        }

        // Strip trailing digital `0xFF` `lengthPadding` ONLY if preceded by a dark platen paper-end gap.
        var scanBottomStart = sh - 1
        var probe = sh - 1
        while probe >= 0 && rowIsDigitalWhitePad[probe] {
            probe -= 1
        }
        if probe < sh - 2 && probe >= 2 && !rowHasPaper[probe] && !rowHasPaper[probe - 1] {
            scanBottomStart = probe
        }

        var coarseTop = -1
        for y in 0..<(sh - 2) {
            if rowHasPaper[y] && rowHasPaper[y + 1] && rowHasPaper[y + 2] {
                coarseTop = y
                break
            }
        }
        guard coarseTop >= 0 else { return nil }

        var coarseBottom = scanBottomStart
        if scanBottomStart >= 2 {
            var y = scanBottomStart
            while y >= coarseTop + 2 {
                if rowHasPaper[y] && rowHasPaper[y - 1] && rowHasPaper[y - 2] {
                    coarseBottom = y
                    break
                }
                y -= 1
            }
        }
        guard coarseBottom - coarseTop >= max(8, sh / 24) else { return nil }

        let coarseH = coarseBottom - coarseTop + 1
        let segH = max(8, min(coarseH, max(10, sh / 8)))
        let segStepY = max(4, segH / 2)
        var colHasPaper = [Bool](repeating: false, count: sw)

        for x in 0..<sw {
            var sy = coarseTop
            while sy <= coarseBottom {
                let endY = min(coarseBottom + 1, sy + segH)
                if endY - sy >= 6 {
                    scratch.removeAll(keepingCapacity: true)
                    var npCnt = 0
                    let step = max(1, (endY - sy) / 32)
                    var y = sy
                    while y < endY {
                        let idx = y * sw + x
                        scratch.append(luma[idx])
                        if nonPlaten[idx] != 0 { npCnt += 1 }
                        y += step
                    }
                    if isSegmentPaper(lumaSeg: &scratch, nonPlatenCount: npCnt, totalCount: scratch.count, requiredPct: 35) {
                        colHasPaper[x] = true
                        break
                    }
                }
                if endY > coarseBottom { break }
                sy += segStepY
            }
        }

        var coarseLeft = -1
        for x in 0..<(sw - 2) {
            if colHasPaper[x] && colHasPaper[x + 1] && colHasPaper[x + 2] {
                coarseLeft = x
                break
            }
        }
        guard coarseLeft >= 0 else { return nil }

        var coarseRight = sw - 1
        var cx = sw - 1
        while cx >= coarseLeft + 2 {
            if colHasPaper[cx] && colHasPaper[cx - 1] && colHasPaper[cx - 2] {
                coarseRight = cx
                break
            }
            cx -= 1
        }
        guard coarseRight - coarseLeft >= max(8, sw / 14) else { return nil }

        // Pass 2 (Sheet-Relative Inscribed Trim): Slices off tilted platen corner wedges relative to detected sheet width/height
        let sheetStepX = max(1, (coarseRight - coarseLeft + 1) / 96)
        func isInscribedSheetRow(_ y: Int) -> Bool {
            scratch.removeAll(keepingCapacity: true)
            var npCnt = 0
            let rowBase = y * sw
            var x = coarseLeft
            while x <= coarseRight {
                let idx = rowBase + x
                scratch.append(luma[idx])
                if nonPlaten[idx] != 0 { npCnt += 1 }
                x += sheetStepX
            }
            return isSegmentPaper(lumaSeg: &scratch, nonPlatenCount: npCnt, totalCount: scratch.count, requiredPct: 35)
        }

        var topRow = coarseTop
        for y in coarseTop...max(coarseTop, coarseBottom - 2) {
            if isInscribedSheetRow(y) && isInscribedSheetRow(y + 1) && isInscribedSheetRow(y + 2) {
                topRow = y
                break
            }
        }

        var bottomRow = coarseBottom
        var by = coarseBottom
        while by >= topRow + 2 {
            if isInscribedSheetRow(by) && isInscribedSheetRow(by - 1) && isInscribedSheetRow(by - 2) {
                bottomRow = by
                break
            }
            by -= 1
        }

        let sheetStepY = max(1, (bottomRow - topRow + 1) / 96)
        func isInscribedSheetCol(_ x: Int) -> Bool {
            scratch.removeAll(keepingCapacity: true)
            var npCnt = 0
            var y = topRow
            while y <= bottomRow {
                let idx = y * sw + x
                scratch.append(luma[idx])
                if nonPlaten[idx] != 0 { npCnt += 1 }
                y += sheetStepY
            }
            return isSegmentPaper(lumaSeg: &scratch, nonPlatenCount: npCnt, totalCount: scratch.count, requiredPct: 35)
        }

        var leftCol = coarseLeft
        for x in coarseLeft...max(coarseLeft, coarseRight - 2) {
            if isInscribedSheetCol(x) && isInscribedSheetCol(x + 1) && isInscribedSheetCol(x + 2) {
                leftCol = x
                break
            }
        }

        var rightCol = coarseRight
        var rx = coarseRight
        while rx >= leftCol + 2 {
            if isInscribedSheetCol(rx) && isInscribedSheetCol(rx - 1) && isInscribedSheetCol(rx - 2) {
                rightCol = rx
                break
            }
            rx -= 1
        }

        // Pass 3 (Content-Guarded Cast-Shadow & Adaptive Bevel Trim):
        // Only trims genuine neutral-gray paper-edge shadows/bevels and stops immediately before any tight
        // dark ink/border strokes or full-bleed colored graphics.
        let scaleX = Double(fullW) / Double(sw)
        let scaleY = Double(fullH) / Double(sh)
        let maxShadowRows = max(1, min(8, Int((Double(max(75, dpi)) * 2.2 / 25.4 / scaleY).rounded())))
        let maxShadowCols = max(1, min(8, Int((Double(max(75, dpi)) * 2.2 / 25.4 / scaleX).rounded())))
        let darkInkCut = min(85, max(42, Int(resolvedBG?.lumaCenter ?? 108) - 24))

        func rowHasTightContent(_ r: Int) -> Bool {
            let span = max(1, rightCol - leftCol + 1)
            let rowBase = r * sw
            var inkHits = 0
            var colorHits = 0
            for x in leftCol...rightCol {
                let idx = rowBase + x
                let yv = Int(luma[idx])
                if yv < darkInkCut { inkHits += 1 }
                if chroma[idx] >= 28 && yv >= 65 { colorHits += 1 }
            }
            return inkHits >= max(2, span / 120) || colorHits * 20 >= span
        }

        func colHasTightContent(_ c: Int) -> Bool {
            let span = max(1, bottomRow - topRow + 1)
            var inkHits = 0
            var colorHits = 0
            for y in topRow...bottomRow {
                let idx = y * sw + c
                let yv = Int(luma[idx])
                if yv < darkInkCut { inkHits += 1 }
                if chroma[idx] >= 28 && yv >= 65 { colorHits += 1 }
            }
            return inkHits >= max(2, span / 120) || colorHits * 20 >= span
        }

        var interiorPaperP25 = 225
        let inW = rightCol - leftCol + 1
        let inH = bottomRow - topRow + 1
        if inW >= 16 && inH >= 16 {
            scratch.removeAll(keepingCapacity: true)
            let iy0 = topRow + inH / 8
            let iy1 = bottomRow - inH / 8
            let ix0 = leftCol + inW / 8
            let ix1 = rightCol - inW / 8
            let syStep = max(1, (iy1 - iy0 + 1) / 24)
            let sxStep = max(1, (ix1 - ix0 + 1) / 24)
            var iy = iy0
            while iy <= iy1 {
                var ix = ix0
                while ix <= ix1 {
                    scratch.append(luma[iy * sw + ix])
                    ix += sxStep
                }
                iy += syStep
            }
            if scratch.count >= 16 {
                scratch.sort()
                let interiorP25 = Int(scratch[scratch.count / 4])
                interiorPaperP25 = interiorP25
                if interiorP25 >= 185 {
                    let bgUpper = Int(resolvedBG?.lumaUpperBound ?? 138)
                    let shadowCeiling = min(interiorP25 - 20, bgUpper + 32)
                    func rowMedianLuma(_ r: Int) -> Int {
                        var tmp: [UInt8] = []
                        var x = leftCol + inW / 10
                        let step = max(1, inW / 32)
                        while x <= rightCol - inW / 10 {
                            tmp.append(luma[r * sw + x])
                            x += step
                        }
                        guard !tmp.isEmpty else { return 255 }
                        tmp.sort()
                        return Int(tmp[tmp.count / 2])
                    }
                    func colMedianLuma(_ c: Int) -> Int {
                        var tmp: [UInt8] = []
                        var y = topRow + inH / 10
                        let step = max(1, inH / 32)
                        while y <= bottomRow - inH / 10 {
                            tmp.append(luma[y * sw + c])
                            y += step
                        }
                        guard !tmp.isEmpty else { return 255 }
                        tmp.sort()
                        return Int(tmp[tmp.count / 2])
                    }
                    if topRow > 1 {
                        for _ in 0..<maxShadowRows where topRow + 8 < bottomRow && !rowHasTightContent(topRow) && rowMedianLuma(topRow) < shadowCeiling {
                            topRow += 1
                        }
                    }
                    if bottomRow < sh - 2 {
                        for _ in 0..<maxShadowRows where bottomRow - 8 > topRow && !rowHasTightContent(bottomRow) && rowMedianLuma(bottomRow) < shadowCeiling {
                            bottomRow -= 1
                        }
                    }
                    if leftCol > 1 {
                        for _ in 0..<maxShadowCols where leftCol + 8 < rightCol && !colHasTightContent(leftCol) && colMedianLuma(leftCol) < shadowCeiling {
                            leftCol += 1
                        }
                    }
                    if rightCol < sw - 2 {
                        for _ in 0..<maxShadowCols where rightCol - 8 > leftCol && !colHasTightContent(rightCol) && colMedianLuma(rightCol) < shadowCeiling {
                            rightCol -= 1
                        }
                    }
                }
            }
        }

        let didTrimTop = topRow > 1
        let didTrimBottom = bottomRow < sh - 2
        let didTrimLeft = leftCol > 1
        let didTrimRight = rightCol < sw - 2

        if !didTrimTop && !didTrimBottom && !didTrimLeft && !didTrimRight {
            return nil
        }

        // Adaptive bevel cleanup: only step inward (up to 1.4 mm) across edge rows/cols that STILL exhibit
        // neutral gray bevel fringe (< cleanPaperFloor) and contain zero tight ink or colored graphics.
        let cleanPaperFloor = max(175, interiorPaperP25 - 12)
        let maxBevelRows = max(1, min(6, Int((Double(max(75, dpi)) * 1.4 / 25.4 / scaleY).rounded())))
        let maxBevelCols = max(1, min(6, Int((Double(max(75, dpi)) * 1.4 / 25.4 / scaleX).rounded())))

        func rowHasBevelFringe(_ r: Int) -> Bool {
            if rowHasTightContent(r) { return false }
            let span = max(1, rightCol - leftCol + 1)
            let rowBase = r * sw
            var fringe = 0
            for x in leftCol...rightCol where Int(luma[rowBase + x]) < cleanPaperFloor {
                fringe += 1
            }
            return fringe * 100 > span * 8
        }

        func colHasBevelFringe(_ c: Int) -> Bool {
            if colHasTightContent(c) { return false }
            let span = max(1, bottomRow - topRow + 1)
            var fringe = 0
            for y in topRow...bottomRow where Int(luma[y * sw + c]) < cleanPaperFloor {
                fringe += 1
            }
            return fringe * 100 > span * 8
        }

        if didTrimTop {
            for _ in 0..<maxBevelRows where topRow + 8 < bottomRow && rowHasBevelFringe(topRow) {
                topRow += 1
            }
        }
        if didTrimBottom {
            for _ in 0..<maxBevelRows where bottomRow - 8 > topRow && rowHasBevelFringe(bottomRow) {
                bottomRow -= 1
            }
        }
        if didTrimLeft {
            for _ in 0..<maxBevelCols where leftCol + 8 < rightCol && colHasBevelFringe(leftCol) {
                leftCol += 1
            }
        }
        if didTrimRight {
            for _ in 0..<maxBevelCols where rightCol - 8 > leftCol && colHasBevelFringe(rightCol) {
                rightCol -= 1
            }
        }

        func rowMinLuma(_ r: Int) -> Int {
            var m = 255
            let rowBase = r * sw
            for x in leftCol...rightCol {
                let v = Int(luma[rowBase + x])
                if v < m { m = v }
            }
            return m
        }
        func colMinLuma(_ c: Int) -> Int {
            var m = 255
            for y in topRow...bottomRow {
                let v = Int(luma[y * sw + c])
                if v < m { m = v }
            }
            return m
        }

        let subGuardX = (scaleX > 1.2) ? min(3, Int(scaleX.rounded(.down))) : 0
        let subGuardY = (scaleY > 1.2) ? min(3, Int(scaleY.rounded(.down))) : 0
        let leftInset = (didTrimLeft && subGuardX > 0 && !colHasTightContent(leftCol) && !colHasTightContent(min(sw - 1, leftCol + 1)) && colMinLuma(leftCol) < cleanPaperFloor) ? subGuardX : 0
        let rightInset = (didTrimRight && subGuardX > 0 && !colHasTightContent(rightCol) && !colHasTightContent(max(0, rightCol - 1)) && colMinLuma(rightCol) < cleanPaperFloor) ? subGuardX : 0
        let topInset = (didTrimTop && subGuardY > 0 && !rowHasTightContent(topRow) && !rowHasTightContent(min(sh - 1, topRow + 1)) && rowMinLuma(topRow) < cleanPaperFloor) ? subGuardY : 0
        let bottomInset = (didTrimBottom && subGuardY > 0 && !rowHasTightContent(bottomRow) && !rowHasTightContent(max(0, bottomRow - 1)) && rowMinLuma(bottomRow) < cleanPaperFloor) ? subGuardY : 0

        var pxLeft = Int((Double(leftCol) * scaleX).rounded(.up)) + leftInset
        var pxRight = Int((Double(rightCol + 1) * scaleX).rounded(.down)) - rightInset
        var pxTop = Int((Double(topRow) * scaleY).rounded(.up)) + topInset
        var pxBottom = Int((Double(bottomRow + 1) * scaleY).rounded(.down)) - bottomInset

        pxLeft = max(0, min(fullW - 48, pxLeft))
        pxRight = max(pxLeft + 48, min(fullW, pxRight))
        pxTop = max(0, min(fullH - 48, pxTop))
        pxBottom = max(pxTop + 48, min(fullH, pxBottom))

        let cropRect = CGRect(x: pxLeft, y: pxTop, width: pxRight - pxLeft, height: pxBottom - pxTop)
        let minPhysPx = CGFloat(max(48, min(fullW / 12, Int((Double(max(75, dpi)) * 25.0 / 25.4).rounded()))))
        guard cropRect.width >= minPhysPx, cropRect.height >= minPhysPx else {
            return nil
        }
        return cropRect
    }

    /// Paper-and-content skew estimation (see `DocumentSkewEstimator.swift`):
    /// sub-pixel 4-edge line fitting on the raw overscan frame, refined by a text-line projection profile,
    /// falling back to the Vision text-line horizon only when neither geometric estimator is confident.
    private func estimateSkewAngleRadians(
        rawImage: CGImage,
        croppedImage: CGImage,
        platenBG: PlatenBGLevel?,
        languages: [String],
        allowContent: Bool = true
    ) -> Double {
        // "용지" mode: physical sheet edges only (no text-based correction)
        guard allowContent else {
            return Self.estimatePlatenPaperEdgeSkew(rawImage, platenBG: platenBG) ?? 0.0
        }
        if let geometric = Self.estimateDocumentSkew(rawImage: rawImage, croppedImage: croppedImage, platenBG: platenBG) {
            return geometric.radians
        }
        let (textAngle, _) = recognizeQuadsAndEstimateSkew(
            image: croppedImage,
            languages: languages,
            runFullOCR: false
        )
        return textAngle
    }

    public func rotateWithWhiteFill(_ image: CGImage, radians: Double) -> CGImage {
        rotateImage(image, radians: radians, exteriorRGB: (1.0, 1.0, 1.0))
    }

    private func rotateImage(_ image: CGImage, radians: Double, exteriorRGB: (CGFloat, CGFloat, CGFloat)) -> CGImage {
        let w = image.width
        let h = image.height
        let wf = CGFloat(w)
        let hf = CGFloat(h)
        guard let ctx = CGContext(
            data: nil,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return image
        }
        ctx.setFillColor(CGColor(red: exteriorRGB.0, green: exteriorRGB.1, blue: exteriorRGB.2, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: wf, height: hf))
        ctx.interpolationQuality = .high
        ctx.translateBy(x: wf / 2.0, y: hf / 2.0)
        ctx.rotate(by: CGFloat(radians))
        ctx.translateBy(x: -wf / 2.0, y: -hf / 2.0)
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: wf, height: hf))
        return ctx.makeImage() ?? image
    }

    // MARK: - Apple Vision OCR (`ko-KR`, `en-US`, `ja-JP`) & Skew Estimation

    public func recognizeText(image: CGImage, languages: [String]) -> [RecognizedTextBox] {
        recognizeQuadsAndEstimateSkew(image: image, languages: languages, runFullOCR: true).boxes
    }

    private func recognizeQuadsAndEstimateSkew(
        image: CGImage,
        languages: [String],
        runFullOCR: Bool,
        useLanguageCorrection: Bool? = nil
    ) -> (skewRadians: Double, boxes: [RecognizedTextBox]) {
        // Scale down oversized bitmaps before Vision inference:
        // - `runFullOCR == false` (skew fallback): `<= 1200px` (~8ms)
        // - `runFullOCR == true` (600dpi 35MP page): `<= 3000px` (~260dpi equivalent), halving ANE/CPU latency with identical normalized [0..1] boxes.
        let targetImage: CGImage = {
            let maxDim = max(image.width, image.height)
            let capDim = runFullOCR ? 3200 : 1400
            let targetMax = runFullOCR ? 3000.0 : 1200.0
            guard maxDim > capDim else { return image }
            let scale = targetMax / Double(maxDim)
            let sw = max(64, Int((Double(image.width) * scale).rounded()))
            let sh = max(64, Int((Double(image.height) * scale).rounded()))
            guard let ctx = CGContext(
                data: nil,
                width: sw,
                height: sh,
                bitsPerComponent: 8,
                bytesPerRow: sw,
                space: CGColorSpaceCreateDeviceGray(),
                bitmapInfo: CGImageAlphaInfo.none.rawValue
            ) else {
                return image
            }
            ctx.interpolationQuality = runFullOCR ? .high : .low
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: sw, height: sh))
            return ctx.makeImage() ?? image
        }()

        var boxes: [RecognizedTextBox] = []
        var angles: [Double] = []

        let request = VNRecognizeTextRequest { req, _ in
            guard let observations = req.results as? [VNRecognizedTextObservation] else { return }
            if runFullOCR {
                boxes.reserveCapacity(observations.count)
            }
            for obs in observations {
                let dx = Double(obs.topRight.x - obs.topLeft.x) * Double(targetImage.width)
                let dy = Double(obs.topRight.y - obs.topLeft.y) * Double(targetImage.height)
                if dx > Double(targetImage.width) * 0.12 {
                    angles.append(atan2(dy, dx))
                }

                if runFullOCR, let best = obs.topCandidates(1).first, !best.string.isEmpty {
                    boxes.append(
                        RecognizedTextBox(
                            text: best.string,
                            confidence: best.confidence,
                            normalizedRect: obs.boundingBox
                        )
                    )
                }
            }
        }

        request.recognitionLevel = runFullOCR ? .accurate : .fast
        request.usesLanguageCorrection = useLanguageCorrection ?? runFullOCR
        let valid = languages.filter { Self.supportedLanguagesCache.contains($0) }
        if !valid.isEmpty {
            request.recognitionLanguages = valid
        }

        let handler = VNImageRequestHandler(cgImage: targetImage, options: [:])
        try? handler.perform([request])

        let medianAngle: Double = {
            guard angles.count >= 2 else { return angles.first ?? 0.0 }
            let sorted = angles.sorted()
            return sorted[sorted.count / 2]
        }()

        return (medianAngle, boxes)
    }

    /// Classifies a scanned page into `.color24` (color banners/charts/stamps), `.grayscale8` (shaded boxes/diagrams/B&W photos),
    /// or `.mono1` (pure black text/line art on white paper) on a 720px area-averaged proxy (<2 ms/page).
    public static func classifyPageColorMode(_ image: CGImage) -> ScanColorMode {
        if image.bitsPerComponent == 1 { return .mono1 }
        let isAlreadyMonochrome = (image.colorSpace?.model == .monochrome)

        let tw = min(720, max(64, image.width))
        let th = max(64, Int((Double(tw) * Double(image.height) / Double(max(1, image.width))).rounded()))
        var rgba = [UInt8](repeating: 255, count: tw * th * 4)
        let rendered = rgba.withUnsafeMutableBytes { ptr -> Bool in
            guard let ctx = CGContext(
                data: ptr.baseAddress,
                width: tw,
                height: th,
                bitsPerComponent: 8,
                bytesPerRow: tw * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
            ) else { return false }
            ctx.interpolationQuality = .high
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: tw, height: th))
            return true
        }
        guard rendered else { return .color24 }

        let mx = max(2, tw / 40)
        let my = max(2, th / 40)
        let iw = max(1, tw - 2 * mx)
        let ih = max(1, th - 2 * my)
        let interiorPixels = iw * ih

        var luma = [UInt8](repeating: 255, count: tw * th)
        var hist = [Int](repeating: 0, count: 256)
        var colorCount = 0
        var vividCount = 0

        let gridCols = max(1, (iw + 15) / 16)
        let gridRows = max(1, (ih + 15) / 16)
        var cellColorHits = isAlreadyMonochrome ? [] : [Int](repeating: 0, count: gridCols * gridRows)
        var cellPixelCounts = isAlreadyMonochrome ? [] : [Int](repeating: 0, count: gridCols * gridRows)

        for y in 0..<th {
            let rowOff = y * tw
            let inY = (y >= my && y < th - my)
            let gr = inY ? (y - my) / 16 : 0
            for x in 0..<tw {
                let idx = (rowOff + x) * 4
                let r = Int(rgba[idx])
                let g = Int(rgba[idx + 1])
                let b = Int(rgba[idx + 2])
                let yy = (77 * r + 150 * g + 29 * b + 128) >> 8
                let u = UInt8(clamping: yy)
                luma[rowOff + x] = u

                if inY && x >= mx && x < tw - mx {
                    hist[Int(u)] += 1
                    if !isAlreadyMonochrome {
                        let cellIdx = gr * gridCols + ((x - mx) / 16)
                        cellPixelCounts[cellIdx] += 1
                        if yy >= 25 && yy <= 246 {
                            let c = max(r, max(g, b)) - min(r, min(g, b))
                            if c >= 26 {
                                colorCount += 1
                                cellColorHits[cellIdx] += 1
                                if c >= 40 {
                                    vividCount += 1
                                }
                            }
                        }
                    }
                }
            }
        }

        if !isAlreadyMonochrome {
            let colorRatio = Double(colorCount) / Double(interiorPixels)
            let vividRatio = Double(vividCount) / Double(interiorPixels)
            var hasColorCluster = false
            for idx in 0..<cellColorHits.count {
                let area = cellPixelCounts[idx]
                if area >= 64 && cellColorHits[idx] * 100 >= area * 22 {
                    hasColorCluster = true
                    break
                }
            }
            if vividRatio >= 0.0004 || colorRatio >= 0.0020 || hasColorCluster {
                return .color24
            }
        }

        // Paper background tone `p85` + local illumination floor `paperFloorP20` across 64x64 tiles
        var acc = 0
        var p85 = 255
        let target85 = interiorPixels * 85 / 100
        for v in 0..<256 {
            acc += hist[v]
            if acc >= target85 { p85 = v; break }
        }

        var paperTileP90s: [Int] = []
        var tileHist = [Int](repeating: 0, count: 256)
        var ty = my
        while ty + 32 <= th - my {
            let tyEnd = min(th - my, ty + 64)
            var tx = mx
            while tx + 32 <= tw - mx {
                let txEnd = min(tw - mx, tx + 64)
                for k in 0..<256 { tileHist[k] = 0 }
                var tCount = 0
                for y in ty..<tyEnd {
                    let rowOff = y * tw
                    for x in tx..<txEnd {
                        tileHist[Int(luma[rowOff + x])] += 1
                        tCount += 1
                    }
                }
                var tAcc = 0
                var tP90 = 255
                let tTarget = tCount * 90 / 100
                for v in 0..<256 {
                    tAcc += tileHist[v]
                    if tAcc >= tTarget { tP90 = v; break }
                }
                if tP90 >= 225 {
                    paperTileP90s.append(tP90)
                }
                tx += 64
            }
            ty += 64
        }
        paperTileP90s.sort()
        let paperFloorP20 = paperTileP90s.count >= 4 ? paperTileP90s[paperTileP90s.count / 5] : p85
        let grayCeil = max(175, min(p85 - 4, paperFloorP20 - 3))

        // 1. Flat interior mid-gray pixels (catches shaded textbook callouts/Gantt boxes/watermarks/smooth photos
        //    while excluding 2-4px optical/guided-filter halos adjacent to dark black ink strokes `< 100`)
        var flatMidGray = 0
        let yStart = max(4, my)
        let yEnd = min(th - 4, th - my)
        let xStart = max(4, mx)
        let xEnd = min(tw - 4, tw - mx)
        if yStart < yEnd && xStart < xEnd {
            for y in yStart..<yEnd {
                let rPrev = (y - 1) * tw
                let rCurr = y * tw
                let rNext = (y + 1) * tw
                for x in xStart..<xEnd {
                    let c = Int(luma[rCurr + x])
                    guard c >= 115 && c <= grayCeil else { continue }
                    let v0 = Int(luma[rPrev + x - 1]), v1 = Int(luma[rPrev + x]), v2 = Int(luma[rPrev + x + 1])
                    let v3 = Int(luma[rCurr + x - 1]),                             v5 = Int(luma[rCurr + x + 1])
                    let v6 = Int(luma[rNext + x - 1]), v7 = Int(luma[rNext + x]), v8 = Int(luma[rNext + x + 1])
                    let lo = min(c, min(min(v0, v1), min(v2, v3)), min(min(v5, v6), min(v7, v8)))
                    let hi = max(c, max(max(v0, v1), max(v2, v3)), max(max(v5, v6), max(v7, v8)))
                    guard hi - lo <= 12 else { continue }
                    var nearDarkStroke = false
                    outer9: for dy in -4...4 {
                        let row9 = (y + dy) * tw
                        for dx in -4...4 {
                            if Int(luma[row9 + x + dx]) < 100 {
                                nearDarkStroke = true
                                break outer9
                            }
                        }
                    }
                    if !nearDarkStroke {
                        flatMidGray += 1
                    }
                }
            }
        }

        // 2. High-texture grayscale photo blocks (8x8 blocks with no white paper and not solid black text)
        var photoMidBlocks = 0
        var totalBlocks = 0
        let photoCeil = grayCeil - 10
        var by = my
        while by + 8 <= th - my {
            var bx = mx
            while bx + 8 <= tw - mx {
                var bMax = 0
                var bSum = 0
                for y in by..<(by + 8) {
                    let rowOff = y * tw
                    for x in bx..<(bx + 8) {
                        let v = Int(luma[rowOff + x])
                        if v > bMax { bMax = v }
                        bSum += v
                    }
                }
                totalBlocks += 1
                if bMax <= photoCeil && (bSum >> 6) >= 55 {
                    photoMidBlocks += 1
                }
                bx += 8
            }
            by += 8
        }

        let flatGrayRatio = Double(flatMidGray) / Double(interiorPixels)
        let photoBlockRatio = Double(photoMidBlocks) / Double(max(1, totalBlocks))
        if flatGrayRatio >= 0.0018 || photoBlockRatio >= 0.0040 {
            return .grayscale8
        }
        return .mono1
    }

    /// Maps nominal JPEG quality (0.0...1.0, IJG/libjpeg convention where 0.85 ≈ standard high quality)
    /// onto Apple ImageIO's non-linear `kCGImageDestinationLossyCompressionQuality` scale so `0.85` produces
    /// `DQT ≈ [5, 5, ...]` instead of `DQT = [1, 1, 1, ...]` (`libjpeg Q=99` 2x file bloat).
    public static func calibratedImageIOJPEGQuality(_ nominalQuality: Double) -> Double {
        let q = max(0.1, min(1.0, nominalQuality))
        if q >= 0.995 { return 1.0 }
        if q <= 0.50 { return max(0.15, q * 0.50) }
        if q <= 0.85 { return 0.25 + (q - 0.50) * (0.29 / 0.35) }
        if q <= 0.95 { return 0.54 + (q - 0.85) * (0.20 / 0.10) }
        return min(0.98, 0.74 + (q - 0.95) * (0.24 / 0.045))
    }

    private static func encodeJPEGData(_ image: CGImage, dpi: Int, quality: Double, keepJFIF: Bool = false) -> Data? {
        let mutableData = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(
            mutableData,
            UTType.jpeg.identifier as CFString,
            1,
            nil
        ) else {
            return nil
        }
        let props: [CFString: Any] = [
            kCGImagePropertyDPIWidth: dpi,
            kCGImagePropertyDPIHeight: dpi,
            kCGImageDestinationLossyCompressionQuality: Self.calibratedImageIOJPEGQuality(quality)
        ]
        CGImageDestinationAddImage(dest, image, props as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return LosslessJPEGOptimizer.optimize(mutableData as Data, keepJFIF: keepJFIF)
    }

    // MARK: - Searchable PDF & Image Output Writers

    private func writeOutputs(
        pages: [ProcessedPageResult],
        directory: URL,
        baseName: String,
        format: OutputFileFormat,
        pdfJPEGQuality: Double,
        explicitOutputFilePath: String? = nil
    ) throws -> [URL] {
        switch format {
        case .searchablePDF:
            let targetURL: URL
            if let explicit = explicitOutputFilePath, !explicit.isEmpty {
                let expanded = (explicit as NSString).expandingTildeInPath
                let explicitURL = URL(fileURLWithPath: expanded)
                try FileManager.default.createDirectory(
                    at: explicitURL.deletingLastPathComponent(),
                    withIntermediateDirectories: true
                )
                targetURL = explicitURL
            } else {
                targetURL = Self.uniqueFileURL(directory: directory, baseName: baseName, ext: "pdf")
            }
            try Self.writeSearchablePDF(pages: pages, to: targetURL, jpegQuality: pdfJPEGQuality)
            return [targetURL]

        case .multiPageTIFF:
            let targetURL = Self.uniqueFileURL(directory: directory, baseName: baseName, ext: "tiff")
            guard let dest = CGImageDestinationCreateWithURL(
                targetURL as CFURL,
                UTType.tiff.identifier as CFString,
                pages.count,
                nil
            ) else {
                throw DS785WBridgeError.scanFailed(message: "TIFF 출력 생성 실패")
            }
            for p in pages {
                let props: [CFString: Any] = [
                    kCGImagePropertyDPIWidth: p.dpi,
                    kCGImagePropertyDPIHeight: p.dpi
                ]
                CGImageDestinationAddImage(dest, p.cgImage, props as CFDictionary)
            }
            guard CGImageDestinationFinalize(dest) else {
                throw DS785WBridgeError.scanFailed(message: "TIFF 파일 저장 실패")
            }
            return [targetURL]

        case .losslessPNGFolder, .jpegFolder:
            let isPNG = (format == .losslessPNGFolder)
            let utType = isPNG ? UTType.png : UTType.jpeg
            let ext = isPNG ? "png" : "jpg"
            var written: [URL] = []

            for p in pages {
                let name = pages.count == 1 ? baseName : String(format: "%@_p%03d", baseName, p.pageNumber)
                let fileURL = Self.uniqueFileURL(directory: directory, baseName: name, ext: ext)
                if !isPNG, let preEncoded = p.preEncodedJPEGData {
                    if (try? preEncoded.write(to: fileURL, options: .atomic)) != nil {
                        written.append(fileURL)
                        continue
                    }
                }
                guard let dest = CGImageDestinationCreateWithURL(
                    fileURL as CFURL,
                    utType.identifier as CFString,
                    1,
                    nil
                ) else {
                    continue
                }
                var props: [CFString: Any] = [
                    kCGImagePropertyDPIWidth: p.dpi,
                    kCGImagePropertyDPIHeight: p.dpi
                ]
                if !isPNG {
                    props[kCGImageDestinationLossyCompressionQuality] = Self.calibratedImageIOJPEGQuality(pdfJPEGQuality)
                }
                CGImageDestinationAddImage(dest, p.cgImage, props as CFDictionary)
                if CGImageDestinationFinalize(dest) {
                    written.append(fileURL)
                }
            }
            return written
        }
    }

    public static func writeSearchablePDF(
        pages: [ProcessedPageResult],
        to outputURL: URL,
        jpegQuality: Double = 0.93
    ) throws {
        var defaultBox = CGRect(x: 0, y: 0, width: 595, height: 842)
        guard let consumer = CGDataConsumer(url: outputURL as CFURL),
              let pdfCtx = CGContext(consumer: consumer, mediaBox: &defaultBox, nil) else {
            throw DS785WBridgeError.scanFailed(message: "PDF 컨텍스트를 생성할 수 없습니다: \(outputURL.path)")
        }

        for page in pages {
            let dpi = CGFloat(max(50, page.dpi))
            let widthPt = CGFloat(page.cgImage.width) * 72.0 / dpi
            let heightPt = CGFloat(page.cgImage.height) * 72.0 / dpi
            var mediaBox = CGRect(x: 0, y: 0, width: widthPt, height: heightPt)

            // Per-page mediaBox must exactly match the cropped sheet's physical size (pixels * 72 / dpi).
            // NOTE: `beginPDFPage` expects `kCGPDFContextMediaBox` as `CFData`-wrapped `CGRect`; passing `NSValue`
            // is silently ignored and falls back to the context's default A4 box (image drawn bottom-left with empty margins).
            pdfCtx.beginPage(mediaBox: &mediaBox)

            // 1. Embed compressed `/DCTDecode` JPEG stream directly without pixel decoding;
            // 1-bit monochrome pages skip JPEG and embed natively as 100% lossless `/FlateDecode` bitmaps.
            let drawImage: CGImage = {
                guard jpegQuality < 0.999, page.cgImage.bitsPerComponent > 1 else { return page.cgImage }
                let jpegData: Data? = page.preEncodedJPEGData
                    ?? encodeJPEGData(page.cgImage, dpi: page.dpi, quality: jpegQuality, keepJFIF: false)
                guard let jpegData else { return page.cgImage }
                if let provider = CGDataProvider(data: jpegData as CFData),
                   let directDCT = CGImage(
                       jpegDataProviderSource: provider,
                       decode: nil,
                       shouldInterpolate: true,
                       intent: .defaultIntent
                   ) {
                    return directDCT
                }
                let noCache = [kCGImageSourceShouldCache: false] as CFDictionary
                if let src = CGImageSourceCreateWithData(jpegData as CFData, noCache),
                   let compressed = CGImageSourceCreateImageAtIndex(src, 0, noCache) {
                    return compressed
                }
                return page.cgImage
            }()
            pdfCtx.draw(drawImage, in: mediaBox)

            // 2. Overlay invisible, selectable & Spotlight-searchable CoreText layer aligned to Vision bounding boxes
            // Uses one shared font & single saveGState/restoreGState per page to keep PDF streams compact.
            if !page.textBoxes.isEmpty {
                pdfCtx.saveGState()
                pdfCtx.setTextDrawingMode(.invisible)
                for box in page.textBoxes where !box.text.isEmpty {
                    let targetRect = CGRect(
                        x: box.normalizedRect.origin.x * widthPt,
                        y: box.normalizedRect.origin.y * heightPt,
                        width: max(4, box.normalizedRect.width * widthPt),
                        height: max(4, box.normalizedRect.height * heightPt)
                    )
                    drawInvisibleSearchableString(box.text, in: targetRect, context: pdfCtx)
                }
                pdfCtx.restoreGState()
            }

            pdfCtx.endPDFPage()
        }

        pdfCtx.closePDF()
    }

    private static let sharedInvisibleOCRFont: CTFont = CTFontCreateWithName("AppleSDGothicNeo-Regular" as CFString, 10.0, nil)

    private static func drawInvisibleSearchableString(_ text: String, in rect: CGRect, context: CGContext) {
        let attrs: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): sharedInvisibleOCRFont
        ]
        let attrStr = NSAttributedString(string: text, attributes: attrs)
        let line = CTLineCreateWithAttributedString(attrStr)
        let naturalWidth = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
        let scaleY = max(0.4, rect.height * 0.082)
        let scaleX = naturalWidth > 1.0 ? (rect.width / naturalWidth) : scaleY

        context.textMatrix = CGAffineTransform(
            a: scaleX, b: 0,
            c: 0, d: scaleY,
            tx: rect.minX, ty: rect.minY + rect.height * 0.15
        )
        CTLineDraw(line, context)
    }

    // MARK: - Smart Filename & Title Builder

    public static func extractSmartTitle(from fullText: String) -> String? {
        let lines = fullText
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { $0.count >= 2 }

        let maxLength = 40
        let bracketPairs: [(Character, Character)] = [("(", ")"), ("[", "]"), ("{", "}"), ("（", "）")]

        for line in lines.prefix(8) {
            let cleaned = line
                .replacingOccurrences(of: #"[\\/:*?"<>|\r\n\t]+"#, with: " ", options: .regularExpression)
                .replacingOccurrences(of: #"\s+"#, with: "_", options: .regularExpression)
                .trimmingCharacters(in: CharacterSet(charactersIn: "._- "))
            guard cleaned.count >= 2 else { continue }
            guard cleaned.count > maxLength else { return cleaned }

            var truncated = String(cleaned.prefix(maxLength))
            var didBracketTrim = false
            for (openCh, closeCh) in bracketPairs {
                var openIndices: [String.Index] = []
                for idx in truncated.indices {
                    let ch = truncated[idx]
                    if ch == openCh {
                        openIndices.append(idx)
                    } else if ch == closeCh, !openIndices.isEmpty {
                        openIndices.removeLast()
                    }
                }
                if let unmatchedIdx = openIndices.first {
                    let offset = truncated.distance(from: truncated.startIndex, to: unmatchedIdx)
                    if offset >= 6 {
                        truncated = String(truncated[..<unmatchedIdx])
                    } else {
                        truncated.removeAll { $0 == openCh || $0 == closeCh }
                    }
                    didBracketTrim = true
                }
            }
            if !didBracketTrim, let lastUnderscore = truncated.lastIndex(of: "_") {
                let offset = truncated.distance(from: truncated.startIndex, to: lastUnderscore)
                if offset >= 14 {
                    truncated = String(truncated[..<lastUnderscore])
                }
            }
            let finalTitle = truncated.trimmingCharacters(in: CharacterSet(charactersIn: "._- ()[]{}（）"))
            if finalTitle.count >= 2 {
                return finalTitle
            }
        }
        return nil
    }

    public static func buildBaseFilename(
        template: String,
        presetName: String,
        ocrTitle: String?,
        pageCount: Int,
        now: Date = Date()
    ) -> String {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = .current
        let comps = cal.dateComponents([.year, .month, .day, .hour, .minute, .second], from: now)
        let dateStr = String(
            format: "%04d-%02d-%02d",
            comps.year ?? 2026,
            comps.month ?? 1,
            comps.day ?? 1
        )
        let timeStr = String(
            format: "%02d%02d%02d",
            comps.hour ?? 0,
            comps.minute ?? 0,
            comps.second ?? 0
        )

        let safePreset = presetName
            .replacingOccurrences(of: #"[^\p{L}\p{N}_-]+"#, with: "_", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "_"))
        let safeTitle = (ocrTitle?.isEmpty == false) ? ocrTitle! : ""

        let expanded = template
            .replacingOccurrences(of: "{date}", with: dateStr)
            .replacingOccurrences(of: "{time}", with: timeStr)
            .replacingOccurrences(of: "{preset}", with: safePreset)
            .replacingOccurrences(of: "{ocr_title}", with: safeTitle)
            .replacingOccurrences(of: "{pages}", with: "\(pageCount)p")
            .replacingOccurrences(of: #"[\\/:*?"<>|]+"#, with: "_", options: .regularExpression)
            .replacingOccurrences(of: #"__+"#, with: "_", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "._- "))

        return expanded.isEmpty ? "DS785W_\(dateStr)_\(timeStr)" : expanded
    }

    private static func uniqueFileURL(directory: URL, baseName: String, ext: String) -> URL {
        let fm = FileManager.default
        var candidate = directory.appendingPathComponent("\(baseName).\(ext)")
        var suffix = 2
        while fm.fileExists(atPath: candidate.path) {
            candidate = directory.appendingPathComponent("\(baseName)_\(suffix).\(ext)")
            suffix += 1
        }
        return candidate
    }
}
