import CDS785WUSB
import CoreFoundation
import CoreGraphics
import Darwin
import Foundation

// MARK: - ESC/I-2 Wire Token Codec

public enum ESCI2Token: Equatable, Sendable {
    case fourCC(String)
    case int(Int)
    case bytes(Data)

    public var fourCCValue: String? {
        if case let .fourCC(s) = self { return s }
        return nil
    }

    public var intValue: Int? {
        if case let .int(v) = self { return v }
        return nil
    }

    public var bytesValue: Data? {
        if case let .bytes(d) = self { return d }
        return nil
    }

    public var stringValue: String? {
        switch self {
        case let .bytes(d):
            return String(decoding: d, as: UTF8.self)
                .trimmingCharacters(in: CharacterSet.controlCharacters.union(.whitespaces))
        case let .fourCC(s):
            return s.trimmingCharacters(in: .whitespaces)
        case let .int(v):
            return "\(v)"
        }
    }
}

public struct ESCI2ReplyHeader: Sendable {
    public let command: String
    public let dataLength: Int
    public let errorUnit: String?
    public let errorCode: String?
    public let notReady: String?
    public let attention: String?
    public let paramOK: Bool?
    public let surface: ScannedSurface?
    public let pageStart: (width: Int, dummyBytesPerLine: Int, height: Int)?
    public let pageEnd: (width: Int, height: Int)?
    public let leftCount: Int?
    public let docFlags: String?
    public let doubleFeed: Bool
    public let suspended: Bool
}

/// Clean-room 4-byte-aligned ASCII token encoder & parser for the ESC/I-2 wire protocol.
public enum ESCI2WireCodec {
    public static func encodeFourCC(_ s: String) -> Data {
        var bytes = Array(s.utf8.prefix(4))
        while bytes.count < 4 { bytes.append(0x20) } // space-padded on right
        return Data(bytes)
    }

    public static func encodeDecimal(_ v: Int) -> Data {
        let clamped = max(0, min(999, v))
        return Data(String(format: "d%03u", clamped).utf8)
    }

    public static func encodeInt(_ v: Int) -> Data {
        if v < 0 {
            let mag = min(999_999, -v)
            return Data(String(format: "i-%06d", mag).utf8)
        } else {
            let mag = min(9_999_999, v)
            return Data(String(format: "i%07d", mag).utf8)
        }
    }

    /// Encodes integers using ESC/I-2's canonical wire convention: `d%03u` for `0...999` and `i%07d` / `i-%06d` otherwise.
    public static func encodeNumber(_ v: Int) -> Data {
        if v >= 0 && v <= 999 {
            return encodeDecimal(v)
        }
        return encodeInt(v)
    }

    public static func encodeHex(_ v: Int) -> Data {
        let clamped = max(0, min(0x0FFF_FFFF, v))
        return Data(String(format: "x%07X", clamped).utf8)
    }

    public static func encodeData(_ payload: Data) -> Data {
        let count = min(0xFFF, payload.count)
        var out = Data(String(format: "h%03X", count).utf8)
        out.append(payload.prefix(count))
        let pad = (4 - (count & 3)) & 3
        if pad > 0 {
            out.append(contentsOf: repeatElement(UInt8(0), count: pad))
        }
        return out
    }

    public static func encodeRequestHeader(command: String, paramLength: Int) -> Data {
        var out = encodeFourCC(command)
        out.append(encodeHex(paramLength))
        return out
    }

    public static func parseTokens(_ data: Data, stopAtPadding: Bool = false) -> [ESCI2Token] {
        var tokens: [ESCI2Token] = []
        let bytes = [UInt8](data)
        let n = bytes.count
        var i = 0

        while i + 4 <= n {
            let lead = bytes[i]
            switch lead {
            case 0x64: // 'd' -> 4 bytes "d%03u"
                let s = String(decoding: bytes[(i + 1)..<(i + 4)], as: UTF8.self)
                tokens.append(.int(Int(s.trimmingCharacters(in: .whitespaces)) ?? 0))
                i += 4

            case 0x69: // 'i' -> 8 bytes "i%07d"
                guard i + 8 <= n else { return tokens }
                let s = String(decoding: bytes[(i + 1)..<(i + 8)], as: UTF8.self)
                tokens.append(.int(Int(s.trimmingCharacters(in: .whitespaces)) ?? 0))
                i += 8

            case 0x78: // 'x' -> 8 bytes "x%07X"
                guard i + 8 <= n else { return tokens }
                let s = String(decoding: bytes[(i + 1)..<(i + 8)], as: UTF8.self)
                tokens.append(.int(Int(s.trimmingCharacters(in: .whitespaces), radix: 16) ?? 0))
                i += 8

            case 0x68: // 'h' -> 4 + padded N bytes
                let lenStr = String(decoding: bytes[(i + 1)..<(i + 4)], as: UTF8.self)
                let payloadLen = Int(lenStr, radix: 16) ?? 0
                let start = i + 4
                let end = min(n, start + payloadLen)
                tokens.append(.bytes(Data(bytes[start..<end])))
                let step = 4 + ((payloadLen + 3) & ~3)
                i += max(4, step)

            default:
                let tag = String(decoding: bytes[i..<(i + 4)], as: UTF8.self)
                if stopAtPadding && tag == "#---" {
                    return tokens
                }
                tokens.append(.fourCC(tag))
                i += 4
            }
        }
        return tokens
    }

    public static func parseReplyHeader(_ header64: Data) -> ESCI2ReplyHeader {
        let bytes = [UInt8](header64)
        let cmd = bytes.count >= 4 ? String(decoding: bytes[0..<4], as: UTF8.self) : ""
        let dataLen: Int = {
            guard bytes.count >= 12, bytes[4] == 0x78 else { return 0 }
            let hex = String(decoding: bytes[5..<12], as: UTF8.self)
            return Int(hex, radix: 16) ?? 0
        }()

        let body = bytes.count > 12 ? Data(bytes[12..<min(64, bytes.count)]) : Data()
        let tokens = parseTokens(body, stopAtPadding: true)

        var errUnit: String?
        var errCode: String?
        var notReady: String?
        var attention: String?
        var paramOK: Bool?
        var surface: ScannedSurface?
        var pageStart: (Int, Int, Int)?
        var pageEnd: (Int, Int)?
        var leftCount: Int?
        var docFlags: String?
        var doubleFeed = false
        var suspended = false

        var idx = 0
        while idx < tokens.count {
            guard let tag = tokens[idx].fourCCValue else {
                idx += 1
                continue
            }
            switch tag {
            case "#err":
                if idx + 2 < tokens.count {
                    errUnit = tokens[idx + 1].fourCCValue
                    errCode = tokens[idx + 2].fourCCValue
                    idx += 3
                } else {
                    idx += 1
                }
            case "#nrd":
                if idx + 1 < tokens.count {
                    notReady = tokens[idx + 1].fourCCValue
                    idx += 2
                } else {
                    idx += 1
                }
            case "#atn":
                if idx + 1 < tokens.count {
                    attention = tokens[idx + 1].fourCCValue
                    idx += 2
                } else {
                    idx += 1
                }
            case "#par":
                if idx + 1 < tokens.count {
                    paramOK = (tokens[idx + 1].fourCCValue == "OK  ")
                    idx += 2
                } else {
                    idx += 1
                }
            case "#typ":
                if idx + 1 < tokens.count {
                    let s = tokens[idx + 1].fourCCValue
                    if s == "IMGA" { surface = .front }
                    else if s == "IMGB" { surface = .back }
                    idx += 2
                } else {
                    idx += 1
                }
            case "#pst":
                if idx + 3 < tokens.count,
                   let w = tokens[idx + 1].intValue,
                   let dummy = tokens[idx + 2].intValue,
                   let h = tokens[idx + 3].intValue {
                    pageStart = (w, dummy, h)
                    idx += 4
                } else {
                    idx += 1
                }
            case "#pen":
                if idx + 2 < tokens.count,
                   let w = tokens[idx + 1].intValue,
                   let h = tokens[idx + 2].intValue {
                    pageEnd = (w, h)
                    idx += 3
                } else {
                    pageEnd = (0, 0)
                    idx += 1
                }
            case "#lft":
                if idx + 1 < tokens.count, let v = tokens[idx + 1].intValue {
                    leftCount = v
                    idx += 2
                } else {
                    idx += 1
                }
            case "#doc":
                if idx + 1 < tokens.count {
                    if let d = tokens[idx + 1].bytesValue {
                        docFlags = String(decoding: d, as: UTF8.self)
                    } else if let s = tokens[idx + 1].fourCCValue {
                        docFlags = s
                    }
                    idx += 2
                } else {
                    idx += 1
                }
            case "#dfi":
                if idx + 1 < tokens.count {
                    doubleFeed = (tokens[idx + 1].fourCCValue == "DFED")
                    idx += 2
                } else {
                    idx += 1
                }
            case "#sus":
                suspended = true
                idx += 1
            default:
                idx += 1
            }
        }

        return ESCI2ReplyHeader(
            command: cmd,
            dataLength: dataLen,
            errorUnit: errUnit,
            errorCode: errCode,
            notReady: notReady,
            attention: attention,
            paramOK: paramOK,
            surface: surface,
            pageStart: pageStart,
            pageEnd: pageEnd,
            leftCount: leftCount,
            docFlags: docFlags,
            doubleFeed: doubleFeed,
            suspended: suspended
        )
    }

    /// Groups a flat token stream into `(key: "#...", args: [...])` sections.
    public static func parseSections(_ data: Data) -> [(key: String, args: [ESCI2Token])] {
        let tokens = parseTokens(data, stopAtPadding: false)
        var sections: [(String, [ESCI2Token])] = []
        var curKey: String?
        var curArgs: [ESCI2Token] = []

        for tok in tokens {
            if case let .fourCC(s) = tok, s.hasPrefix("#") {
                if let k = curKey {
                    sections.append((k, curArgs))
                }
                curKey = s
                curArgs = []
            } else if curKey != nil {
                curArgs.append(tok)
            }
        }
        if let k = curKey {
            sections.append((k, curArgs))
        }
        return sections
    }

    public static func mapWireErrorCode(_ code: String) -> Int32 {
        switch code {
        case "PE  ": return 302
        case "PJ  ": return 303
        case "DFED": return 304
        case "OPN ": return 305
        case "DTCL": return 307
        case "LOCK": return 308
        case "LTF ": return 310
        case "ERR ": return 315
        case "CS  ": return 316
        case "PPRT": return 317
        case "GAP ": return 318
        case "POSE": return 320
        case "SEP ": return 321
        case "ETS ": return 322
        case "LIFT": return 323
        case "PRMW": return 326
        case "PSKW": return 327
        case "PES ": return 328
        default: return 202
        }
    }
}

// MARK: - Transport Abstraction (IOKit USB Bulk, TCP 1865 ISPacket, and Unit-Test Mock)

/// Measured live link latency & throughput metrics for dynamic buffer (`#BSZ`) and polling adaptation.
public struct NetworkLinkMetrics: Equatable, Sendable {
    public var rttMs: Double
    public var throughputBytesPerSec: Double
    public var stallCount: Int

    public init(rttMs: Double = 12.0, throughputBytesPerSec: Double = 0.0, stallCount: Int = 0) {
        self.rttMs = rttMs
        self.throughputBytesPerSec = throughputBytesPerSec
        self.stallCount = stallCount
    }
}

/// Thread-safe per-host cache of measured Wi-Fi link speed so subsequent scans and background watchers
/// start with optimal `#BSZ` and polling intervals immediately.
public final class NetworkLinkMetricsCache: @unchecked Sendable {
    public static let shared = NetworkLinkMetricsCache()
    private let lock = NSLock()
    private var entries: [String: NetworkLinkMetrics] = [:]

    public func metrics(for host: String) -> NetworkLinkMetrics? {
        let key = ObjCInvoke.sanitizeHost(host).lowercased()
        guard !key.isEmpty else { return nil }
        return lock.withLock { entries[key] }
    }

    public func record(host: String, metrics: NetworkLinkMetrics) {
        let key = ObjCInvoke.sanitizeHost(host).lowercased()
        guard !key.isEmpty else { return }
        lock.withLock { entries[key] = metrics }
    }

    public func recordFailure(for host: String) {
        let key = ObjCInvoke.sanitizeHost(host).lowercased()
        guard !key.isEmpty else { return }
        lock.withLock {
            var cur = entries[key] ?? NetworkLinkMetrics(rttMs: 25.0, throughputBytesPerSec: 0, stallCount: 0)
            cur.stallCount = min(10, cur.stallCount + 1)
            cur.rttMs = min(120.0, max(cur.rttMs * 1.25, 35.0))
            entries[key] = cur
        }
    }

    public func clearFailureStalls(for host: String, observedRTTMs: Double? = nil) {
        let key = ObjCInvoke.sanitizeHost(host).lowercased()
        guard !key.isEmpty else { return }
        lock.withLock {
            var cur = entries[key] ?? NetworkLinkMetrics(rttMs: observedRTTMs ?? 12.0, throughputBytesPerSec: 0, stallCount: 0)
            cur.stallCount = 0
            if let rtt = observedRTTMs, rtt > 0 {
                cur.rttMs = (cur.rttMs * 0.7) + (rtt * 0.3)
            }
            entries[key] = cur
        }
    }
}

/// Dynamically computes `#BSZ` transfer chunk size, in-scan `IMG `/`BUSY` polling delay,
/// and background eSCL watch cadence from real measured network speed and RTT.
public enum AdaptiveTransferTuner {
    private static let networkBufferTiers: [Int] = [16_384, 32_768, 65_536, 131_072, 262_144]

    public static func recommendedBufferSize(isNetwork: Bool, metrics: NetworkLinkMetrics) -> Int {
        guard isNetwork else { return 1_048_576 } // USB 2.0/3.0 keeps full 1 MB bulk chunks

        var tierIndex: Int
        if metrics.throughputBytesPerSec > 0 {
            // Target ~35 ms wire flight time per chunk so Wi-Fi retransmits never cause long head-of-line stalls.
            let targetBytes = metrics.throughputBytesPerSec * 0.035
            tierIndex = 0
            for (idx, size) in networkBufferTiers.enumerated() {
                if Double(size) <= targetBytes {
                    tierIndex = idx
                }
            }
            if metrics.rttMs > 30.0 || metrics.stallCount > 0 {
                tierIndex = max(0, tierIndex - 1)
            }
        } else {
            // Initial scan before pixel chunks arrive: size from measured connect/handshake RTT.
            if metrics.rttMs <= 5.0 {
                tierIndex = 3 // 128 KB (promotes to 256 KB once > 6 MB/s throughput is measured)
            } else if metrics.rttMs <= 18.0 {
                tierIndex = 2 // 64 KB
            } else if metrics.rttMs <= 45.0 {
                tierIndex = 1 // 32 KB
            } else {
                tierIndex = 0 // 16 KB
            }
            if metrics.stallCount > 0 {
                tierIndex = max(0, tierIndex - 1)
            }
        }
        return networkBufferTiers[tierIndex]
    }

    /// Dynamically adapts hardware `#JPG` quality over Wi-Fi so 600 dpi scans don't saturate DS-785W SDRAM
    /// with 20+ MB/side Q98 sensor-noise streams while preserving full Q96–98 fidelity over USB.
    public static func recommendedHardwareJPEGQuality(
        requested: Int,
        isMacDirect: Bool,
        targetDPI: Int,
        hwDPI: Int,
        isNetwork: Bool,
        metrics: NetworkLinkMetrics
    ) -> Int {
        if !isNetwork {
            if isMacDirect {
                return targetDPI > hwDPI ? max(98, min(100, requested)) : max(96, min(98, requested))
            }
            return max(1, min(100, requested))
        }
        if isMacDirect && hwDPI >= 600 {
            if metrics.stallCount > 0
                || (metrics.throughputBytesPerSec > 0 && metrics.throughputBytesPerSec < 2_000_000)
                || metrics.rttMs > 30.0 {
                return 86
            }
            if metrics.throughputBytesPerSec >= 6_000_000
                || (metrics.throughputBytesPerSec <= 0 && metrics.rttMs <= 6.0) {
                return 92
            }
            return 90
        }
        let base = max(1, min(100, requested))
        if metrics.stallCount > 1 || (metrics.throughputBytesPerSec > 0 && metrics.throughputBytesPerSec < 1_500_000) {
            return min(base, 85)
        }
        return base
    }

    public static func recommendedPollDelay(
        isNetwork: Bool,
        metrics: NetworkLinkMetrics,
        consecutiveEmptyPolls: Int
    ) -> TimeInterval {
        guard isNetwork else {
            return consecutiveEmptyPolls >= 20 ? 0.004 : 0.0015
        }
        let baseMs = max(6.0, min(65.0, metrics.rttMs * 0.85))
        let multiplier: Double = {
            if consecutiveEmptyPolls < 6 { return 1.0 }
            if consecutiveEmptyPolls < 16 { return 1.5 }
            return 2.2
        }()
        return min(0.080, (baseMs * multiplier) / 1000.0)
    }

    public static func recommendedBackgroundWatchInterval(
        baseSeconds: Double,
        metrics: NetworkLinkMetrics?
    ) -> Double {
        let base = max(1.5, baseSeconds)
        guard let m = metrics else { return base }
        if m.stallCount > 0 || m.rttMs > 45.0 {
            return min(8.0, max(base * 2.0, 4.5))
        }
        if m.rttMs > 20.0 {
            return min(6.0, base * 1.4)
        }
        return base
    }
}

public enum USBPushScanEvent: Equatable, Sendable {
    case none
    case scanRequested(buttonID: Int)
    case stopRequested
    case statusChanged
    case disconnected
}

public protocol ESCI2ByteTransport: AnyObject {
    var isNetworkTransport: Bool { get }
    var currentLinkMetrics: NetworkLinkMetrics { get }
    func open() throws
    func close()
    func write(_ data: Data, committedReadLength: Int) throws
    func read(exact length: Int) throws -> Data
    func readInterrupt(maxLength: Int, timeoutMs: UInt32) throws -> Data?
}

public extension ESCI2ByteTransport {
    var currentLinkMetrics: NetworkLinkMetrics {
        NetworkLinkMetrics(rttMs: isNetworkTransport ? 12.0 : 1.0, throughputBytesPerSec: 0, stallCount: 0)
    }
    func readInterrupt(maxLength: Int, timeoutMs: UInt32) throws -> Data? { nil }
}

/// Pure-macOS IOKit USB bulk transport (`0x04B8:0x01A3`, Vendor-Specific Interface 0).
/// Requires zero Epson drivers or frameworks.
public final class NativeIOKitUSBTransport: ESCI2ByteTransport {
    public let isNetworkTransport = false
    public let locationID: UInt32
    private var handle: OpaquePointer?
    private let timeoutMs: UInt32 = 300_000

    public init(locationID: UInt32) {
        self.locationID = locationID
    }

    deinit { close() }

    public func open() throws {
        guard handle == nil else { return }
        var lastErrCode: Int32 = 203
        for profile in ScannerModelRegistry.shared.usbProfiles {
            var errCode: Int32 = 0
            if let h = ds785w_usb_open(profile.vendorID, profile.productID, locationID, &errCode) {
                handle = h
                return
            }
            if errCode != 0 {
                lastErrCode = errCode
            }
        }
        throw DS785WBridgeError.scannerOpenFailed(code: lastErrCode)
    }

    public func close() {
        if let h = handle {
            ds785w_usb_close(h)
            handle = nil
        }
    }

    public func write(_ data: Data, committedReadLength: Int) throws {
        guard let h = handle else { throw DS785WBridgeError.interfaceOpenFailed(code: 203) }
        guard !data.isEmpty else { return }
        let rc: Int32 = data.withUnsafeBytes { raw in
            ds785w_usb_write(h, raw.baseAddress, UInt32(data.count), timeoutMs)
        }
        if rc != 0 {
            throw DS785WBridgeError.scannerOpenFailed(code: 202)
        }
    }

    public func read(exact length: Int) throws -> Data {
        guard let h = handle else { throw DS785WBridgeError.interfaceOpenFailed(code: 203) }
        guard length > 0 else { return Data() }
        var buf = Data(count: length)
        var ioLen = UInt32(length)
        let rc: Int32 = buf.withUnsafeMutableBytes { raw in
            ds785w_usb_read(h, raw.baseAddress, &ioLen, timeoutMs)
        }
        if rc != 0 || Int(ioLen) != length {
            throw DS785WBridgeError.scannerOpenFailed(code: 202)
        }
        return buf
    }

    public var hasInterruptPipe: Bool {
        guard let h = handle else { return false }
        return ds785w_usb_has_interrupt_pipe(h) != 0
    }

    public func readInterrupt(maxLength: Int, timeoutMs: UInt32) throws -> Data? {
        guard let h = handle else { throw DS785WBridgeError.interfaceOpenFailed(code: 203) }
        guard maxLength > 0 else { return nil }
        var buf = Data(count: maxLength)
        var ioLen = UInt32(maxLength)
        let rc: Int32 = buf.withUnsafeMutableBytes { raw in
            ds785w_usb_read_interrupt(h, raw.baseAddress, &ioLen, timeoutMs)
        }
        if rc == 0 && ioLen > 0 {
            return Data(buf.prefix(Int(ioLen)))
        }
        if rc == 1 {
            return nil // Clean timeout with no interrupt packet
        }
        throw DS785WBridgeError.scannerOpenFailed(code: 202)
    }
}

/// Pure-macOS TCP port 1865 `ISPacket` transport with single-socket Plain/TLS auto-detection
/// and live EWMA RTT + throughput measurement for dynamic buffer & polling adaptation.
/// Requires zero Epson drivers or frameworks.
public final class NativeISNetworkTransport: ESCI2ByteTransport {
    public let isNetworkTransport = true
    public let host: String
    public let port: UInt16

    private var readStream: CFReadStream?
    private var writeStream: CFWriteStream?
    private var serverInfo: UInt8 = 0
    private var committedReadLength: Int = 0
    private var receiveOverflow = Data()
    private var isOpen = false
    private var pendingAsyncEventByte: UInt8?
    private var linkMetrics: NetworkLinkMetrics
    private var lastWriteTimestamp: CFAbsoluteTime = 0

    public var currentLinkMetrics: NetworkLinkMetrics { linkMetrics }

    public func consumeAsyncEventByte() -> UInt8? {
        defer { pendingAsyncEventByte = nil }
        return pendingAsyncEventByte
    }

    public init(host: String, port: UInt16 = DS785WConstants.esciNetworkPort) {
        let cleanHost = ObjCInvoke.sanitizeHost(host)
        self.host = cleanHost
        self.port = port
        self.linkMetrics = NetworkLinkMetricsCache.shared.metrics(for: cleanHost)
            ?? NetworkLinkMetrics(rttMs: 12.0, throughputBytesPerSec: 0, stallCount: 0)
    }

    deinit { close() }

    public func open() throws {
        if isOpen { return }
        guard !host.isEmpty else { throw DS785WBridgeError.interfaceInitFailed("빈 호스트 주소") }

        // Single-socket plain-TCP vs TLS auto-detection:
        // DS-family scanners (DS-785W / DS-575W / FF-680W) speak plain TCP on port 1865 and send
        // an unsolicited "IS" (0x49 0x53) 0x8000 welcome immediately upon connect. Peeking before
        // sending any TLS ClientHello prevents wedging/RST-ing the scanner's single-client socket.
        let (fd, connectRTTMs) = try Self.connectTCP(host: host, port: port, timeoutSeconds: 8)
        updateRTT(connectRTTMs)

        let serverSpokeISMagic = Self.peekISMagic(fd: fd, waitMs: 350)
        if serverSpokeISMagic {
            try handshakeOnConnectedSocket(fd: fd, useTLS: false)
            return
        }

        // Server remained silent waiting for client TLS ClientHello -> try TLS on this socket.
        do {
            try handshakeOnConnectedSocket(fd: fd, useTLS: true)
            return
        } catch let err as DS785WBridgeError {
            if case .scannerOpenFailed(304) = err { throw err }
            closeStreamsOnly()
        } catch {
            closeStreamsOnly()
        }

        // Fallback to a fresh plain-TCP connection after brief 150ms settle if slow plain server missed peek window.
        Thread.sleep(forTimeInterval: 0.15)
        let (fallbackFD, fallbackRTT) = try Self.connectTCP(host: host, port: port, timeoutSeconds: 8)
        updateRTT(fallbackRTT)
        try handshakeOnConnectedSocket(fd: fallbackFD, useTLS: false)
    }

    private func handshakeOnConnectedSocket(fd: Int32, useTLS: Bool) throws {
        var rUnmanaged: Unmanaged<CFReadStream>?
        var wUnmanaged: Unmanaged<CFWriteStream>?
        CFStreamCreatePairWithSocket(kCFAllocatorDefault, fd, &rUnmanaged, &wUnmanaged)
        guard let rStream = rUnmanaged?.takeRetainedValue(),
              let wStream = wUnmanaged?.takeRetainedValue() else {
            Darwin.close(fd)
            throw DS785WBridgeError.interfaceOpenFailed(code: 203)
        }
        let closeKey = CFStreamPropertyKey(rawValue: kCFStreamPropertyShouldCloseNativeSocket)
        CFReadStreamSetProperty(rStream, closeKey, kCFBooleanTrue)
        CFWriteStreamSetProperty(wStream, closeKey, kCFBooleanTrue)

        if useTLS {
            let sslOpts: [CFString: Any] = [
                kCFStreamSSLValidatesCertificateChain: NSNumber(value: false)
            ]
            let secLevelKey = CFStreamPropertyKey(rawValue: kCFStreamPropertySocketSecurityLevel)
            let sslSettingsKey = CFStreamPropertyKey(rawValue: kCFStreamPropertySSLSettings)
            CFReadStreamSetProperty(rStream, secLevelKey, StreamSocketSecurityLevel.negotiatedSSL.rawValue as CFString)
            CFWriteStreamSetProperty(wStream, secLevelKey, StreamSocketSecurityLevel.negotiatedSSL.rawValue as CFString)
            CFReadStreamSetProperty(rStream, sslSettingsKey, sslOpts as CFDictionary)
            CFWriteStreamSetProperty(wStream, sslSettingsKey, sslOpts as CFDictionary)
        }

        guard CFReadStreamOpen(rStream), CFWriteStreamOpen(wStream) else {
            CFReadStreamClose(rStream)
            CFWriteStreamClose(wStream)
            throw DS785WBridgeError.interfaceOpenFailed(code: 203)
        }
        self.readStream = rStream
        self.writeStream = wStream
        self.committedReadLength = 0
        self.receiveOverflow.removeAll(keepingCapacity: false)

        // 1. Read server greeting (cmd = 0x80)
        let greeting = try readISPacket()
        guard greeting.cmd == 0x80 else {
            throw DS785WBridgeError.scannerOpenFailed(code: 202)
        }
        self.serverInfo = greeting.headerByte4
        if greeting.payload.count >= 3, (greeting.payload[2] == 0x80 || greeting.payload[2] == 0x81) {
            throw DS785WBridgeError.scannerOpenFailed(code: 304)
        }

        // 2. Send startJob (cmd = 0x21, dataType = 0x00) and measure exact lock RTT
        let startPayload: Data = (serverInfo & 0x10) != 0
            ? Data([0x01, 0xA0, 0x04, 0x00, 0x00, 0x01, 0x2C]) // 300s timeout TLV
            : Data()
        let lockStart = CFAbsoluteTimeGetCurrent()
        try writeISPacket(cmd: 0x21, dataType: 0x00, payload: startPayload)

        let reply = try readNonAsyncISPacket()
        let lockRTTMs = (CFAbsoluteTimeGetCurrent() - lockStart) * 1000.0
        updateRTT(lockRTTMs)
        guard reply.cmd == 0xA1, reply.payload.first == 0x06 else {
            throw DS785WBridgeError.scannerOpenFailed(code: 101)
        }
        linkMetrics.stallCount = 0
        NetworkLinkMetricsCache.shared.record(host: host, metrics: linkMetrics)
        isOpen = true
    }

    private func updateRTT(_ sampleMs: Double) {
        guard sampleMs > 0.1 && sampleMs < 5000.0 else { return }
        if linkMetrics.rttMs <= 0 {
            linkMetrics.rttMs = sampleMs
        } else {
            linkMetrics.rttMs = (linkMetrics.rttMs * 0.70) + (sampleMs * 0.30)
        }
    }

    private func updateThroughput(bytes: Int, elapsedSeconds: Double) {
        guard bytes >= 4096 && elapsedSeconds > 0.0002 else { return }
        let sampleBps = Double(bytes) / elapsedSeconds
        if linkMetrics.throughputBytesPerSec <= 0 {
            linkMetrics.throughputBytesPerSec = sampleBps
        } else {
            linkMetrics.throughputBytesPerSec = (linkMetrics.throughputBytesPerSec * 0.65) + (sampleBps * 0.35)
        }
        NetworkLinkMetricsCache.shared.record(host: host, metrics: linkMetrics)
    }

    private static func peekISMagic(fd: Int32, waitMs: Int32) -> Bool {
        var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        let rc = poll(&pfd, 1, waitMs)
        guard rc > 0, (pfd.revents & Int16(POLLIN)) != 0 else { return false }
        var peek = [UInt8](repeating: 0, count: 2)
        let n = Darwin.recv(fd, &peek, 2, MSG_PEEK)
        return n >= 2 && peek[0] == 0x49 && peek[1] == 0x53
    }

    public func close() {
        if isOpen {
            _ = try? writeISPacket(cmd: 0x21, dataType: 0x01, payload: Data()) // endJob
            _ = try? readNonAsyncISPacket()
        }
        closeStreamsOnly()
    }

    private func closeStreamsOnly() {
        isOpen = false
        committedReadLength = 0
        receiveOverflow.removeAll(keepingCapacity: false)
        if let r = readStream {
            CFReadStreamClose(r)
            readStream = nil
        }
        if let w = writeStream {
            CFWriteStreamClose(w)
            writeStream = nil
        }
    }

    public func write(_ data: Data, committedReadLength expectedRead: Int) throws {
        var payload = Data(capacity: 8 + data.count)
        appendBE32(UInt32(data.count), to: &payload)
        appendBE32(UInt32(max(0, expectedRead)), to: &payload)
        payload.append(data)
        lastWriteTimestamp = CFAbsoluteTimeGetCurrent()
        try writeISPacket(cmd: 0x20, dataType: 0x00, payload: payload)
        if expectedRead > 0 {
            self.committedReadLength = expectedRead
        }
    }

    public func read(exact length: Int) throws -> Data {
        guard length > 0 else { return Data() }

        let readStart = CFAbsoluteTimeGetCurrent()
        let wasPureRead: Bool
        if committedReadLength > 0 {
            committedReadLength = max(0, committedReadLength - length)
            wasPureRead = false
        } else {
            var req = Data(capacity: 8)
            appendBE32(0, to: &req)
            appendBE32(UInt32(length), to: &req)
            try writeISPacket(cmd: 0x20, dataType: 0x00, payload: req)
            wasPureRead = true
        }

        var collected = Data(capacity: length)
        if !receiveOverflow.isEmpty {
            let take = min(length, receiveOverflow.count)
            collected.append(receiveOverflow.prefix(take))
            receiveOverflow.removeFirst(take)
        }

        while collected.count < length {
            let pkt = try readNonAsyncISPacket()
            guard pkt.cmd == 0xA0 else {
                NetworkLinkMetricsCache.shared.recordFailure(for: host)
                throw DS785WBridgeError.scannerOpenFailed(code: 202)
            }
            let need = length - collected.count
            if pkt.payload.count <= need {
                collected.append(pkt.payload)
            } else {
                collected.append(pkt.payload.prefix(need))
                receiveOverflow.append(pkt.payload.dropFirst(need))
            }
        }

        let now = CFAbsoluteTimeGetCurrent()
        if length <= 128 && !wasPureRead && lastWriteTimestamp > 0 {
            updateRTT((now - lastWriteTimestamp) * 1000.0)
            NetworkLinkMetricsCache.shared.record(host: host, metrics: linkMetrics)
        } else if length >= 4096 {
            updateThroughput(bytes: length, elapsedSeconds: now - readStart)
        }
        return collected
    }

    private func writeISPacket(cmd: UInt8, dataType: UInt8, payload: Data) throws {
        var hdr = Data(capacity: 12 + payload.count)
        hdr.append(contentsOf: [0x49, 0x53, cmd, dataType, 0x00, 0x0C])
        appendBE32(UInt32(payload.count), to: &hdr)
        hdr.append(contentsOf: [0x00, 0x00])
        hdr.append(payload)
        try writeRawExact(hdr)
    }

    private func readNonAsyncISPacket() throws -> (cmd: UInt8, dataType: UInt8, headerByte4: UInt8, payload: Data) {
        while true {
            let pkt = try readISPacket()
            if pkt.cmd == 0x90 {
                if let eventByte = pkt.payload.first {
                    pendingAsyncEventByte = eventByte
                }
                continue
            }
            return pkt
        }
    }

    private func readISPacket() throws -> (cmd: UInt8, dataType: UInt8, headerByte4: UInt8, payload: Data) {
        let hdr = try readRawExact(12)
        guard hdr[0] == 0x49, hdr[1] == 0x53 else {
            throw DS785WBridgeError.scannerOpenFailed(code: 202)
        }
        let cmd = hdr[2]
        let dataType = hdr[3]
        let byte4 = hdr[4]
        let payloadLen = (Int(hdr[6]) << 24) | (Int(hdr[7]) << 16) | (Int(hdr[8]) << 8) | Int(hdr[9])
        let maxAllowedPayload = (cmd == 0xA0) ? (2 * 1024 * 1024) : 65_536
        guard payloadLen >= 0, payloadLen <= maxAllowedPayload else {
            throw DS785WBridgeError.scannerOpenFailed(code: 202)
        }
        let payload = payloadLen > 0 ? try readRawExact(payloadLen) : Data()
        return (cmd, dataType, byte4, payload)
    }

    private func writeRawExact(_ data: Data) throws {
        guard let wStream = writeStream else { throw DS785WBridgeError.interfaceOpenFailed(code: 203) }
        try data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
            var sent = 0
            while sent < data.count {
                let n = CFWriteStreamWrite(wStream, base + sent, data.count - sent)
                if n <= 0 {
                    throw DS785WBridgeError.scannerOpenFailed(code: 202)
                }
                sent += n
            }
        }
    }

    private func readRawExact(_ length: Int) throws -> Data {
        guard let rStream = readStream else { throw DS785WBridgeError.interfaceOpenFailed(code: 203) }
        guard length > 0 else { return Data() }
        let chunkCap = min(length, 65_536)
        var out = Data(capacity: chunkCap)
        var chunk = [UInt8](repeating: 0, count: chunkCap)
        while out.count < length {
            let want = min(chunkCap, length - out.count)
            let n = chunk.withUnsafeMutableBufferPointer { buf -> CFIndex in
                guard let base = buf.baseAddress else { return -1 }
                return CFReadStreamRead(rStream, base, want)
            }
            if n <= 0 {
                throw DS785WBridgeError.scannerOpenFailed(code: 202)
            }
            out.append(contentsOf: chunk[0..<n])
        }
        return out
    }

    private func appendBE32(_ v: UInt32, to data: inout Data) {
        data.append(contentsOf: [
            UInt8((v >> 24) & 0xFF),
            UInt8((v >> 16) & 0xFF),
            UInt8((v >> 8) & 0xFF),
            UInt8(v & 0xFF)
        ])
    }

    private static func connectTCP(host: String, port: UInt16, timeoutSeconds: Int32) throws -> (fd: Int32, connectRTTMs: Double) {
        var hints = addrinfo(
            ai_flags: 0,
            ai_family: AF_UNSPEC,
            ai_socktype: SOCK_STREAM,
            ai_protocol: IPPROTO_TCP,
            ai_addrlen: 0,
            ai_canonname: nil,
            ai_addr: nil,
            ai_next: nil
        )
        var res: UnsafeMutablePointer<addrinfo>?
        let portStr = String(port)
        guard getaddrinfo(host, portStr, &hints, &res) == 0, let first = res else {
            throw DS785WBridgeError.interfaceOpenFailed(code: 203)
        }
        defer { freeaddrinfo(res) }

        var cur: UnsafeMutablePointer<addrinfo>? = first
        while let ai = cur {
            let fd = Darwin.socket(ai.pointee.ai_family, ai.pointee.ai_socktype, ai.pointee.ai_protocol)
            if fd >= 0 {
                var one: Int32 = 1
                setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
                setsockopt(fd, SOL_SOCKET, SO_KEEPALIVE, &one, socklen_t(MemoryLayout<Int32>.size))
                setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &one, socklen_t(MemoryLayout<Int32>.size))

                let flags = fcntl(fd, F_GETFL, 0)
                _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
                let t0 = CFAbsoluteTimeGetCurrent()
                let rc = Darwin.connect(fd, ai.pointee.ai_addr, ai.pointee.ai_addrlen)
                var connected = (rc == 0)
                if !connected && errno == EINPROGRESS {
                    var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
                    if poll(&pfd, 1, timeoutSeconds * 1000) > 0 {
                        var soErr: Int32 = 0
                        var soLen = socklen_t(MemoryLayout<Int32>.size)
                        if getsockopt(fd, SOL_SOCKET, SO_ERROR, &soErr, &soLen) == 0 && soErr == 0 {
                            connected = true
                        }
                    }
                }
                if connected {
                    let rttMs = max(0.5, (CFAbsoluteTimeGetCurrent() - t0) * 1000.0)
                    _ = fcntl(fd, F_SETFL, flags)
                    var tv = timeval(tv_sec: 45, tv_usec: 0)
                    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
                    setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
                    return (fd, rttMs)
                }
                Darwin.close(fd)
            }
            cur = ai.pointee.ai_next
        }
        NetworkLinkMetricsCache.shared.recordFailure(for: host)
        throw DS785WBridgeError.interfaceOpenFailed(code: 203)
    }
}

// MARK: - Standalone Native ESC/I-2 Session

/// Clean-room standalone ESC/I-2 hardware session supporting both USB (`IOKit`) and Wi-Fi (`TCP 1865 ISPacket`)
/// without requiring any Epson software or system frameworks.
public final class NativeESCI2Session {
    public static let supportedRegisterKeys: [String] = ESCI2RegisterGuide.sortedKeys(
        Array(Set(ESCI2Key.curatedCatalog.map(\.key) + [
            ESCI2Key.xResolution, ESCI2Key.yResolution,
            ESCI2Key.colorFormat, ESCI2Key.imageFormat, ESCI2Key.jpegQuality,
            ESCI2Key.gammaMode, ESCI2Key.colorMatrixMode,
            ESCI2Key.duplex, ESCI2Key.paperEndDetection,
            ESCI2Key.autoCropping, ESCI2Key.autoCroppingInscribed, ESCI2Key.overScan,
            ESCI2Key.skewCorrection, ESCI2Key.doubleFeedDetection,
            ESCI2Key.adfPaperProtection, ESCI2Key.laminatedPaperMode, ESCI2Key.eDocumentMode,
            ESCI2Key.pagesToBeScanned,
            ESCI2Key.documentTopCorrectionFront, ESCI2Key.documentTopCorrectionBack,
            ESCI2Key.documentDriveCorrectionFront,
            ESCI2Key.documentFeederBGLevelFront, ESCI2Key.documentFeederBGLevelBack,
            ESCI2Key.powerSaveTime, ESCI2Key.powerOffTime,
            ESCI2Key.sensorGlassDirtSensitivity, ESCI2Key.sensorGlassStatus,
            ESCI2Key.documentLoaded, ESCI2Key.errorStatus, ESCI2Key.errorCode,
            ESCI2Key.productName, ESCI2Key.productVersion, ESCI2Key.serialNumber,
            ESCI2Key.scanCounter, ESCI2Key.simplexScanCounter, ESCI2Key.duplexScanCounter,
            ESCI2Key.rollerKitCounter, ESCI2Key.rollerKitLifeLimit,
            ESCI2Key.paperJamCounter, ESCI2Key.ultraSonicDoubleFeedCounter,
            ESCI2Key.paperProtectionCounter
        ]))
    )

    public let target: ScannerConnectionTarget
    private var transport: ESCI2ByteTransport?
    private let injectedTransport: ESCI2ByteTransport?

    private var currentMode: Int = 0 // 0=none, 1=control(FS X), 2=inquiry(FS Y), 4=maintenance(FS Z)
    private var isOpen = false
    private var isCaptured = false
    public var isSessionOpenAndCaptured: Bool { isOpen && isCaptured }

    // Cached device INFO / CAPA / STAT / Maintenance dictionaries
    private var productName: String = DS785WConstants.modelName
    /// Product name explicitly reported by the scanner via ESC/I-2 `INFO` `#PRD` on the wire (`nil` if absent).
    public private(set) var parsedWireProductName: String?
    public var matchedModelProfile: ScannerModelProfile? {
        ScannerModelRegistry.shared.matchingWireProfile(productName: parsedWireProductName)
    }
    public var isVerifiedScannerIdentity: Bool {
        matchedModelProfile != nil || isVerifiedDS785WScanner
    }
    public var isVerifiedDS785WScanner: Bool {
        guard let p = parsedWireProductName?.uppercased() else { return false }
        return p.contains("785") || p.contains("ES02C2")
    }

    public func queryCapabilities() -> ScannerCapabilities {
        let profile = matchedModelProfile
        let units = profile?.supportedUnits ?? [.adf]
        let sortedDPIs = Array(supportedXDPIs).sorted()
        return ScannerCapabilities(
            productName: productName,
            firmwareVersion: firmwareVersion,
            serialNumber: serialNumber,
            supportedUnits: units,
            opticalResolutions: sortedDPIs.isEmpty ? DS785WConstants.opticalResolutions : sortedDPIs,
            maxADFWidthInches: Double(maxADFSizeInches.width),
            maxADFHeightInches: Double(maxADFSizeInches.height),
            supportsDuplex: adfCaps.isEmpty || adfCaps.contains("DPLX"),
            supportsHardwareJPEG: supportedImageFormats.contains(1),
            supportsUltrasonicDoubleFeed: adfCaps.isEmpty || adfCaps.contains("DFL1"),
            supportsPushScan: true,
            isVerifiedHardwareIdentity: isVerifiedScannerIdentity
        )
    }
    private var firmwareVersion: String = "-"
    private var serialNumber: String = "-"
    private var baseXDPI: Int = 600
    private var baseYDPI: Int = 600
    private var maxADFSizeInches = CGSize(width: 8.50, height: 15.50)
    private var maxLongADFSizeInches = CGSize(width: 8.50, height: 240.0)
    private var maxImagePixels: (width: Int, height: Int) = (65_535, 65_535)
    private var isTwoPassDuplex = false
    private var maxBufferSize: Int = 262_144

    private var adfCaps = Set<String>()
    private var adfSensorDPIs = IndexSet()
    private var supportedXDPIs = IndexSet([300, 600])
    private var supportedYDPIs = IndexSet([300, 600])
    private var supportedColorFormats = IndexSet([
        ESCI2ColorFormat.rgb24.rawValue,
        ESCI2ColorFormat.mono8.rawValue,
        ESCI2ColorFormat.mono1.rawValue
    ])
    private var supportedImageFormats = IndexSet([0, 1])
    private var supportedGammaModes = IndexSet([
        ESCI2GammaMode.linear10.rawValue,
        ESCI2GammaMode.gamma18.rawValue,
        ESCI2GammaMode.gamma22.rawValue
    ])
    private var supportedQuietModes = IndexSet()
    private var supportsSkipEnhancement = false
    private var supportsBlankPage = false
    private var supportsColorMatrixUnit = false
    private var supportsDoubleFeedRange = false
    private var supportsLaminated = false
    private var supportsPaperProtection = false
    private var supportsEDocumentMode = false
    private var supportsCropMargin = false
    private var cropMarginRange: ClosedRange<Int> = -20...20
    private var supportsBrightness = false
    private var supportsContrast = false
    private var supportsThreshold = false
    public private(set) var supportsPushScanReady = false
    public private(set) var supportsPushButton = false
    public private(set) var panelPushScanReady = false
    private var pendingPushButtonID: Int?

    private var frontPlatenBG: PlatenBGLevel?
    private var backPlatenBG: PlatenBGLevel?

    // Cached status & maintenance values
    private var documentLoaded = false
    public var cachedDocumentLoaded: Bool { documentLoaded }
    private var errorStatus = 0
    private var errorCode = 0
    private var sensorGlassStatus = 0
    private var maintenanceInfo: [String: Int] = [:]
    private var maintenanceResults: [String: Int] = [:]
    private var maintCapaParsed = false
    private var maintPowerSaveRange: ClosedRange<Int> = 1...120
    private var maintPowerOffValues: IndexSet = IndexSet([0, 30, 60, 120, 240, 480, 720])
    private var maintSupportsDirectPowerOn = false
    private var maintSupportsMagBack = false
    private var maintTopFrontRange: ClosedRange<Int>?
    private var maintTopBackRange: ClosedRange<Int>?
    private var maintMagFrontRange: ClosedRange<Int>?
    private var maintMagBackRange: ClosedRange<Int>?

    // Pending custom register overrides set via writeValue(_:forKey:)
    private var registerValues: [String: Int] = [:]

    public var onPageScanned: ((ScannedPage) -> Void)?
    public var onRawPagePacket: ((RawScannedPagePacket) -> Void)?

    public init(target: ScannerConnectionTarget) {
        self.target = target
        self.injectedTransport = nil
    }

    public init(testingTransport: ESCI2ByteTransport, target: ScannerConnectionTarget = .network(host: "127.0.0.1")) {
        self.target = target
        self.injectedTransport = testingTransport
    }

    deinit { close() }

    // MARK: - Open / Close & Mode Machine

    public func open(capture: Bool = true) throws {
        if isOpen { return }

        let xport: ESCI2ByteTransport
        if let injected = injectedTransport {
            xport = injected
        } else {
            switch target {
            case let .usb(locationID, _):
                xport = NativeIOKitUSBTransport(locationID: locationID)
            case let .network(host, esciPort, _, _):
                xport = NativeISNetworkTransport(host: host, port: esciPort)
            case .virtualScanner, .auto:
                throw DS785WBridgeError.noScannerFound
            }
        }

        try xport.open()
        self.transport = xport
        self.isOpen = true
        self.parsedWireProductName = nil
        self.maxBufferSize = xport.isNetworkTransport ? 262_144 : 1_048_576

        do {
            if capture {
                // Briefly read ADF backing RGB (`BGLF`/`BGLB`) from Maintenance INFO before entering Control Mode 1.
                if (try? enterMode(4)) != nil {
                    if let (_, mInfo) = try? runCommand("INFO") {
                        parseMaintenanceInfo(mInfo)
                    }
                }
                try enterMode(1)
                self.isCaptured = true
            } else {
                try enterMode(2)
                self.isCaptured = false
            }

            if let (_, infoData) = try? runCommand("INFO") {
                parseInfo(infoData)
            }
            if let (_, capaData) = try? runCommand("CAPA") {
                parseCapa(capaData)
            }
            if let (statHdr, statData) = try? runCommand("STAT") {
                parseStat(statData, header: statHdr)
            }
            if let (_, resaData) = try? runCommand("RESA") {
                parseInitialResa(resaData)
            }
        } catch {
            close()
            throw error
        }
    }

    public func close() {
        guard isOpen || transport != nil else { return }
        if currentMode == 1 && panelPushScanReady {
            _ = try? runCommand("SRDY", param: ESCI2WireCodec.encodeFourCC("#OFF"), maxBusyRetries: 5)
            panelPushScanReady = false
        }
        if currentMode != 0 {
            _ = try? sendFinalize()
        }
        transport?.close()
        transport = nil
        currentMode = 0
        panelPushScanReady = false
        isOpen = false
        isCaptured = false
    }

    private func enterMode(_ desired: Int) throws {
        guard currentMode != desired else { return }
        guard let xport = transport else { throw DS785WBridgeError.interfaceOpenFailed(code: 203) }

        if currentMode != 0 {
            let leavingMaint = (currentMode == 4)
            if currentMode == 1 && panelPushScanReady {
                _ = try? runCommand("SRDY", param: ESCI2WireCodec.encodeFourCC("#OFF"), maxBusyRetries: 5)
                panelPushScanReady = false
            }
            _ = try? sendFinalize()
            currentMode = 0
            if leavingMaint && xport.isNetworkTransport {
                Thread.sleep(forTimeInterval: 0.20)
            }
        }
        guard desired != 0 else { return }

        let modeByte: UInt8 = (desired == 1) ? 0x58 : (desired == 2 ? 0x59 : 0x5A) // FS X / Y / Z
        try xport.write(Data([0x1C, modeByte]), committedReadLength: 1)
        let ack = try xport.read(exact: 1)
        guard ack.first == 0x06 else {
            throw DS785WBridgeError.scannerCaptureFailed(code: 101)
        }
        currentMode = desired
    }

    @discardableResult
    private func sendFinalize() throws -> ESCI2ReplyHeader {
        guard let xport = transport else { throw DS785WBridgeError.interfaceOpenFailed(code: 203) }
        try xport.write(ESCI2WireCodec.encodeRequestHeader(command: "FIN ", paramLength: 0), committedReadLength: 64)
        let hdrData = try xport.read(exact: 64)
        currentMode = 0
        panelPushScanReady = false
        return ESCI2WireCodec.parseReplyHeader(hdrData)
    }

    @discardableResult
    private func runCommand(
        _ command: String,
        param: Data? = nil,
        maxBusyRetries: Int = 150,
        busyDeadlineSeconds: Double = 45.0
    ) throws -> (ESCI2ReplyHeader, Data) {
        guard let xport = transport else { throw DS785WBridgeError.interfaceOpenFailed(code: 203) }

        let deadline = CFAbsoluteTimeGetCurrent() + max(2.0, busyDeadlineSeconds)
        var attempt = 0
        while attempt < max(1, maxBusyRetries) || (command == "IMG " && CFAbsoluteTimeGetCurrent() < deadline) {
            attempt += 1
            if let param, !param.isEmpty {
                let reqHdr = ESCI2WireCodec.encodeRequestHeader(command: command, paramLength: param.count)
                try xport.write(reqHdr, committedReadLength: 0)
                try xport.write(param, committedReadLength: 64)
            } else {
                let reqHdr = ESCI2WireCodec.encodeRequestHeader(command: command, paramLength: 0)
                try xport.write(reqHdr, committedReadLength: 64)
            }

            let rawReplyHdr = try xport.read(exact: 64)
            let hdr = ESCI2WireCodec.parseReplyHeader(rawReplyHdr)
            let maxReplyBytes = (command == "IMG ") ? (2 * 1024 * 1024) : (256 * 1024)
            guard hdr.dataLength >= 0, hdr.dataLength <= maxReplyBytes else {
                throw DS785WBridgeError.scannerOpenFailed(code: 202)
            }
            let payload = hdr.dataLength > 0 ? try xport.read(exact: hdr.dataLength) : Data()

            if let nrd = hdr.notReady {
                if nrd == "BUSY" || nrd == "WUP " {
                    if CFAbsoluteTimeGetCurrent() >= deadline {
                        break
                    }
                    let delay: TimeInterval = {
                        if command == "IMG " && nrd == "BUSY" {
                            return AdaptiveTransferTuner.recommendedPollDelay(
                                isNetwork: xport.isNetworkTransport,
                                metrics: xport.currentLinkMetrics,
                                consecutiveEmptyPolls: attempt
                            )
                        }
                        return xport.isNetworkTransport
                            ? max(0.08, min(0.25, xport.currentLinkMetrics.rttMs * 2.0 / 1000.0))
                            : 0.08
                    }()
                    Thread.sleep(forTimeInterval: delay)
                    continue
                }
                if nrd == "RSVD" {
                    throw DS785WBridgeError.scannerCaptureFailed(code: 300)
                }
            }
            return (hdr, payload)
        }
        throw DS785WBridgeError.scannerOpenFailed(code: 300)
    }

    // MARK: - INFO / CAPA / STAT / Maintenance Parsers

    private func parseInfo(_ data: Data) {
        for (key, args) in ESCI2WireCodec.parseSections(data) {
            switch key {
            case "#PRD":
                if let s = args.first?.stringValue, !s.isEmpty {
                    productName = s
                    parsedWireProductName = s
                }
            case "#PRV":
                if let s = args.first?.stringValue, !s.isEmpty { firmwareVersion = s }
            case "#S/N":
                if let s = args.first?.stringValue, !s.isEmpty { serialNumber = s }
            case "#BSM":
                if let v = args.first?.intValue, v > 0 { baseXDPI = v }
            case "#BSS":
                if let v = args.first?.intValue, v > 0 { baseYDPI = v }
            case "#DSZ":
                if let v = args.first?.intValue, v >= 4096 { maxBufferSize = min(v, 1_048_576) }
            case "#IMX":
                if args.count >= 2, let w = args[0].intValue, let h = args[1].intValue, w >= 64, h >= 64 {
                    maxImagePixels = (w, h)
                }
            case "#SRD":
                supportsPushScanReady = true
            case "#PB ":
                supportsPushButton = true
            case "#ADF":
                var i = 0
                while i < args.count {
                    guard let sub = args[i].fourCCValue else { i += 1; continue }
                    switch sub {
                    case "DPLX":
                        if i + 1 < args.count {
                            isTwoPassDuplex = (args[i + 1].fourCCValue == "2SCN")
                            i += 2
                        } else { i += 1 }
                    case "RESO":
                        if i + 1 < args.count, let v = args[i + 1].intValue, v > 0 {
                            baseXDPI = v
                            baseYDPI = v
                            i += 2
                        } else { i += 1 }
                    case "AREA":
                        if i + 2 < args.count, let w = args[i + 1].intValue, let h = args[i + 2].intValue {
                            let iw = Double(w) / 100.0
                            let ih = Double(h) / 100.0
                            if iw > 1.0 && ih > 1.0 {
                                maxADFSizeInches = CGSize(width: iw, height: ih)
                                maxLongADFSizeInches = CGSize(width: min(maxLongADFSizeInches.width, iw), height: max(maxLongADFSizeInches.height, ih))
                            }
                            i += 3
                        } else { i += 1 }
                    case "AMAX":
                        if i + 2 < args.count, let w = args[i + 1].intValue, let h = args[i + 2].intValue {
                            let iw = Double(w) / 100.0
                            let ih = Double(h) / 100.0
                            if iw > 1.0 && ih > 1.0 {
                                maxLongADFSizeInches = CGSize(width: iw, height: ih)
                            }
                            i += 3
                        } else { i += 1 }
                    case "MAX ":
                        if i + 2 < args.count, let w = args[i + 1].intValue, let h = args[i + 2].intValue {
                            let iw = Double(w) / Double(max(1, baseXDPI))
                            let ih = Double(h) / Double(max(1, baseYDPI))
                            if iw > 1.0 && ih > 1.0 {
                                maxADFSizeInches = CGSize(width: iw, height: ih)
                                maxLongADFSizeInches = CGSize(width: iw, height: max(maxLongADFSizeInches.height, ih))
                            }
                            i += 3
                        } else { i += 1 }
                    case "OMAX":
                        if i + 2 < args.count, let w = args[i + 1].intValue, let h = args[i + 2].intValue {
                            let iw = Double(w) / Double(max(1, baseXDPI))
                            let ih = Double(h) / Double(max(1, baseYDPI))
                            if iw > 1.0 && ih > 1.0 {
                                maxLongADFSizeInches = CGSize(width: iw, height: ih)
                            }
                            i += 3
                        } else { i += 1 }
                    default:
                        i += 1
                    }
                }
            default:
                break
            }
        }
    }

    private func parseInitialResa(_ data: Data) {
        guard transport?.isNetworkTransport == true else { return }
        for (key, args) in ESCI2WireCodec.parseSections(data) {
            if key == "#BSZ", let v = args.first?.intValue, v >= 4096 {
                maxBufferSize = min(v, 1_048_576)
            }
        }
    }

    private func parseCapa(_ data: Data) {
        adfCaps.removeAll()
        adfSensorDPIs.removeAll()
        supportedQuietModes.removeAll()
        supportsSkipEnhancement = false
        supportsBlankPage = false
        supportsColorMatrixUnit = false
        supportsDoubleFeedRange = false
        supportsLaminated = false
        supportsPaperProtection = false
        supportsEDocumentMode = false
        supportsCropMargin = false
        supportsBrightness = false
        supportsContrast = false
        supportsThreshold = false

        for (key, args) in ESCI2WireCodec.parseSections(data) {
            switch key {
            case "#ADF":
                if args.first?.fourCCValue == "RSMS" {
                    let parsed = parseIntCapability(Array(args.dropFirst()))
                    if !parsed.isEmpty { adfSensorDPIs = parsed }
                } else {
                    for tok in args {
                        if let s = tok.fourCCValue, s != "LIST", s != "RSMS" {
                            adfCaps.insert(s)
                        }
                    }
                }
            case "#RSM":
                let parsed = parseIntCapability(args)
                if !parsed.isEmpty { supportedXDPIs = parsed }
            case "#RSS":
                let parsed = parseIntCapability(args)
                if !parsed.isEmpty { supportedYDPIs = parsed }
            case "#COL":
                var set = IndexSet()
                for tok in args {
                    if let s = tok.fourCCValue, let code = Self.fourCCToColorFormat(s) {
                        set.insert(code)
                    }
                }
                if !set.isEmpty { supportedColorFormats = set }
            case "#FMT":
                var set = IndexSet()
                for tok in args {
                    if tok.fourCCValue == "RAW " { set.insert(0) }
                    if tok.fourCCValue == "JPG " { set.insert(1) }
                }
                if !set.isEmpty { supportedImageFormats = set }
            case "#GMM":
                var set = IndexSet()
                for tok in args {
                    if tok.fourCCValue == "UG10" { set.insert(ESCI2GammaMode.linear10.rawValue) }
                    if tok.fourCCValue == "UG18" { set.insert(ESCI2GammaMode.gamma18.rawValue) }
                    if tok.fourCCValue == "UG22" { set.insert(ESCI2GammaMode.gamma22.rawValue) }
                }
                if !set.isEmpty { supportedGammaModes = set }
            case "#QIT":
                var set = IndexSet()
                for tok in args {
                    if tok.fourCCValue == "PREF" { set.insert(0) }
                    if tok.fourCCValue == "OFF " { set.insert(1) }
                    if tok.fourCCValue == "ON  " { set.insert(2) }
                }
                supportedQuietModes = set
            case "#SIE":
                supportsSkipEnhancement = args.contains(.fourCC("ON  "))
            case "#DBP":
                supportsBlankPage = args.contains(.fourCC("ON  "))
            case "#CMX":
                supportsColorMatrixUnit = args.contains(.fourCC("UNIT"))
            case "#DFA":
                supportsDoubleFeedRange = !args.isEmpty
            case "#LAM":
                supportsLaminated = args.contains(.fourCC("ON  "))
            case "#APL":
                supportsPaperProtection = args.contains(.fourCC("ESP "))
            case "#eDC":
                supportsEDocumentMode = args.contains(.fourCC("ON  "))
            case "#CRP":
                supportsCropMargin = true
                if args.count >= 3, args[0].fourCCValue == "RANG",
                   let lo = args[1].intValue, let hi = args[2].intValue, lo <= hi {
                    cropMarginRange = lo...hi
                }
            case "#BRT":
                supportsBrightness = !args.isEmpty
            case "#CTR":
                supportsContrast = !args.isEmpty
            case "#THR":
                supportsThreshold = !args.isEmpty
            default:
                break
            }
        }
    }

    private func parseIntCapability(_ args: [ESCI2Token]) -> IndexSet {
        var set = IndexSet()
        var i = 0
        while i < args.count {
            if args[i].fourCCValue == "RANG", i + 2 < args.count,
               let lo = args[i + 1].intValue, let hi = args[i + 2].intValue, lo >= 0, hi >= lo {
                set.insert(integersIn: lo...min(hi, 9600))
                i += 3
                if i < args.count, args[i].intValue != nil { i += 1 }
            } else if args[i].fourCCValue == "LIST" {
                i += 1
            } else if let v = args[i].intValue, v >= 0 {
                set.insert(v)
                i += 1
            } else {
                i += 1
            }
        }
        return set
    }

    private func parseStat(_ data: Data, header: ESCI2ReplyHeader? = nil) {
        var adfErr: String?
        errorCode = 0
        for (key, args) in ESCI2WireCodec.parseSections(data) {
            switch key {
            case "#ERR":
                var i = 0
                while i + 1 < args.count {
                    if args[i].fourCCValue == "ADF ", let c = args[i + 1].fourCCValue {
                        adfErr = c
                    }
                    i += 2
                }
            case "#ERC":
                if let v = args.first?.intValue { errorCode = v }
            case "#GLS":
                if args.first?.fourCCValue == "VALD", args.count >= 2 {
                    sensorGlassStatus = (args[1].fourCCValue == "DIRT") ? 1 : 0
                }
            case "#PB ":
                if let btn = args.first?.intValue, btn > 0 {
                    pendingPushButtonID = btn
                }
            default:
                break
            }
        }
        if adfErr == nil, let hdrErr = header?.errorCode,
           (header?.errorUnit == nil || header?.errorUnit == "ADF ") {
            adfErr = hdrErr
        }
        documentLoaded = (adfErr != "PE  ")
        errorStatus = adfErr.map { Int(ESCI2WireCodec.mapWireErrorCode($0)) } ?? 0
    }

    private func parseMaintenanceInfo(_ data: Data) {
        for (key, args) in ESCI2WireCodec.parseSections(data) {
            guard key == "#ADF" else { continue }
            var i = 0
            while i < args.count {
                guard let sub = args[i].fourCCValue else { i += 1; continue }
                switch sub {
                case "BGLF", "BGLB":
                    if i + 8 < args.count,
                       let r = args[i + 1].intValue, let rw = args[i + 2].intValue,
                       let g = args[i + 3].intValue, let gw = args[i + 4].intValue,
                       let b = args[i + 5].intValue, let bw = args[i + 6].intValue,
                       let m = args[i + 7].intValue, let mw = args[i + 8].intValue {
                        let bg = PlatenBGLevel(
                            red: UInt8(clamping: r), redWidth: UInt8(clamping: rw),
                            green: UInt8(clamping: g), greenWidth: UInt8(clamping: gw),
                            blue: UInt8(clamping: b), blueWidth: UInt8(clamping: bw),
                            mono: UInt8(clamping: m), monoWidth: UInt8(clamping: mw)
                        )
                        if sub == "BGLF" { frontPlatenBG = bg } else { backPlatenBG = bg }
                        i += 9
                    } else { i += 1 }
                case "PURL", "RTRL", "SPAD", "RKIT", "LIFE":
                    if i + 1 < args.count, let v = args[i + 1].intValue {
                        maintenanceInfo[sub] = v
                        i += 2
                    } else { i += 1 }
                default:
                    i += 1
                }
            }
        }
    }

    private func parseMaintenanceCapa(_ data: Data) {
        let sections = ESCI2WireCodec.parseSections(data)
        guard !sections.isEmpty else { return }
        maintCapaParsed = true
        maintSupportsDirectPowerOn = false
        maintSupportsMagBack = false
        maintTopFrontRange = nil
        maintTopBackRange = nil
        maintMagFrontRange = nil
        maintMagBackRange = nil

        for (key, args) in sections {
            switch key {
            case "#ADF":
                var i = 0
                while i < args.count {
                    guard let sub = args[i].fourCCValue else { i += 1; continue }
                    if i + 2 < args.count, let lo = args[i + 1].intValue, let hi = args[i + 2].intValue, lo <= hi {
                        switch sub {
                        case "TOPF": maintTopFrontRange = lo...hi
                        case "TOPB": maintTopBackRange = lo...hi
                        case "MAGF": maintMagFrontRange = lo...hi
                        case "MAGB":
                            maintSupportsMagBack = true
                            maintMagBackRange = lo...hi
                        default: break
                        }
                        i += 3
                    } else {
                        i += 1
                    }
                }
            case "#SAV":
                let parsed = parseIntCapability(args)
                if let lo = parsed.first, let hi = parsed.last, lo <= hi {
                    maintPowerSaveRange = lo...hi
                }
            case "#POF":
                let parsed = parseIntCapability(args)
                if !parsed.isEmpty {
                    maintPowerOffValues = parsed
                }
            case "#DPO":
                maintSupportsDirectPowerOn = !args.isEmpty
            default:
                break
            }
        }
    }

    private func parseMaintenanceResults(_ data: Data) {
        for (key, args) in ESCI2WireCodec.parseSections(data) {
            switch key {
            case "#ADF":
                var i = 0
                while i + 1 < args.count {
                    if let sub = args[i].fourCCValue, let v = args[i + 1].intValue {
                        maintenanceResults[sub] = v
                        i += 2
                    } else { i += 1 }
                }
            case "#FB ":
                var i = 0
                while i + 1 < args.count {
                    if let sub = args[i].fourCCValue, let v = args[i + 1].intValue {
                        maintenanceResults["FB:\(sub)"] = v
                        i += 2
                    } else { i += 1 }
                }
            case "#SAV", "#POF", "#PO2":
                if let v = args.first?.intValue { maintenanceResults[key] = v }
            case "#DPO":
                if let s = args.first?.fourCCValue { maintenanceResults[key] = (s == "ON  ") ? 1 : 0 }
            case "#GLS":
                if let s = args.first?.fourCCValue {
                    maintenanceResults[key] = (s == "OFF ") ? 0 : (s == "LOW " ? 1 : 2)
                }
            default:
                break
            }
        }
    }

    // MARK: - Scan Execution (PARA -> RESA -> TRDT -> IMG Loop)

    public func performScan(
        parameters params: ScanParameters,
        onTransferCompleted: (() -> Void)? = nil
    ) throws -> [ScannedPage] {
        try enterMode(1)

        // Pre-check ADF paper / cover status
        if let (statHdr, statData) = try? runCommand("STAT") {
            parseStat(statData, header: statHdr)
            if errorStatus == 302 { throw DS785WBridgeError.scannerOpenFailed(code: 302) }
            if errorStatus == 303 || errorStatus == 305 {
                throw DS785WBridgeError.scannerOpenFailed(code: Int32(errorStatus))
            }
        }

        let overrides = params.rawOverrides
        let targetDPI = max(DS785WConstants.minResolution, min(DS785WConstants.maxUpscaledResolution, params.dpi))
        let maxHwX = min(supportedXDPIs.last ?? DS785WConstants.maxSensorOpticalDPI, DS785WConstants.maxSensorOpticalDPI)
        let maxHwY = min(supportedYDPIs.last ?? DS785WConstants.maxSensorOpticalDPI, DS785WConstants.maxSensorOpticalDPI)
        let desiredXDPI = overrides[ESCI2Key.xResolution].map { max(DS785WConstants.minResolution, min($0, maxHwX)) } ?? min(targetDPI, maxHwX)
        let desiredYDPI = overrides[ESCI2Key.yResolution].map { max(DS785WConstants.minResolution, min($0, maxHwY)) } ?? min(targetDPI, maxHwY)
        let hwXDPI = ESCI2Session.resolveHardwareDPI(desiredXDPI, available: supportedXDPIs) ?? min(desiredXDPI, 600)
        let hwYDPI = ESCI2Session.resolveHardwareDPI(desiredYDPI, available: supportedYDPIs) ?? min(desiredYDPI, 600)

        let isMacDirect = (params.pipelineMode == .macDirectISP)
        let colorCode = ESCI2Session.resolveColorFormatCode(for: params, supported: supportedColorFormats)
        let colorFourCC = Self.colorFormatToFourCC(colorCode)
        let isOneBit = (colorCode & 0xFF) == 1
        let samplesPerPixel = ((colorCode >> 8) == 0x07) ? 3 : 1
        let bitsPerSample = colorCode & 0xFF

        let desiredImgFmt: Int = {
            if isOneBit { return 0 }
            if isMacDirect { return supportedImageFormats.contains(0) ? 0 : 1 }
            return (params.transferFormat == .hardwareJPEG && supportedImageFormats.contains(1)) ? 1 : 0
        }()
        let imgFmtFourCC = (desiredImgFmt == 1) ? "JPG " : "RAW "

        let effectiveDuplex = overrides[ESCI2Key.duplex].map { $0 != 0 } ?? params.duplex
        let effectiveAutoCrop = overrides[ESCI2Key.autoCropping].map { $0 != 0 } ?? params.autoCrop
        let effectiveOverScan = overrides[ESCI2Key.overScan].map { $0 != 0 } ?? params.overScan
        let effectiveSkew = overrides[ESCI2Key.skewCorrection].map { $0 != 0 } ?? (!isMacDirect && params.hardwareSkewCorrection)
        let effectiveDoubleFeed: DoubleFeedPolicy = {
            if let ov = overrides[ESCI2Key.doubleFeedDetection] {
                return (ov == 0) ? .off : (ov >= 2 ? .highSensitivity : .standard)
            }
            return params.doubleFeedPolicy
        }()
        let effectiveLaminated = overrides[ESCI2Key.laminatedPaperMode].map { $0 != 0 } ?? params.laminatedPaperMode

        // Build PARA entries in exact ESC/I-2 priority order, chunked to <= 1024 bytes on parameter boundaries
        var entries: [Data] = []
        var hwCropApplied = false

        // 1. Functional unit: `#FB ` (flatbed) or `#ADF` + sub-options
        let requestedFlatbed = overrides[ESCI2Key.functionalUnitType] == ScannerFunctionalUnit.flatbed.rawValue
        let effectiveDuplexForUnit = requestedFlatbed ? false : effectiveDuplex
        if requestedFlatbed {
            entries.append(ESCI2WireCodec.encodeFourCC("#FB "))
        } else {
            var adfEntry = ESCI2WireCodec.encodeFourCC("#ADF")
            if effectiveDuplexForUnit && (adfCaps.isEmpty || adfCaps.contains("DPLX")) {
                adfEntry.append(ESCI2WireCodec.encodeFourCC("DPLX"))
            }
            if adfCaps.isEmpty || adfCaps.contains("PEDT") {
                adfEntry.append(ESCI2WireCodec.encodeFourCC("PEDT"))
            }
            switch effectiveDoubleFeed {
            case .off:
                if adfCaps.contains("DFL0") { adfEntry.append(ESCI2WireCodec.encodeFourCC("DFL0")) }
            case .standard, .rangedZone:
                if adfCaps.isEmpty || adfCaps.contains("DFL1") { adfEntry.append(ESCI2WireCodec.encodeFourCC("DFL1")) }
            case .highSensitivity:
                if adfCaps.contains("DFL2") { adfEntry.append(ESCI2WireCodec.encodeFourCC("DFL2")) }
                else if adfCaps.contains("DFL1") { adfEntry.append(ESCI2WireCodec.encodeFourCC("DFL1")) }
            }
            let dpiSupportsADFCrop = adfSensorDPIs.isEmpty ? (hwXDPI <= 600) : adfSensorDPIs.contains(hwXDPI)
            if effectiveAutoCrop {
                // Honor hardware auto-crop at any sensor-supported resolution (300 & 600 dpi on DS-785W)
                let hwCropOK = dpiSupportsADFCrop && (adfCaps.isEmpty || adfCaps.contains("CRP ") || adfCaps.contains("CRPI"))
                if hwCropOK && !isMacDirect {
                    if params.inscribedAutoCrop && adfCaps.contains("CRPI") {
                        adfEntry.append(ESCI2WireCodec.encodeFourCC("CRPI"))
                    } else {
                        adfEntry.append(ESCI2WireCodec.encodeFourCC("CRP "))
                    }
                    hwCropApplied = true
                } else if hwCropOK && isMacDirect {
                    adfEntry.append(ESCI2WireCodec.encodeFourCC("CRP "))
                    hwCropApplied = true
                } else {
                    if adfCaps.contains("OVTN") {
                        adfEntry.append(ESCI2WireCodec.encodeFourCC("OVTN"))
                    } else if adfCaps.isEmpty || adfCaps.contains("OVSN") {
                        adfEntry.append(ESCI2WireCodec.encodeFourCC("OVSN"))
                    }
                }
            } else if effectiveOverScan && adfCaps.contains("OVSN") {
                adfEntry.append(ESCI2WireCodec.encodeFourCC("OVSN"))
            }
            if effectiveSkew && dpiSupportsADFCrop && (adfCaps.isEmpty || adfCaps.contains("SKEW")) {
                adfEntry.append(ESCI2WireCodec.encodeFourCC("SKEW"))
            }
            entries.append(adfEntry)
        }

        // 2-5. Resolution, Color, Format
        entries.append(ESCI2WireCodec.encodeFourCC("#RSM") + ESCI2WireCodec.encodeNumber(hwXDPI))
        entries.append(ESCI2WireCodec.encodeFourCC("#RSS") + ESCI2WireCodec.encodeNumber(hwYDPI))
        entries.append(ESCI2WireCodec.encodeFourCC("#COL") + ESCI2WireCodec.encodeFourCC(colorFourCC))
        entries.append(ESCI2WireCodec.encodeFourCC("#FMT") + ESCI2WireCodec.encodeFourCC(imgFmtFourCC))

        if desiredImgFmt == 1 && !isOneBit {
            let isNet = transport?.isNetworkTransport == true
            let linkMetrics = transport?.currentLinkMetrics ?? NetworkLinkMetrics()
            let baseQ = AdaptiveTransferTuner.recommendedHardwareJPEGQuality(
                requested: params.jpegQuality,
                isMacDirect: isMacDirect,
                targetDPI: targetDPI,
                hwDPI: hwXDPI,
                isNetwork: isNet,
                metrics: linkMetrics
            )
            let q = overrides[ESCI2Key.jpegQuality].map { max(1, min(100, $0)) } ?? baseQ
            entries.append(ESCI2WireCodec.encodeFourCC("#JPG") + ESCI2WireCodec.encodeDecimal(q))
        }
        if isOneBit && supportsThreshold {
            entries.append(ESCI2WireCodec.encodeFourCC("#THR") + ESCI2WireCodec.encodeDecimal(max(0, min(255, params.threshold))))
        }
        if !isMacDirect {
            if params.contrast != 0 && supportsContrast {
                entries.append(ESCI2WireCodec.encodeFourCC("#CTR") + ESCI2WireCodec.encodeNumber(params.contrast))
            }
            if params.brightness != 0 && supportsBrightness {
                entries.append(ESCI2WireCodec.encodeFourCC("#BRT") + ESCI2WireCodec.encodeNumber(params.brightness))
            }
        }
        if supportsBlankPage {
            let hwBlank = !isMacDirect && params.skipBlankPagesHardware
            entries.append(ESCI2WireCodec.encodeFourCC("#DBP") + ESCI2WireCodec.encodeFourCC(hwBlank ? "ON  " : "OFF "))
            if hwBlank {
                entries.append(ESCI2WireCodec.encodeFourCC("#DBL") + ESCI2WireCodec.encodeDecimal(params.blankPageHardwareLevel))
            }
        }
        if supportsSkipEnhancement {
            let skip = isMacDirect || params.skipHardwareEnhancement
            entries.append(ESCI2WireCodec.encodeFourCC("#SIE") + ESCI2WireCodec.encodeFourCC(skip ? "ON  " : "OFF "))
        }
        // Gamma mode: perceptual sRGB gamma 2.2 (fallback 1.8 on DS-785W) and factory-calibrated sRGB unit color matrix
        // so 8-bit captures never suffer from linear-gamma darkening or desaturated CIS RGB.
        let gammaOrder: [ESCI2GammaMode] = [.gamma22, .gamma18, .linear10]
        let chosenGamma: ESCI2GammaMode? = {
            if let ov = overrides[ESCI2Key.gammaMode], supportedGammaModes.contains(ov),
               let explicit = ESCI2GammaMode(rawValue: ov) {
                return explicit
            }
            return gammaOrder.first(where: { supportedGammaModes.contains($0.rawValue) })
        }()
        if let gm = chosenGamma {
            let gmTag = (gm == .linear10) ? "UG10" : (gm == .gamma18 ? "UG18" : "UG22")
            entries.append(ESCI2WireCodec.encodeFourCC("#GMM") + ESCI2WireCodec.encodeFourCC(gmTag))
        }
        if supportsColorMatrixUnit {
            entries.append(ESCI2WireCodec.encodeFourCC("#CMX") + ESCI2WireCodec.encodeFourCC("UNIT"))
        }
        if supportsCropMargin && hwCropApplied {
            let clampedMargin = max(cropMarginRange.lowerBound, min(cropMarginRange.upperBound, 0))
            entries.append(ESCI2WireCodec.encodeFourCC("#CRP") + ESCI2WireCodec.encodeNumber(clampedMargin))
        }
        if let qCode = ESCI2Session.resolveQuietModeCode(enabled: params.quietMode, supported: supportedQuietModes) {
            let qTag = (qCode == 2) ? "ON  " : (qCode == 1 ? "OFF " : "PREF")
            entries.append(ESCI2WireCodec.encodeFourCC("#QIT") + ESCI2WireCodec.encodeFourCC(qTag))
        }
        if effectiveDoubleFeed == .rangedZone && supportsDoubleFeedRange,
           let offMm = params.doubleFeedRangeOffsetMm, let lenMm = params.doubleFeedRangeLengthMm {
            var dfa = ESCI2WireCodec.encodeFourCC("#DFA")
            dfa.append(ESCI2WireCodec.encodeNumber(Int((offMm / 25.4 * 100.0).rounded())))
            dfa.append(ESCI2WireCodec.encodeNumber(Int((lenMm / 25.4 * 100.0).rounded())))
            entries.append(dfa)
        }
        if supportsLaminated && effectiveLaminated {
            entries.append(ESCI2WireCodec.encodeFourCC("#LAM") + ESCI2WireCodec.encodeFourCC("ON  "))
        }
        if supportsEDocumentMode, let edcVal = overrides[ESCI2Key.eDocumentMode] {
            entries.append(ESCI2WireCodec.encodeFourCC("#eDC") + ESCI2WireCodec.encodeFourCC(edcVal != 0 ? "ON  " : "OFF "))
        }
        if supportsPaperProtection, let aplVal = overrides[ESCI2Key.adfPaperProtection] {
            entries.append(ESCI2WireCodec.encodeFourCC("#APL") + ESCI2WireCodec.encodeFourCC(aplVal != 0 ? "ESP " : "NONE"))
        }

        var pageLimit = requestedFlatbed ? 1 : max(0, overrides[ESCI2Key.pagesToBeScanned] ?? params.maxPages)
        if effectiveDuplexForUnit && pageLimit > 0 && (pageLimit & 1) == 1 {
            pageLimit += 1 // ESC/I-2 duplex #PAG counts surfaces
        }
        entries.append(ESCI2WireCodec.encodeFourCC("#PAG") + ESCI2WireCodec.encodeDecimal(pageLimit))

        // Scan area in pixels at (hwXDPI, hwYDPI), strictly bounded by `#ADF AREA` / `#ADF AMAX` and `#IMX`.
        var areaW = Int((params.pageWidthMm / 25.4) * Double(hwXDPI))
        var areaH = Int((params.pageHeightMm / 25.4) * Double(hwYDPI))
        if effectiveAutoCrop {
            let wIn = min(8.50, Double(maxADFSizeInches.width))
            let hIn = min(15.5, Double(maxADFSizeInches.height))
            areaW = max(areaW, Int((wIn * Double(hwXDPI)).rounded(.down)))
            areaH = max(areaH, Int((hIn * Double(hwYDPI)).rounded(.down)))
        }
        let maxWidthInches = min(Double(maxADFSizeInches.width), Double(maxLongADFSizeInches.width))
        let maxPxW = max(64, min(maxImagePixels.width, Int((maxWidthInches * Double(hwXDPI)).rounded(.down))))
        let maxPxH = max(64, min(maxImagePixels.height, Int((Double(maxLongADFSizeInches.height) * Double(hwYDPI)).rounded(.down))))
        areaW = max(64, min(areaW, maxPxW))
        areaH = max(64, min(areaH, maxPxH))

        var acq = ESCI2WireCodec.encodeFourCC("#ACQ")
        acq.append(ESCI2WireCodec.encodeNumber(0))
        acq.append(ESCI2WireCodec.encodeNumber(0))
        acq.append(ESCI2WireCodec.encodeNumber(areaW))
        acq.append(ESCI2WireCodec.encodeNumber(areaH))
        entries.append(acq)

        let dynamicBSZ: Int = {
            if let explicit = overrides["bufferSize"], explicit >= 4096 {
                return min(explicit, 1_048_576)
            }
            let isNet = transport?.isNetworkTransport == true
            let metrics = transport?.currentLinkMetrics ?? NetworkLinkMetrics()
            return AdaptiveTransferTuner.recommendedBufferSize(isNetwork: isNet, metrics: metrics)
        }()
        maxBufferSize = dynamicBSZ
        entries.append(ESCI2WireCodec.encodeFourCC("#BSZ") + ESCI2WireCodec.encodeNumber(dynamicBSZ))

        // Send PARA in <= 1024-byte chunks
        var chunk = Data()
        for entry in entries {
            if !chunk.isEmpty && chunk.count + entry.count > 1024 {
                let (hdr, _) = try runCommand("PARA", param: chunk)
                if hdr.paramOK == false { throw DS785WBridgeError.scanFailed(message: "스캔 파라미터 거부됨 (#par FAIL)") }
                chunk.removeAll(keepingCapacity: true)
            }
            chunk.append(entry)
        }
        if !chunk.isEmpty {
            let (hdr, _) = try runCommand("PARA", param: chunk)
            if hdr.paramOK == false { throw DS785WBridgeError.scanFailed(message: "스캔 파라미터 거부됨 (#par FAIL)") }
        }

        // Read back RESA for effective DPI/format
        var effectiveDPI = hwXDPI
        var effectiveImgFmt = Int32(desiredImgFmt)
        if let (_, resaData) = try? runCommand("RESA") {
            for (k, args) in ESCI2WireCodec.parseSections(resaData) {
                if k == "#RSM", let v = args.first?.intValue, v >= 50 { effectiveDPI = v }
                if k == "#FMT", let f = args.first?.fourCCValue { effectiveImgFmt = (f == "JPG ") ? 1 : 0 }
            }
        }

        // Start transfer: TRDT
        let (trdtHdr, _) = try runCommand("TRDT")
        if let errC = trdtHdr.errorCode {
            throw DS785WBridgeError.scannerOpenFailed(code: ESCI2WireCodec.mapWireErrorCode(errC))
        }

        // Active per-surface page accumulators (Front IMGA and Back IMGB interleave in duplex!)
        final class SurfaceAccumulator {
            let surface: ScannedSurface
            var paperSerial: Int
            var width: Int
            var height: Int
            var dummyBytesPerLine: Int
            var bytesPerRow: Int
            var wireBytesPerLine: Int { bytesPerRow + dummyBytesPerLine }
            var data = Data()
            var lineRemainder = Data()
            var isBlank = false
            var isDoubleFeed = false
            var upsideDown = false

            init(surface: ScannedSurface, paperSerial: Int, width: Int, height: Int, dummy: Int, bytesPerRow: Int, upsideDown: Bool) {
                self.surface = surface
                self.paperSerial = paperSerial
                self.width = width
                self.height = height
                self.dummyBytesPerLine = dummy
                self.bytesPerRow = bytesPerRow
                self.upsideDown = upsideDown
            }

            func appendRaw(_ chunk: Data, isJPEG: Bool) {
                if isJPEG || dummyBytesPerLine == 0 || bytesPerRow <= 0 {
                    data.append(chunk)
                    return
                }
                let stride = wireBytesPerLine
                lineRemainder.append(chunk)
                let fullRows = lineRemainder.count / stride
                if fullRows > 0 {
                    lineRemainder.withUnsafeBytes { raw in
                        guard let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
                        for r in 0..<fullRows {
                            data.append(base + r * stride, count: bytesPerRow)
                        }
                    }
                    lineRemainder.removeFirst(fullRows * stride)
                }
            }
        }

        var active: [ScannedSurface: SurfaceAccumulator] = [:]
        var completedPages: [ScannedPage] = []
        var emittedCount = 0
        var pageStartCount = 0
        var frontSerial = 0
        var backSerial = 0
        var anyDoubleFeed = false
        var consecutiveEmptyPolls = 0
        var idleEmptySince: CFAbsoluteTime?

        var keepLooping = true
        while keepLooping {
            let (hdr, block) = try runCommand("IMG ")
            if !block.isEmpty {
                consecutiveEmptyPolls = 0
            }

            if hdr.attention == "CAN " {
                break
            }
            if hdr.doubleFeed {
                anyDoubleFeed = true
            }

            let surface = hdr.surface ?? .front

            if let pst = hdr.pageStart {
                pageStartCount += 1
                let serial: Int
                if surface == .front {
                    frontSerial += 1
                    serial = frontSerial
                } else {
                    backSerial += 1
                    serial = max(1, backSerial)
                }
                let bpp = samplesPerPixel * bitsPerSample
                let bpr = (pst.width * bpp + 7) / 8
                let acc = SurfaceAccumulator(
                    surface: surface,
                    paperSerial: serial,
                    width: pst.width,
                    height: pst.height,
                    dummy: pst.dummyBytesPerLine,
                    bytesPerRow: bpr,
                    upsideDown: params.duplex && surface == .back && isTwoPassDuplex
                )
                if let flags = hdr.docFlags, flags.contains("BLNK") { acc.isBlank = true }
                if hdr.doubleFeed { acc.isDoubleFeed = true }
                active[surface] = acc
            }

            if !block.isEmpty, let acc = active[surface] {
                acc.appendRaw(block, isJPEG: effectiveImgFmt == 1)
            }

            if let pen = hdr.pageEnd, let acc = active.removeValue(forKey: surface) {
                if pen.width > 0 { acc.width = pen.width }
                if pen.height > 0 { acc.height = pen.height }
                if let flags = hdr.docFlags, flags.contains("BLNK") { acc.isBlank = true }
                if hdr.doubleFeed { acc.isDoubleFeed = true }

                // Normalize hardware-streamed PEDT/CRP JPEGs (extract & strip trailing DNL 0xFFDC,
                // patch SOF0 height=0, and populate width/height from SOF0 when bare `#pen` had no dims).
                if effectiveImgFmt == 1 {
                    Self.normalizeHardwareJPEG(in: &acc.data, width: &acc.width, height: &acc.height)
                }

                if !acc.isBlank {
                    emittedCount += 1
                    let bg = (surface == .back) ? (backPlatenBG ?? frontPlatenBG) : (frontPlatenBG ?? backPlatenBG)
                    let packet = RawScannedPagePacket(
                        pageIndex: emittedCount,
                        paperSerial: acc.paperSerial,
                        surface: surface,
                        rawData: acc.data,
                        imageFormat: effectiveImgFmt,
                        upsideDown: acc.upsideDown,
                        width: acc.width,
                        height: acc.height,
                        bitsPerSample: bitsPerSample,
                        samplesPerPixel: samplesPerPixel,
                        reportedBytesPerRow: acc.bytesPerRow,
                        dpi: effectiveDPI,
                        doubleFeedDetected: acc.isDoubleFeed,
                        platenBGLevel: bg
                    )
                    if let cb = onRawPagePacket {
                        cb(packet)
                    } else if let decoded = ESCI2Session.decodeRawPacket(packet) {
                        completedPages.append(decoded)
                        onPageScanned?(decoded)
                    }
                }
            }

            if let errC = hdr.errorCode {
                if pageStartCount > 0 && errC == "PE  " {
                    break // Normal end-of-batch paper empty (after any final block/#pen was emitted)
                }
                throw DS785WBridgeError.scannerOpenFailed(code: ESCI2WireCodec.mapWireErrorCode(errC))
            }

            // In ESC/I-2 ADF scanning (`#PAG d000`), `#lft d000` only means 0 completed pages are currently
            // buffered in scanner SDRAM (normal between sheets over Wi-Fi while the next sheet feeds),
            // NOT that the ADF hopper is empty. Keep polling until `#err ADF PE  `, `#atn CAN `, `#sus`,
            // or an explicit `pageLimit > 0` is satisfied.
            let hadActivity = !block.isEmpty || hdr.pageStart != nil || hdr.pageEnd != nil
            if hadActivity {
                idleEmptySince = nil
            }

            if hdr.suspended {
                keepLooping = false
            } else if pageLimit > 0 && pageStartCount >= pageLimit && active.isEmpty && (hdr.leftCount == nil || hdr.leftCount == 0) {
                keepLooping = false
            } else if !hadActivity && active.isEmpty && (hdr.leftCount == nil || hdr.leftCount == 0) {
                let now = CFAbsoluteTimeGetCurrent()
                if let start = idleEmptySince {
                    if now - start >= 35.0 {
                        if emittedCount == 0 {
                            throw DS785WBridgeError.scannerOpenFailed(code: 202)
                        }
                        keepLooping = false
                    }
                } else {
                    idleEmptySince = now
                }
            } else {
                keepLooping = true
            }

            if keepLooping && block.isEmpty && hdr.pageEnd == nil {
                consecutiveEmptyPolls += 1
                let pollSleep = AdaptiveTransferTuner.recommendedPollDelay(
                    isNetwork: transport?.isNetworkTransport == true,
                    metrics: transport?.currentLinkMetrics ?? NetworkLinkMetrics(),
                    consecutiveEmptyPolls: consecutiveEmptyPolls
                )
                Thread.sleep(forTimeInterval: pollSleep)
            }
        }

        if anyDoubleFeed && emittedCount == 0 {
            throw DS785WBridgeError.scannerOpenFailed(code: 304)
        }
        // Drain any trailing `#ERR ADF  PE  ` status queued at end-of-batch so the scanner's
        // panel state machine returns cleanly to Idle for subsequent Push Scans.
        if let (postHdr, postData) = try? runCommand("STAT", maxBusyRetries: 10) {
            parseStat(postData, header: postHdr)
        }
        onTransferCompleted?()
        return completedPages
    }

    /// Extracts and removes any trailing JPEG `DNL` (`0xFF 0xDC 0x00 0x04 HH LL`) before `EOI` (`0xFF 0xD9`),
    /// patches `SOF0` (`0xFF 0xC0`) zero height/width, and reads back `SOF0` dimensions when `#pen` omitted them.
    static func normalizeHardwareJPEG(in jpeg: inout Data, width: inout Int, height: inout Int) {
        guard jpeg.count > 20, jpeg[0] == 0xFF, jpeg[1] == 0xD8 else { return }

        // 1. Scan the tail (last ~4096 bytes) for `0xFF 0xDC 0x00 0x04 HH LL` followed by `0xFF 0xD9`.
        var dnlHeight = 0
        let tailStart = max(2, jpeg.count - 4096)
        if jpeg.count >= 8 {
            var i = tailStart
            while i + 8 <= jpeg.count {
                if jpeg[i] == 0xFF && jpeg[i + 1] == 0xDC && jpeg[i + 2] == 0x00 && jpeg[i + 3] == 0x04 {
                    let h = (Int(jpeg[i + 4]) << 8) | Int(jpeg[i + 5])
                    var eoiIdx = i + 6
                    while eoiIdx + 1 < jpeg.count && jpeg[eoiIdx] == 0xFF && jpeg[eoiIdx + 1] == 0xFF {
                        eoiIdx += 1
                    }
                    if eoiIdx + 1 < jpeg.count && jpeg[eoiIdx] == 0xFF && jpeg[eoiIdx + 1] == 0xD9 {
                        if h > 0 { dnlHeight = h }
                        jpeg.removeSubrange(i..<(i + 6))
                        break
                    }
                }
                i += 1
            }
        }

        if dnlHeight > 0 {
            height = dnlHeight
        }

        // 2. Patch zero SOF0 dimensions and read back non-zero SOF0 dimensions if caller lacks them.
        patchZeroSOF0Height(in: &jpeg, width: width, height: height)

        var p = 2
        let limit = min(jpeg.count - 9, 8192)
        while p < limit {
            if jpeg[p] != 0xFF { p += 1; continue }
            while p < limit && jpeg[p] == 0xFF { p += 1 }
            guard p < limit else { return }
            let marker = jpeg[p]
            p += 1
            if marker == 0xD9 || marker == 0xDA { return }
            if marker == 0x01 || (marker >= 0xD0 && marker <= 0xD8) { continue }
            guard p + 2 <= jpeg.count else { return }
            let segLen = (Int(jpeg[p]) << 8) | Int(jpeg[p + 1])
            if marker == 0xC0 && segLen >= 8 && p + 7 < jpeg.count {
                let sofH = (Int(jpeg[p + 3]) << 8) | Int(jpeg[p + 4])
                let sofW = (Int(jpeg[p + 5]) << 8) | Int(jpeg[p + 6])
                if sofH > 0 { height = sofH }
                if sofW > 0 { width = sofW }
                return
            }
            if segLen < 2 { return }
            p += segLen
        }
    }

    /// Patches JPEG `SOF0` (`0xFF 0xC0`) height ONLY when the scanner streamed `height == 0` (waiting for `#pen` / `DNL`).
    static func patchZeroSOF0Height(in jpeg: inout Data, width: Int, height: Int) {
        guard height > 0, height <= 65535, jpeg.count > 20, jpeg[0] == 0xFF, jpeg[1] == 0xD8 else { return }
        var i = 2
        let limit = min(jpeg.count - 9, 8192)
        while i < limit {
            if jpeg[i] != 0xFF { i += 1; continue }
            while i < limit && jpeg[i] == 0xFF { i += 1 }
            guard i < limit else { return }
            let marker = jpeg[i]
            i += 1
            if marker == 0xD9 || marker == 0xDA { return }
            if marker == 0x01 || (marker >= 0xD0 && marker <= 0xD8) { continue }
            guard i + 2 <= jpeg.count else { return }
            let segLen = (Int(jpeg[i]) << 8) | Int(jpeg[i + 1])
            if marker == 0xC0 && segLen >= 8 && i + 7 < jpeg.count {
                let curH = (Int(jpeg[i + 3]) << 8) | Int(jpeg[i + 4])
                if curH == 0 {
                    jpeg[i + 3] = UInt8((height >> 8) & 0xFF)
                    jpeg[i + 4] = UInt8(height & 0xFF)
                }
                let curW = (Int(jpeg[i + 5]) << 8) | Int(jpeg[i + 6])
                if curW == 0 && width > 0 && width <= 65535 {
                    jpeg[i + 5] = UInt8((width >> 8) & 0xFF)
                    jpeg[i + 6] = UInt8(width & 0xFF)
                }
                return
            }
            if segLen < 2 { return }
            i += segLen
        }
    }

    // MARK: - USB Panel Push-Scan Ready (`SRDY`) & Interrupt / `#PB ` Event Polling

    public func setPanelToPushScanReady(_ ready: Bool) throws {
        guard supportsPushScanReady else { return }
        try enterMode(1)
        guard panelPushScanReady != ready else { return }
        let param = ESCI2WireCodec.encodeFourCC(ready ? "#ON " : "#OFF")
        let (hdr, _) = try runCommand("SRDY", param: param, maxBusyRetries: 20)
        if let errC = hdr.errorCode {
            throw DS785WBridgeError.scannerOpenFailed(code: ESCI2WireCodec.mapWireErrorCode(errC))
        }
        panelPushScanReady = ready
    }

    public func pollPushScanEvent(
        interruptTimeoutMs: UInt32 = 120,
        includeStatCheck: Bool = false
    ) -> USBPushScanEvent {
        guard isOpen, let xport = transport else { return .disconnected }
        if currentMode != 1 {
            guard (try? enterMode(1)) != nil else { return .disconnected }
        }
        if supportsPushScanReady && !panelPushScanReady {
            _ = try? setPanelToPushScanReady(true)
        }

        if let pending = pendingPushButtonID, pending > 0 {
            pendingPushButtonID = nil
            return .scanRequested(buttonID: pending)
        }

        do {
            if let intr = try xport.readInterrupt(maxLength: 8, timeoutMs: interruptTimeoutMs),
               let eventType = intr.first {
                let eventID = intr.count > 1 ? Int(intr[1]) : 0
                switch eventType {
                case 0x01: // EP_INTERRPT_IDX_EVENT_ID (Pull / Button Scan Request)
                    return .scanRequested(buttonID: eventID > 0 ? eventID : 1)
                case 0x04: // EP_INTERRPT_IDX_REQUEST_PUSHSCAN (Touchscreen Push Scan Request)
                    if eventID > 0 {
                        return .scanRequested(buttonID: eventID)
                    }
                    if let (hdr, body) = try? runCommand("STAT", maxBusyRetries: 5) {
                        parseStat(body, header: hdr)
                        if let btn = pendingPushButtonID, btn > 0 {
                            pendingPushButtonID = nil
                            return .scanRequested(buttonID: btn)
                        }
                    }
                    return .scanRequested(buttonID: 1)
                case 0x02: // EP_INTERRPT_IDX_REQUEST_STOP
                    return .stopRequested
                case 0x03: // EP_INTERRPT_IDX_REQUEST_DISCONNECT
                    return .disconnected
                case 0x83: // EP_INTERRPT_IDX_NOTIFY_STATUS_CHANGE (Paper loaded/removed or panel state)
                    if let (hdr, body) = try? runCommand("STAT", maxBusyRetries: 5) {
                        parseStat(body, header: hdr)
                        if let btn = pendingPushButtonID, btn > 0 {
                            pendingPushButtonID = nil
                            return .scanRequested(buttonID: btn)
                        }
                    }
                    return .statusChanged
                default:
                    break
                }
            }
        } catch {
            return .disconnected
        }

        if includeStatCheck {
            guard let (hdr, body) = try? runCommand("STAT", maxBusyRetries: 5) else {
                return .disconnected
            }
            parseStat(body, header: hdr)
            if let btn = pendingPushButtonID, btn > 0 {
                pendingPushButtonID = nil
                return .scanRequested(buttonID: btn)
            }
        }

        return .none
    }

    // MARK: - Health, Maintenance, Cleaning & Calibration

    public func pollDocumentLoaded() -> Bool {
        if currentMode != 1 && currentMode != 2 {
            guard (try? enterMode(2)) != nil else { return documentLoaded }
        }
        if let (statHdr, statData) = try? runCommand("STAT") {
            parseStat(statData, header: statHdr)
        }
        return documentLoaded
    }

    public func readHealthSnapshot() -> ScannerHealthSnapshot {
        let prevMode = currentMode
        if (try? enterMode(prevMode == 1 ? 1 : 2)) != nil {
            if let (_, info) = try? runCommand("INFO") { parseInfo(info) }
            if let (statHdr, stat) = try? runCommand("STAT") { parseStat(stat, header: statHdr) }
        }
        if (try? enterMode(4)) != nil {
            if let (_, mInfo) = try? runCommand("INFO") { parseMaintenanceInfo(mInfo) }
            if let (_, mCapa) = try? runCommand("CAPA") { parseMaintenanceCapa(mCapa) }
            if let (_, mResa) = try? runCommand("RESA") { parseMaintenanceResults(mResa) }
        }
        if prevMode == 1 || prevMode == 2 {
            _ = try? enterMode(prevMode)
        }

        let simplex = maintenanceResults["SCNT"] ?? 0
        let duplex = maintenanceResults["DCNT"] ?? 0
        let fbCount = maintenanceResults["FB:CNT "] ?? 0
        let total = (simplex + duplex) > 0 ? (simplex + duplex) : fbCount

        let topF = decodeTopCorrection(maintenanceResults["TOPF"] ?? 0, range: maintTopFrontRange)
        let topB = decodeTopCorrection(maintenanceResults["TOPB"] ?? 0, range: maintTopBackRange)

        return ScannerHealthSnapshot(
            capturedAt: Date(),
            productName: productName,
            firmwareVersion: firmwareVersion,
            serialNumber: serialNumber,
            documentLoaded: documentLoaded,
            errorStatus: errorStatus,
            errorCode: errorCode,
            sensorGlassStatus: sensorGlassStatus,
            sensorGlassDirtSensitivity: maintenanceResults["#GLS"] ?? 1,
            totalScans: total,
            simplexScans: simplex,
            duplexScans: duplex,
            pickupRollerCount: maintenanceResults["PURL"] ?? 0,
            pickupRollerLifeLimit: maintenanceInfo["PURL"] ?? 200_000,
            retardRollerCount: maintenanceResults["RTRL"] ?? 0,
            retardRollerLifeLimit: maintenanceInfo["RTRL"] ?? 200_000,
            separationPadCount: maintenanceResults["SPAD"] ?? 0,
            separationPadLifeLimit: maintenanceInfo["SPAD"] ?? 200_000,
            rollerKitCount: maintenanceResults["RKIT"] ?? 0,
            rollerKitLifeLimit: maintenanceInfo["RKIT"] ?? 200_000,
            paperJamCount: maintenanceResults["JAM "] ?? 0,
            ultraSonicDoubleFeedCount: maintenanceResults["DFUS"] ?? 0,
            paperProtectionCount: maintenanceResults["PPRT"] ?? 0,
            powerSaveMinutes: maintenanceResults["#SAV"] ?? 15,
            powerOffMinutes: maintenanceResults["#POF"] ?? 60,
            directPowerOn: maintenanceResults["#DPO"] ?? 0,
            topCorrectionFront: topF,
            topCorrectionBack: topB,
            driveCorrectionFront: maintenanceResults["MAGF"] ?? 0,
            driveCorrectionBack: maintenanceResults["MAGB"] ?? 0
        )
    }

    public func runHardwareCleaning() throws {
        try enterMode(1)
        let param = ESCI2WireCodec.encodeFourCC("#ADF") + ESCI2WireCodec.encodeFourCC("CLEN")
        let (hdr, _) = try runCommand("MECH", param: param)
        if let errC = hdr.errorCode {
            throw DS785WBridgeError.scanFailed(message: "하드웨어 클리닝 명령 실패 (\(errC))")
        }
        _ = try runCommand("STAT")
    }

    public func runHardwareCalibration() throws {
        try enterMode(1)
        let param = ESCI2WireCodec.encodeFourCC("#ADF") + ESCI2WireCodec.encodeFourCC("CALB")
        let (hdr, _) = try runCommand("MECH", param: param)
        if let errC = hdr.errorCode {
            throw DS785WBridgeError.scanFailed(message: "센서 캘리브레이션 명령 실패 (\(errC))")
        }
        _ = try runCommand("STAT")
    }

    // MARK: - Register Read / Write Compatibility

    public func allSupportedKeys() -> [String] { Self.supportedRegisterKeys }

    public func readValue(forKey key: String) -> Any? {
        switch key {
        case ESCI2Key.productName: return productName
        case ESCI2Key.productVersion: return firmwareVersion
        case ESCI2Key.serialNumber: return serialNumber
        case ESCI2Key.documentLoaded: return NSNumber(value: documentLoaded ? 1 : 0)
        case ESCI2Key.errorStatus: return NSNumber(value: errorStatus)
        case ESCI2Key.errorCode: return NSNumber(value: errorCode)
        case ESCI2Key.sensorGlassStatus: return NSNumber(value: sensorGlassStatus)
        case ESCI2Key.simplexScanCounter: return NSNumber(value: maintenanceResults["SCNT"] ?? 0)
        case ESCI2Key.duplexScanCounter: return NSNumber(value: maintenanceResults["DCNT"] ?? 0)
        case ESCI2Key.rollerKitCounter: return NSNumber(value: maintenanceResults["RKIT"] ?? 0)
        case ESCI2Key.rollerKitLifeLimit: return NSNumber(value: maintenanceInfo["RKIT"] ?? 200_000)
        case ESCI2Key.pickupRollerCounter: return NSNumber(value: maintenanceResults["PURL"] ?? 0)
        case ESCI2Key.pickupRollerLifeLimit: return NSNumber(value: maintenanceInfo["PURL"] ?? 200_000)
        case ESCI2Key.retardRollerCounter: return NSNumber(value: maintenanceResults["RTRL"] ?? 0)
        case ESCI2Key.retardRollerLifeLimit: return NSNumber(value: maintenanceInfo["RTRL"] ?? 200_000)
        case ESCI2Key.separationPadCounter: return NSNumber(value: maintenanceResults["SPAD"] ?? 0)
        case ESCI2Key.separationPadLifeLimit: return NSNumber(value: maintenanceInfo["SPAD"] ?? 200_000)
        case ESCI2Key.paperJamCounter: return NSNumber(value: maintenanceResults["JAM "] ?? 0)
        case ESCI2Key.ultraSonicDoubleFeedCounter: return NSNumber(value: maintenanceResults["DFUS"] ?? 0)
        case ESCI2Key.paperProtectionCounter: return NSNumber(value: maintenanceResults["PPRT"] ?? 0)
        case ESCI2Key.powerSaveTime: return NSNumber(value: maintenanceResults["#SAV"] ?? 15)
        case ESCI2Key.powerOffTime: return NSNumber(value: maintenanceResults["#POF"] ?? 60)
        case ESCI2Key.directPowerOn: return NSNumber(value: maintenanceResults["#DPO"] ?? 0)
        case ESCI2Key.sensorGlassDirtSensitivity: return NSNumber(value: maintenanceResults["#GLS"] ?? 1)
        case ESCI2Key.documentTopCorrectionFront: return NSNumber(value: decodeTopCorrection(maintenanceResults["TOPF"] ?? 0, range: maintTopFrontRange))
        case ESCI2Key.documentTopCorrectionBack: return NSNumber(value: decodeTopCorrection(maintenanceResults["TOPB"] ?? 0, range: maintTopBackRange))
        case ESCI2Key.documentDriveCorrectionFront: return NSNumber(value: maintenanceResults["MAGF"] ?? 0)
        case ESCI2Key.documentDriveCorrectionBack: return NSNumber(value: maintenanceResults["MAGB"] ?? 0)
        default:
            return registerValues[key].map { NSNumber(value: $0) }
        }
    }

    private func decodeTopCorrection(_ wire: Int, range: ClosedRange<Int>?) -> Int {
        if let range, range.upperBound <= 120 {
            return Int((-Double(wire) * 25.4 / 100.0).rounded())
        }
        return -wire / 100
    }

    private func encodeTopCorrection(_ step: Int, range: ClosedRange<Int>?) -> Int {
        if let range, range.upperBound <= 120 {
            let mils = Int((-Double(step) * 0.1 / 25.4 * 1000.0).rounded())
            return max(range.lowerBound, min(range.upperBound, mils))
        }
        return -step * 100
    }

    public func availableValues(forKey key: String) -> Any? {
        switch key {
        case ESCI2Key.xResolution: return supportedXDPIs
        case ESCI2Key.yResolution: return supportedYDPIs
        case ESCI2Key.colorFormat: return supportedColorFormats
        case ESCI2Key.imageFormat: return supportedImageFormats
        case ESCI2Key.gammaMode: return supportedGammaModes
        case ESCI2Key.quietMode: return supportedQuietModes.isEmpty ? nil : supportedQuietModes
        case ESCI2Key.jpegQuality: return IndexSet(integersIn: 1...100)
        case ESCI2Key.duplex, ESCI2Key.paperEndDetection, ESCI2Key.autoCropping, ESCI2Key.overScan, ESCI2Key.skewCorrection:
            return IndexSet([0, 1])
        case ESCI2Key.doubleFeedDetection:
            return (adfCaps.contains("DFL0") || adfCaps.contains("DFL1")) ? IndexSet([0, 1]) : nil
        case ESCI2Key.laminatedPaperMode:
            return supportsLaminated ? IndexSet([0, 1]) : nil
        case ESCI2Key.eDocumentMode:
            return supportsEDocumentMode ? IndexSet([0, 1]) : nil
        case ESCI2Key.adfPaperProtection:
            return supportsPaperProtection ? IndexSet([0, 1]) : nil
        case ESCI2Key.pagesToBeScanned:
            return IndexSet(integersIn: 0...999)
        case ESCI2Key.threshold: return supportsThreshold ? IndexSet(integersIn: 0...255) : nil
        case ESCI2Key.powerSaveTime: return IndexSet(integersIn: maintPowerSaveRange)
        case ESCI2Key.powerOffTime: return maintPowerOffValues
        case ESCI2Key.sensorGlassDirtSensitivity: return IndexSet([0, 1, 2])
        case ESCI2Key.directPowerOn: return maintSupportsDirectPowerOn ? IndexSet([0, 1]) : nil
        default: return nil
        }
    }

    public func defaultValue(forKey key: String) -> Any? {
        switch key {
        case ESCI2Key.xResolution, ESCI2Key.yResolution: return NSNumber(value: 300)
        case ESCI2Key.colorFormat: return NSNumber(value: ESCI2ColorFormat.rgb24.rawValue)
        case ESCI2Key.imageFormat: return NSNumber(value: 1)
        case ESCI2Key.jpegQuality: return NSNumber(value: 80)
        case ESCI2Key.powerSaveTime: return NSNumber(value: 15)
        case ESCI2Key.powerOffTime: return NSNumber(value: 60)
        default: return nil
        }
    }

    public func writeValue(_ value: AnyObject, forKey key: String, commitMaintenance: Bool) {
        guard let intVal = (value as? NSNumber)?.intValue else { return }
        registerValues[key] = intVal
        guard commitMaintenance else { return }

        guard (try? enterMode(4)) != nil else { return }
        if !maintCapaParsed, let (_, mCapa) = try? runCommand("CAPA") {
            parseMaintenanceCapa(mCapa)
        }

        var payload = Data()
        switch key {
        case ESCI2Key.powerSaveTime:
            let clamped = max(maintPowerSaveRange.lowerBound, min(maintPowerSaveRange.upperBound, intVal))
            payload = ESCI2WireCodec.encodeFourCC("#SAV") + ESCI2WireCodec.encodeNumber(clamped)
            maintenanceResults["#SAV"] = clamped
        case ESCI2Key.powerOffTime:
            let resolved = ESCI2Session.resolveSupportedInt(intVal, available: maintPowerOffValues) ?? intVal
            payload = ESCI2WireCodec.encodeFourCC("#POF") + ESCI2WireCodec.encodeNumber(resolved)
            maintenanceResults["#POF"] = resolved
        case ESCI2Key.directPowerOn:
            guard !maintCapaParsed || maintSupportsDirectPowerOn else { return }
            payload = ESCI2WireCodec.encodeFourCC("#DPO") + ESCI2WireCodec.encodeFourCC(intVal != 0 ? "ON  " : "OFF ")
            maintenanceResults["#DPO"] = intVal != 0 ? 1 : 0
        case ESCI2Key.sensorGlassDirtSensitivity:
            let tag = (intVal <= 0) ? "OFF " : (intVal == 1 ? "LOW " : "NORM")
            payload = ESCI2WireCodec.encodeFourCC("#GLS") + ESCI2WireCodec.encodeFourCC(tag)
            maintenanceResults["#GLS"] = intVal
        case ESCI2Key.documentTopCorrectionFront:
            let wire = encodeTopCorrection(intVal, range: maintTopFrontRange)
            payload = ESCI2WireCodec.encodeFourCC("#ADF") + ESCI2WireCodec.encodeFourCC("TOPF") + ESCI2WireCodec.encodeNumber(wire)
            maintenanceResults["TOPF"] = wire
        case ESCI2Key.documentTopCorrectionBack:
            let wire = encodeTopCorrection(intVal, range: maintTopBackRange)
            payload = ESCI2WireCodec.encodeFourCC("#ADF") + ESCI2WireCodec.encodeFourCC("TOPB") + ESCI2WireCodec.encodeNumber(wire)
            maintenanceResults["TOPB"] = wire
        case ESCI2Key.documentDriveCorrectionFront:
            let clamped = maintMagFrontRange.map { max($0.lowerBound, min($0.upperBound, intVal)) } ?? intVal
            payload = ESCI2WireCodec.encodeFourCC("#ADF") + ESCI2WireCodec.encodeFourCC("MAGF") + ESCI2WireCodec.encodeNumber(clamped)
            maintenanceResults["MAGF"] = clamped
        case ESCI2Key.documentDriveCorrectionBack:
            guard !maintCapaParsed || maintSupportsMagBack else { return }
            let clamped = maintMagBackRange.map { max($0.lowerBound, min($0.upperBound, intVal)) } ?? intVal
            payload = ESCI2WireCodec.encodeFourCC("#ADF") + ESCI2WireCodec.encodeFourCC("MAGB") + ESCI2WireCodec.encodeNumber(clamped)
            maintenanceResults["MAGB"] = clamped
        default:
            return
        }

        _ = try? runCommand("PARA", param: payload)
    }

    public func dumpAllCapabilitiesJSON() -> [String: Any] {
        if maintenanceResults.isEmpty {
            _ = readHealthSnapshot()
        }
        var out: [String: Any] = [:]
        for k in allSupportedKeys() {
            var entry: [String: Any] = [:]
            if let cur = readValue(forKey: k) { entry["value"] = ESCI2Session.sanitizeCapabilityValueForJSON(cur) }
            if let def = defaultValue(forKey: k) { entry["default"] = ESCI2Session.sanitizeCapabilityValueForJSON(def) }
            if let av = availableValues(forKey: k) { entry["available"] = ESCI2Session.sanitizeCapabilityValueForJSON(av) }
            if !entry.isEmpty { out[k] = entry }
        }
        return out
    }

    // MARK: - Color Format Helpers

    private static func colorFormatToFourCC(_ code: Int) -> String {
        switch code {
        case ESCI2ColorFormat.rgb24.rawValue: return "C024"
        case ESCI2ColorFormat.rgb48.rawValue: return "C048"
        case ESCI2ColorFormat.rgb3.rawValue: return "C003"
        case ESCI2ColorFormat.mono8.rawValue: return "M008"
        case ESCI2ColorFormat.mono16.rawValue: return "M016"
        case ESCI2ColorFormat.mono1.rawValue: return "M001"
        case ESCI2ColorFormat.red8.rawValue: return "R008"
        case ESCI2ColorFormat.green8.rawValue: return "G008"
        case ESCI2ColorFormat.blue8.rawValue: return "B008"
        case ESCI2ColorFormat.red1.rawValue: return "R001"
        case ESCI2ColorFormat.green1.rawValue: return "G001"
        case ESCI2ColorFormat.blue1.rawValue: return "B001"
        default: return "C024"
        }
    }

    private static func fourCCToColorFormat(_ tag: String) -> Int? {
        switch tag {
        case "C024": return ESCI2ColorFormat.rgb24.rawValue
        case "C048": return ESCI2ColorFormat.rgb48.rawValue
        case "C003": return ESCI2ColorFormat.rgb3.rawValue
        case "M008": return ESCI2ColorFormat.mono8.rawValue
        case "M016": return ESCI2ColorFormat.mono16.rawValue
        case "M001": return ESCI2ColorFormat.mono1.rawValue
        case "R008": return ESCI2ColorFormat.red8.rawValue
        case "G008": return ESCI2ColorFormat.green8.rawValue
        case "B008": return ESCI2ColorFormat.blue8.rawValue
        case "R001": return ESCI2ColorFormat.red1.rawValue
        case "G001": return ESCI2ColorFormat.green1.rawValue
        case "B001": return ESCI2ColorFormat.blue1.rawValue
        default: return nil
        }
    }
}
