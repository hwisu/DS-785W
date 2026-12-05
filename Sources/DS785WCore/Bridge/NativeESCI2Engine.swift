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

public protocol ESCI2ByteTransport: AnyObject {
    var isNetworkTransport: Bool { get }
    func open() throws
    func close()
    func write(_ data: Data, committedReadLength: Int) throws
    func read(exact length: Int) throws -> Data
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
        var errCode: Int32 = 0
        guard let h = ds785w_usb_open(
            DS785WConstants.vendorID,
            DS785WConstants.productID,
            locationID,
            &errCode
        ) else {
            throw DS785WBridgeError.scannerOpenFailed(code: errCode != 0 ? errCode : 203)
        }
        handle = h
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
}

/// Pure-macOS TCP port 1865 `ISPacket` transport (TLS-first with automatic plain-TCP fallback).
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

    public init(host: String, port: UInt16 = DS785WConstants.esciNetworkPort) {
        self.host = ObjCInvoke.sanitizeHost(host)
        self.port = port
    }

    deinit { close() }

    public func open() throws {
        if isOpen { return }
        guard !host.isEmpty else { throw DS785WBridgeError.interfaceInitFailed("빈 호스트 주소") }

        // Try TLS first (accepting scanner's self-signed cert), then fall back to plain TCP on port 1865.
        do {
            try connectAndHandshake(useTLS: true)
            return
        } catch let err as DS785WBridgeError {
            if case .scannerOpenFailed(304) = err { throw err }
            closeStreamsOnly()
        } catch {
            closeStreamsOnly()
        }

        try connectAndHandshake(useTLS: false)
    }

    private func connectAndHandshake(useTLS: Bool) throws {
        let fd = try Self.connectTCP(host: host, port: port, timeoutSeconds: 8)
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
                kCFStreamSSLValidatesCertificateChain: kCFBooleanFalse!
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

        // 2. Send startJob (cmd = 0x21, dataType = 0x00)
        let startPayload: Data = (serverInfo & 0x10) != 0
            ? Data([0x01, 0xA0, 0x04, 0x00, 0x00, 0x01, 0x2C]) // 300s timeout TLV
            : Data()
        try writeISPacket(cmd: 0x21, dataType: 0x00, payload: startPayload)

        let reply = try readNonAsyncISPacket()
        guard reply.cmd == 0xA1, reply.payload.first == 0x06 else {
            throw DS785WBridgeError.scannerOpenFailed(code: 101)
        }
        isOpen = true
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
        try writeISPacket(cmd: 0x20, dataType: 0x00, payload: payload)
        if expectedRead > 0 {
            self.committedReadLength = expectedRead
        }
    }

    public func read(exact length: Int) throws -> Data {
        guard length > 0 else { return Data() }

        if committedReadLength > 0 {
            committedReadLength = max(0, committedReadLength - length)
        } else {
            var req = Data(capacity: 8)
            appendBE32(0, to: &req)
            appendBE32(UInt32(length), to: &req)
            try writeISPacket(cmd: 0x20, dataType: 0x00, payload: req)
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
            if pkt.cmd == 0x90 { continue } // ignore async push notification packets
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
        guard payloadLen >= 0, payloadLen <= 64 * 1024 * 1024 else {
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
        var out = Data(count: length)
        try out.withUnsafeMutableBytes { raw in
            guard let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
            var got = 0
            while got < length {
                let n = CFReadStreamRead(rStream, base + got, length - got)
                if n <= 0 {
                    throw DS785WBridgeError.scannerOpenFailed(code: 202)
                }
                got += n
            }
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

    private static func connectTCP(host: String, port: UInt16, timeoutSeconds: Int32) throws -> Int32 {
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
                setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &one, socklen_t(MemoryLayout<Int32>.size))

                let flags = fcntl(fd, F_GETFL, 0)
                _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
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
                    _ = fcntl(fd, F_SETFL, flags)
                    var tv = timeval(tv_sec: 35, tv_usec: 0)
                    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
                    setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
                    return fd
                }
                Darwin.close(fd)
            }
            cur = ai.pointee.ai_next
        }
        throw DS785WBridgeError.interfaceOpenFailed(code: 203)
    }
}

// MARK: - Standalone Native ESC/I-2 Session

/// Clean-room standalone ESC/I-2 hardware session supporting both USB (`IOKit`) and Wi-Fi (`TCP 1865 ISPacket`)
/// without requiring any Epson software or system frameworks.
public final class NativeESCI2Session {
    public static let supportedRegisterKeys: [String] = ESCI2RegisterGuide.sortedKeys(
        Array(Set(ESCI2Key.curatedCatalog.map(\.key) + [
            ESCI2Key.functionalUnitType, ESCI2Key.xResolution, ESCI2Key.yResolution,
            ESCI2Key.colorFormat, ESCI2Key.imageFormat, ESCI2Key.jpegQuality,
            ESCI2Key.gammaMode, ESCI2Key.colorMatrixMode, ESCI2Key.skipImageEnhancement,
            ESCI2Key.autoCropping, ESCI2Key.autoCroppingInscribed, ESCI2Key.overScan,
            ESCI2Key.overScanForCropping, ESCI2Key.skewCorrection, ESCI2Key.paperEndDetection,
            ESCI2Key.duplex, ESCI2Key.pagesToBeScanned, ESCI2Key.brightness, ESCI2Key.contrast,
            ESCI2Key.threshold, ESCI2Key.backgroundRemoval, ESCI2Key.sharpnessFilterLevel,
            ESCI2Key.detectBlankPageEnabled, ESCI2Key.detectBlankPageLevel,
            ESCI2Key.detectColorTypeEnabled, ESCI2Key.doubleFeedDetection,
            ESCI2Key.adfPaperProtection, ESCI2Key.quietMode, ESCI2Key.laminatedPaperMode,
            ESCI2Key.documentFeederBGLevelFront, ESCI2Key.documentFeederBGLevelBack,
            ESCI2Key.productName, ESCI2Key.productVersion, ESCI2Key.serialNumber,
            ESCI2Key.documentLoaded, ESCI2Key.errorStatus, ESCI2Key.errorCode,
            ESCI2Key.sensorGlassStatus, ESCI2Key.sensorGlassDirtSensitivity,
            ESCI2Key.scanCounter, ESCI2Key.simplexScanCounter, ESCI2Key.duplexScanCounter,
            ESCI2Key.pickupRollerCounter, ESCI2Key.pickupRollerLifeLimit,
            ESCI2Key.retardRollerCounter, ESCI2Key.retardRollerLifeLimit,
            ESCI2Key.separationPadCounter, ESCI2Key.separationPadLifeLimit,
            ESCI2Key.rollerKitCounter, ESCI2Key.rollerKitLifeLimit,
            ESCI2Key.paperJamCounter, ESCI2Key.ultraSonicDoubleFeedCounter,
            ESCI2Key.paperProtectionCounter, ESCI2Key.powerSaveTime, ESCI2Key.powerOffTime,
            ESCI2Key.directPowerOn, ESCI2Key.documentTopCorrectionFront,
            ESCI2Key.documentTopCorrectionBack, ESCI2Key.documentDriveCorrectionFront,
            ESCI2Key.documentDriveCorrectionBack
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
    private var firmwareVersion: String = "-"
    private var serialNumber: String = "-"
    private var baseXDPI: Int = 600
    private var baseYDPI: Int = 600
    private var maxADFSizeInches = CGSize(width: 8.55, height: 15.0)
    private var maxLongADFSizeInches = CGSize(width: 8.55, height: 101.6)
    private var isTwoPassDuplex = false
    private var maxBufferSize: Int = 262_144

    private var adfCaps = Set<String>()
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
    private var supportedQuietModes = IndexSet([0, 1, 2])
    private var supportsSkipEnhancement = true
    private var supportsBlankPage = true
    private var supportsColorMatrixUnit = true
    private var supportsDoubleFeedRange = false
    private var supportsLaminated = false

    private var frontPlatenBG: PlatenBGLevel?
    private var backPlatenBG: PlatenBGLevel?

    // Cached status & maintenance values
    private var documentLoaded = false
    private var errorStatus = 0
    private var errorCode = 0
    private var sensorGlassStatus = 0
    private var maintenanceInfo: [String: Int] = [:]
    private var maintenanceResults: [String: Int] = [:]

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
            if let (_, statData) = try? runCommand("STAT") {
                parseStat(statData)
            }
        } catch {
            close()
            throw error
        }
    }

    public func close() {
        guard isOpen || transport != nil else { return }
        if currentMode != 0 {
            _ = try? sendFinalize()
        }
        transport?.close()
        transport = nil
        currentMode = 0
        isOpen = false
        isCaptured = false
    }

    private func enterMode(_ desired: Int) throws {
        guard currentMode != desired else { return }
        guard let xport = transport else { throw DS785WBridgeError.interfaceOpenFailed(code: 203) }

        if currentMode != 0 {
            let leavingMaint = (currentMode == 4)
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
        return ESCI2WireCodec.parseReplyHeader(hdrData)
    }

    @discardableResult
    private func runCommand(_ command: String, param: Data? = nil, maxBusyRetries: Int = 150) throws -> (ESCI2ReplyHeader, Data) {
        guard let xport = transport else { throw DS785WBridgeError.interfaceOpenFailed(code: 203) }

        for _ in 0..<max(1, maxBusyRetries) {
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
            let payload = hdr.dataLength > 0 ? try xport.read(exact: hdr.dataLength) : Data()

            if let nrd = hdr.notReady {
                if nrd == "BUSY" || nrd == "WUP " {
                    Thread.sleep(forTimeInterval: 0.10)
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
                if let s = args.first?.stringValue, !s.isEmpty { productName = s }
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

    private func parseCapa(_ data: Data) {
        for (key, args) in ESCI2WireCodec.parseSections(data) {
            switch key {
            case "#ADF":
                adfCaps = Set(args.compactMap(\.fourCCValue))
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

    private func parseStat(_ data: Data) {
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
            default:
                break
            }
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
        if let (_, statData) = try? runCommand("STAT") {
            parseStat(statData)
            if errorStatus == 302 { throw DS785WBridgeError.scannerOpenFailed(code: 302) }
            if errorStatus == 303 || errorStatus == 305 {
                throw DS785WBridgeError.scannerOpenFailed(code: Int32(errorStatus))
            }
        }

        let targetDPI = max(DS785WConstants.minResolution, min(DS785WConstants.maxUpscaledResolution, params.dpi))
        let maxHwX = min(supportedXDPIs.last ?? DS785WConstants.maxSensorOpticalDPI, DS785WConstants.maxSensorOpticalDPI)
        let maxHwY = min(supportedYDPIs.last ?? DS785WConstants.maxSensorOpticalDPI, DS785WConstants.maxSensorOpticalDPI)
        let hwXDPI = ESCI2Session.resolveHardwareDPI(min(targetDPI, maxHwX), available: supportedXDPIs) ?? min(targetDPI, 600)
        let hwYDPI = ESCI2Session.resolveHardwareDPI(min(targetDPI, maxHwY), available: supportedYDPIs) ?? min(targetDPI, 600)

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

        // Build PARA entries in exact ESC/I-2 priority order, chunked to <= 1024 bytes on parameter boundaries
        var entries: [Data] = []

        // 1. #ADF + sub-options
        var adfEntry = ESCI2WireCodec.encodeFourCC("#ADF")
        if params.duplex && (adfCaps.isEmpty || adfCaps.contains("DPLX")) {
            adfEntry.append(ESCI2WireCodec.encodeFourCC("DPLX"))
        }
        if adfCaps.isEmpty || adfCaps.contains("PEDT") {
            adfEntry.append(ESCI2WireCodec.encodeFourCC("PEDT"))
        }
        switch params.doubleFeedPolicy {
        case .off:
            if adfCaps.contains("DFL0") { adfEntry.append(ESCI2WireCodec.encodeFourCC("DFL0")) }
        case .standard, .rangedZone:
            if adfCaps.isEmpty || adfCaps.contains("DFL1") { adfEntry.append(ESCI2WireCodec.encodeFourCC("DFL1")) }
        case .highSensitivity:
            if adfCaps.contains("DFL2") { adfEntry.append(ESCI2WireCodec.encodeFourCC("DFL2")) }
            else if adfCaps.contains("DFL1") { adfEntry.append(ESCI2WireCodec.encodeFourCC("DFL1")) }
        }
        if params.autoCrop {
            // Hardware auto-crop is only available at <=300 dpi on DS-785W
            let hwCropOK = hwXDPI <= 300 && (adfCaps.isEmpty || adfCaps.contains("CRP ") || adfCaps.contains("CRPI"))
            if hwCropOK && !isMacDirect {
                if params.inscribedAutoCrop && adfCaps.contains("CRPI") {
                    adfEntry.append(ESCI2WireCodec.encodeFourCC("CRPI"))
                } else {
                    adfEntry.append(ESCI2WireCodec.encodeFourCC("CRP "))
                }
            } else if hwCropOK && isMacDirect {
                adfEntry.append(ESCI2WireCodec.encodeFourCC("CRP "))
            } else {
                if adfCaps.isEmpty || adfCaps.contains("OVTN") {
                    adfEntry.append(ESCI2WireCodec.encodeFourCC("OVTN"))
                } else if adfCaps.contains("OVSN") {
                    adfEntry.append(ESCI2WireCodec.encodeFourCC("OVSN"))
                }
            }
        } else if params.overScan && adfCaps.contains("OVSN") {
            adfEntry.append(ESCI2WireCodec.encodeFourCC("OVSN"))
        }
        if !isMacDirect && params.hardwareSkewCorrection && hwXDPI <= 300 && (adfCaps.isEmpty || adfCaps.contains("SKEW")) {
            adfEntry.append(ESCI2WireCodec.encodeFourCC("SKEW"))
        }
        entries.append(adfEntry)

        // 2-5. Resolution, Color, Format
        entries.append(ESCI2WireCodec.encodeFourCC("#RSM") + ESCI2WireCodec.encodeInt(hwXDPI))
        entries.append(ESCI2WireCodec.encodeFourCC("#RSS") + ESCI2WireCodec.encodeInt(hwYDPI))
        entries.append(ESCI2WireCodec.encodeFourCC("#COL") + ESCI2WireCodec.encodeFourCC(colorFourCC))
        entries.append(ESCI2WireCodec.encodeFourCC("#FMT") + ESCI2WireCodec.encodeFourCC(imgFmtFourCC))

        if desiredImgFmt == 1 && !isOneBit {
            let q: Int = isMacDirect
                ? (targetDPI > hwXDPI ? max(98, min(100, params.jpegQuality)) : max(96, min(98, params.jpegQuality)))
                : max(1, min(100, params.jpegQuality))
            entries.append(ESCI2WireCodec.encodeFourCC("#JPG") + ESCI2WireCodec.encodeDecimal(q))
        }
        if isOneBit {
            entries.append(ESCI2WireCodec.encodeFourCC("#THR") + ESCI2WireCodec.encodeDecimal(max(0, min(255, params.threshold))))
        }
        if !isMacDirect {
            if params.contrast != 0 {
                entries.append(ESCI2WireCodec.encodeFourCC("#CTR") + ESCI2WireCodec.encodeInt(params.contrast))
            }
            if params.brightness != 0 {
                entries.append(ESCI2WireCodec.encodeFourCC("#BRT") + ESCI2WireCodec.encodeInt(params.brightness))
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
        // Gamma mode: perceptual sRGB gamma 2.2 (fallback 1.8) and factory-calibrated sRGB color matrix
        // for both modes so 8-bit captures never suffer from linear-gamma darkening or desaturated CIS RGB.
        let gammaOrder: [ESCI2GammaMode] = [.gamma22, .gamma18, .linear10]
        if let gm = gammaOrder.first(where: { supportedGammaModes.contains($0.rawValue) }) {
            let gmTag = (gm == .linear10) ? "UG10" : (gm == .gamma18 ? "UG18" : "UG22")
            entries.append(ESCI2WireCodec.encodeFourCC("#GMM") + ESCI2WireCodec.encodeFourCC(gmTag))
        }
        if let qCode = ESCI2Session.resolveQuietModeCode(enabled: params.quietMode, supported: supportedQuietModes) {
            let qTag = (qCode == 2) ? "ON  " : (qCode == 1 ? "OFF " : "PREF")
            entries.append(ESCI2WireCodec.encodeFourCC("#QIT") + ESCI2WireCodec.encodeFourCC(qTag))
        }
        if params.doubleFeedPolicy == .rangedZone && supportsDoubleFeedRange,
           let offMm = params.doubleFeedRangeOffsetMm, let lenMm = params.doubleFeedRangeLengthMm {
            var dfa = ESCI2WireCodec.encodeFourCC("#DFA")
            dfa.append(ESCI2WireCodec.encodeInt(Int((offMm / 25.4 * 100.0).rounded())))
            dfa.append(ESCI2WireCodec.encodeInt(Int((lenMm / 25.4 * 100.0).rounded())))
            entries.append(dfa)
        }
        if supportsLaminated && params.laminatedPaperMode {
            entries.append(ESCI2WireCodec.encodeFourCC("#LAM") + ESCI2WireCodec.encodeFourCC("ON  "))
        }

        var pageLimit = max(0, params.maxPages)
        if params.duplex && pageLimit > 0 && (pageLimit & 1) == 1 {
            pageLimit += 1 // ESC/I-2 duplex #PAG counts surfaces
        }
        entries.append(ESCI2WireCodec.encodeFourCC("#PAG") + ESCI2WireCodec.encodeDecimal(pageLimit))

        // Scan area in pixels at (hwXDPI, hwYDPI)
        var areaW = Int((params.pageWidthMm / 25.4) * Double(hwXDPI))
        var areaH = Int((params.pageHeightMm / 25.4) * Double(hwYDPI))
        if params.autoCrop {
            let wIn = min(8.55, Double(maxADFSizeInches.width))
            let hIn = min(15.0, Double(maxADFSizeInches.height))
            areaW = max(areaW, Int((wIn * Double(hwXDPI)).rounded(.down)))
            areaH = max(areaH, Int((hIn * Double(hwYDPI)).rounded(.down)))
        }
        let maxPxW = max(64, Int((Double(maxLongADFSizeInches.width) * Double(hwXDPI)).rounded(.down)))
        let maxPxH = max(64, Int((Double(maxLongADFSizeInches.height) * Double(hwYDPI)).rounded(.down)))
        areaW = max(64, min(areaW, maxPxW))
        areaH = max(64, min(areaH, maxPxH))

        var acq = ESCI2WireCodec.encodeFourCC("#ACQ")
        acq.append(ESCI2WireCodec.encodeInt(0))
        acq.append(ESCI2WireCodec.encodeInt(0))
        acq.append(ESCI2WireCodec.encodeInt(areaW))
        acq.append(ESCI2WireCodec.encodeInt(areaH))
        entries.append(acq)

        entries.append(ESCI2WireCodec.encodeFourCC("#BSZ") + ESCI2WireCodec.encodeInt(maxBufferSize))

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

        var keepLooping = true
        while keepLooping {
            let (hdr, block) = try runCommand("IMG ")

            if let errC = hdr.errorCode {
                if pageStartCount > 0 && errC == "PE  " {
                    break // Normal end-of-batch paper empty
                }
                throw DS785WBridgeError.scannerOpenFailed(code: ESCI2WireCodec.mapWireErrorCode(errC))
            }
            if hdr.attention == "CAN " {
                break
            }

            keepLooping = (hdr.leftCount == nil || hdr.leftCount != 0) && !hdr.suspended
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

                // Patch SOF0 height=0 on hardware-streamed PEDT/CRP JPEGs so ImageIO decodes cleanly.
                if effectiveImgFmt == 1 && acc.height > 0 {
                    Self.patchZeroSOF0Height(in: &acc.data, width: acc.width, height: acc.height)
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

            if keepLooping && block.isEmpty && hdr.pageEnd == nil {
                Thread.sleep(forTimeInterval: 0.10)
            }
        }

        if anyDoubleFeed && emittedCount == 0 {
            throw DS785WBridgeError.scannerOpenFailed(code: 304)
        }
        onTransferCompleted?()
        return completedPages
    }

    /// Patches JPEG `SOF0` (`0xFF 0xC0`) height ONLY when the scanner streamed `height == 0` (waiting for `#pen`).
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

    // MARK: - Health, Maintenance, Cleaning & Calibration

    public func readHealthSnapshot() -> ScannerHealthSnapshot {
        let prevMode = currentMode
        if (try? enterMode(prevMode == 1 ? 1 : 2)) != nil {
            if let (_, info) = try? runCommand("INFO") { parseInfo(info) }
            if let (_, stat) = try? runCommand("STAT") { parseStat(stat) }
        }
        if (try? enterMode(4)) != nil {
            if let (_, mInfo) = try? runCommand("INFO") { parseMaintenanceInfo(mInfo) }
            if let (_, mResa) = try? runCommand("RESA") { parseMaintenanceResults(mResa) }
        }
        if prevMode == 1 || prevMode == 2 {
            _ = try? enterMode(prevMode)
        }

        let simplex = maintenanceResults["SCNT"] ?? 0
        let duplex = maintenanceResults["DCNT"] ?? 0
        let fbCount = maintenanceResults["FB:CNT "] ?? 0
        let total = (simplex + duplex) > 0 ? (simplex + duplex) : fbCount

        // Convert wire microns/tenths back to UI step integers (`TOPF`: -val*100 -> -val/100; `MAGF`: tenths)
        let topF = -(maintenanceResults["TOPF"] ?? 0) / 100
        let topB = -(maintenanceResults["TOPB"] ?? 0) / 100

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
        case ESCI2Key.documentTopCorrectionFront: return NSNumber(value: -(maintenanceResults["TOPF"] ?? 0) / 100)
        case ESCI2Key.documentTopCorrectionBack: return NSNumber(value: -(maintenanceResults["TOPB"] ?? 0) / 100)
        case ESCI2Key.documentDriveCorrectionFront: return NSNumber(value: maintenanceResults["MAGF"] ?? 0)
        case ESCI2Key.documentDriveCorrectionBack: return NSNumber(value: maintenanceResults["MAGB"] ?? 0)
        default:
            return registerValues[key].map { NSNumber(value: $0) }
        }
    }

    public func availableValues(forKey key: String) -> Any? {
        switch key {
        case ESCI2Key.xResolution: return supportedXDPIs
        case ESCI2Key.yResolution: return supportedYDPIs
        case ESCI2Key.colorFormat: return supportedColorFormats
        case ESCI2Key.imageFormat: return supportedImageFormats
        case ESCI2Key.gammaMode: return supportedGammaModes
        case ESCI2Key.quietMode: return supportedQuietModes
        case ESCI2Key.jpegQuality: return IndexSet(integersIn: 1...100)
        case ESCI2Key.threshold: return IndexSet(integersIn: 0...255)
        case ESCI2Key.powerSaveTime: return IndexSet(integersIn: 1...240)
        case ESCI2Key.powerOffTime: return IndexSet(integersIn: 0...480)
        case ESCI2Key.sensorGlassDirtSensitivity: return IndexSet([0, 1, 2])
        case ESCI2Key.directPowerOn: return IndexSet([0, 1])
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

        var payload = Data()
        switch key {
        case ESCI2Key.powerSaveTime:
            payload = ESCI2WireCodec.encodeFourCC("#SAV") + ESCI2WireCodec.encodeDecimal(intVal)
            maintenanceResults["#SAV"] = intVal
        case ESCI2Key.powerOffTime:
            payload = ESCI2WireCodec.encodeFourCC("#POF") + ESCI2WireCodec.encodeDecimal(intVal)
            maintenanceResults["#POF"] = intVal
        case ESCI2Key.directPowerOn:
            payload = ESCI2WireCodec.encodeFourCC("#DPO") + ESCI2WireCodec.encodeFourCC(intVal != 0 ? "ON  " : "OFF ")
            maintenanceResults["#DPO"] = intVal != 0 ? 1 : 0
        case ESCI2Key.sensorGlassDirtSensitivity:
            let tag = (intVal <= 0) ? "OFF " : (intVal == 1 ? "LOW " : "NORM")
            payload = ESCI2WireCodec.encodeFourCC("#GLS") + ESCI2WireCodec.encodeFourCC(tag)
            maintenanceResults["#GLS"] = intVal
        case ESCI2Key.documentTopCorrectionFront:
            let wire = -intVal * 100
            payload = ESCI2WireCodec.encodeFourCC("#ADF") + ESCI2WireCodec.encodeFourCC("TOPF") + ESCI2WireCodec.encodeInt(wire)
            maintenanceResults["TOPF"] = wire
        case ESCI2Key.documentTopCorrectionBack:
            let wire = -intVal * 100
            payload = ESCI2WireCodec.encodeFourCC("#ADF") + ESCI2WireCodec.encodeFourCC("TOPB") + ESCI2WireCodec.encodeInt(wire)
            maintenanceResults["TOPB"] = wire
        case ESCI2Key.documentDriveCorrectionFront:
            payload = ESCI2WireCodec.encodeFourCC("#ADF") + ESCI2WireCodec.encodeFourCC("MAGF") + ESCI2WireCodec.encodeInt(intVal)
            maintenanceResults["MAGF"] = intVal
        case ESCI2Key.documentDriveCorrectionBack:
            payload = ESCI2WireCodec.encodeFourCC("#ADF") + ESCI2WireCodec.encodeFourCC("MAGB") + ESCI2WireCodec.encodeInt(intVal)
            maintenanceResults["MAGB"] = intVal
        default:
            return
        }

        if (try? enterMode(4)) != nil {
            _ = try? runCommand("PARA", param: payload)
        }
    }

    public func dumpAllCapabilitiesJSON() -> [String: Any] {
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
