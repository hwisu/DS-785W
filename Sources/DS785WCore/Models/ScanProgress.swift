import Foundation

/// Live scan progress shown in the app while sheets feed and pages are processed.
/// "Sides" are single images (a duplex sheet produces 2 sides).
public struct ScanProgress: Sendable, Equatable {
    public enum Phase: String, Sendable {
        case connecting
        case feeding
        case finishing
        case writing
        case done
        case failed

        public var displayName: String {
            switch self {
            case .connecting: return "스캐너 연결 중"
            case .feeding: return "급지·수신 중"
            case .finishing: return "남은 페이지 처리 중"
            case .writing: return "PDF 저장 중"
            case .done: return "완료"
            case .failed: return "실패"
            }
        }
    }

    public var phase: Phase
    /// Sides received from the scanner so far.
    public var receivedSides: Int
    /// Sides fully processed (including blank sides that were skipped).
    public var processedSides: Int
    /// Blank sides removed.
    public var blankSides: Int
    /// Final output file (set when `phase == .done`).
    public var outputPath: String?

    public init(
        phase: Phase = .connecting,
        receivedSides: Int = 0,
        processedSides: Int = 0,
        blankSides: Int = 0,
        outputPath: String? = nil
    ) {
        self.phase = phase
        self.receivedSides = receivedSides
        self.processedSides = processedSides
        self.blankSides = blankSides
        self.outputPath = outputPath
    }

    /// Processed / received (0...1), `nil` before the first side arrives (indeterminate).
    public var fractionProcessed: Double? {
        switch phase {
        case .done: return 1.0
        case .writing: return receivedSides > 0 ? 1.0 : nil
        default:
            guard receivedSides > 0 else { return nil }
            return min(1.0, Double(processedSides) / Double(receivedSides))
        }
    }

    public var keptSides: Int { max(0, processedSides - blankSides) }
}

/// Pipeline-level per-page events (emitted from worker tasks; thread-safe consumers required).
public enum PipelineProgressEvent: Sendable {
    case pageFinished(blank: Bool)
    case writingOutput(pages: Int)
}

/// Thread-safe accumulator: the scanner transfer queue reports received sides while pipeline tasks report finished pages.
public final class ScanProgressTracker: @unchecked Sendable {
    private let lock = NSLock()
    private var state = ScanProgress()
    private let onChange: ((ScanProgress) -> Void)?

    public init(onChange: ((ScanProgress) -> Void)?) {
        self.onChange = onChange
    }

    public var snapshot: ScanProgress {
        lock.lock()
        defer { lock.unlock() }
        return state
    }

    public func update(_ mutate: (inout ScanProgress) -> Void) {
        lock.lock()
        mutate(&state)
        let copy = state
        lock.unlock()
        onChange?(copy)
    }

    public func sideReceived() {
        update {
            $0.receivedSides += 1
            if $0.phase == .connecting { $0.phase = .feeding }
        }
    }

    public func handle(_ event: PipelineProgressEvent) {
        update {
            switch event {
            case let .pageFinished(blank):
                $0.processedSides += 1
                if blank { $0.blankSides += 1 }
            case .writingOutput:
                $0.phase = .writing
            }
        }
    }
}
