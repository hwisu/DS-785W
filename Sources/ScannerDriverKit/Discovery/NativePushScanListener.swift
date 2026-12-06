import CoreFoundation
import Darwin
import Foundation

/// Represents an active local RFC1918 (`10/8`, `172.16/12`, `192.168/16`) or link-local (`169.254/16`) IPv4 subnet.
/// Used to ensure Push Scan listeners NEVER bind or accept traffic on public WAN interfaces.
public struct LocalPrivateSubnet: Equatable, Sendable {
    public let interfaceName: String
    /// Local interface IPv4 address in host byte order.
    public let address: UInt32
    /// Subnet netmask in host byte order.
    public let netmask: UInt32
    public let ipString: String

    public init(interfaceName: String, address: UInt32, netmask: UInt32, ipString: String) {
        self.interfaceName = interfaceName
        self.address = address
        self.netmask = netmask
        self.ipString = ipString
    }

    /// Parses a dotted-quad IPv4 string into host byte order.
    public static func parseIPv4HostOrder(_ ip: String) -> UInt32? {
        var addr = in_addr()
        guard inet_pton(AF_INET, ip, &addr) == 1 else { return nil }
        return UInt32(bigEndian: addr.s_addr)
    }

    /// Returns `true` strictly for RFC1918 private networks and RFC3927 link-local (`169.254.0.0/16`).
    /// Explicitly excludes public WAN, CGNAT (`100.64.0.0/10`), loopback (`127.0.0.0/8`), multicast, and broadcast.
    public static func isPrivateOrLinkLocalIPv4(_ hostOrderIP: UInt32) -> Bool {
        if (hostOrderIP & 0xFF00_0000) == 0x0A00_0000 { return true } // 10.0.0.0/8
        if (hostOrderIP & 0xFFF0_0000) == 0xAC10_0000 { return true } // 172.16.0.0/12
        if (hostOrderIP & 0xFFFF_0000) == 0xC0A8_0000 { return true } // 192.168.0.0/16
        if (hostOrderIP & 0xFFFF_0000) == 0xA9FE_0000 { return true } // 169.254.0.0/16
        return false
    }

    /// Returns `true` if `candidateHostOrderIP` is a valid peer host address on this private subnet
    /// (excluding our own IP, the subnet network address, and the directed broadcast address).
    public func contains(_ candidateHostOrderIP: UInt32) -> Bool {
        guard Self.isPrivateOrLinkLocalIPv4(candidateHostOrderIP),
              netmask != 0,
              candidateHostOrderIP != address else {
            return false
        }
        guard (candidateHostOrderIP & netmask) == (address & netmask) else {
            return false
        }
        if netmask < 0xFFFF_FFFE {
            let hostMask = ~netmask
            let hostPart = candidateHostOrderIP & hostMask
            if hostPart == 0 || hostPart == hostMask {
                return false
            }
        }
        return true
    }

    /// Enumerates active, non-loopback private/link-local IPv4 interfaces on this Mac.
    public static func activePrivateSubnets() -> [LocalPrivateSubnet] {
        var result: [LocalPrivateSubnet] = []
        var ifaddrPtr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddrPtr) == 0, let first = ifaddrPtr else { return result }
        defer { freeifaddrs(first) }

        var cur: UnsafeMutablePointer<ifaddrs>? = first
        while let iface = cur {
            let flags = Int32(iface.pointee.ifa_flags)
            let isUp = (flags & IFF_UP) != 0
            let isLoopback = (flags & IFF_LOOPBACK) != 0
            if isUp && !isLoopback,
               let sa = iface.pointee.ifa_addr, sa.pointee.sa_family == sa_family_t(AF_INET),
               let nsa = iface.pointee.ifa_netmask, nsa.pointee.sa_family == sa_family_t(AF_INET) {
                var sinAddr = sa.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr }
                let maskAddr = nsa.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr }
                let hostAddr = UInt32(bigEndian: sinAddr.s_addr)
                let hostMask = UInt32(bigEndian: maskAddr.s_addr)
                if isPrivateOrLinkLocalIPv4(hostAddr),
                   !result.contains(where: { $0.address == hostAddr }) {
                    var ipBuf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
                    if inet_ntop(AF_INET, &sinAddr, &ipBuf, socklen_t(ipBuf.count)) != nil {
                        let ipStr = String(cString: ipBuf)
                        let ifName = iface.pointee.ifa_name.map { String(cString: $0) } ?? ""
                        result.append(
                            LocalPrivateSubnet(
                                interfaceName: ifName,
                                address: hostAddr,
                                netmask: hostMask,
                                ipString: ipStr
                            )
                        )
                    }
                }
            }
            cur = iface.pointee.ifa_next
        }
        return result
    }

    /// Authorizes an inbound peer IP:
    /// - Unconditionally rejects public WAN, CGNAT, loopback, multicast, broadcast, and self IPs.
    /// - If `allowedScannerIP` is explicitly configured, requires exact match (still restricted to private IPv4).
    /// - Otherwise requires membership in at least one active local private subnet.
    public static func isAuthorizedPeerIP(
        _ ip: String,
        allowedScannerIP: String?,
        subnets: [LocalPrivateSubnet]
    ) -> Bool {
        guard let peerAddr = parseIPv4HostOrder(ip),
              isPrivateOrLinkLocalIPv4(peerAddr) else {
            return false
        }
        for subnet in subnets {
            if peerAddr == subnet.address {
                return false
            }
            if subnet.netmask != 0 && subnet.netmask < 0xFFFF_FFFE &&
                (peerAddr & subnet.netmask) == (subnet.address & subnet.netmask) {
                let hostMask = ~subnet.netmask
                let hostPart = peerAddr & hostMask
                if hostPart == 0 || hostPart == hostMask {
                    return false
                }
            }
        }
        if let allowed = allowedScannerIP, !allowed.isEmpty {
            return ip == allowed
        }
        return subnets.contains(where: { $0.contains(peerAddr) })
    }
}

/// Parsed Wi-Fi touchscreen / panel Push Scan trigger received on TCP port 2968.
public struct WiFiPushScanTrigger: Equatable, Sendable {
    public let peerIP: String
    public let productName: String?
    public let pushScanID: String?
    public let jobNumber: Int?
    /// Non-nil when `<PushScanIDIn>` explicitly encodes simplex (`'0'`) or duplex (`'1'`).
    public let duplexOverride: Bool?
    public let action: String

    public init(
        peerIP: String,
        productName: String?,
        pushScanID: String?,
        jobNumber: Int?,
        duplexOverride: Bool?,
        action: String
    ) {
        self.peerIP = peerIP
        self.productName = productName
        self.pushScanID = pushScanID
        self.jobNumber = jobNumber
        self.duplexOverride = duplexOverride
        self.action = action
    }
}

/// Parsed UDP `02 06` multicast announcement from an Epson scanner on `239.255.255.253:2968`.
public struct PrinterAnnouncement: Equatable, Sendable {
    public let seq: UInt8
    public let productName: String?
    public let requestedTags: [String]?

    public init(seq: UInt8, productName: String?, requestedTags: [String]?) {
        self.seq = seq
        self.productName = productName
        self.requestedTags = requestedTags
    }
}

public enum PushScanHTTPRequestKind: String, Equatable, Sendable {
    case jobList
    case pushScan
    case scanEnd
    case unknown
}

public struct ParsedPushScanHTTPRequest: Equatable, Sendable {
    public let kind: PushScanHTTPRequestKind
    public let xuid: String
    public let protocolVersion: String
    public let pushScanID: String?
    public let jobNumber: Int?
    public let productName: String?
    public let ipAddress: String?
    public let capabilities: [String]
    public let duplexOverride: Bool?
    public let action: String
}

/// Standalone clean-room Epson NetScanMonitor v2/v3 Wi-Fi Push Scan listener.
///
/// Security hardened:
/// - NEVER binds `0.0.0.0` (`INADDR_ANY`) or joins multicast on public WAN interfaces; TCP & UDP sockets
///   bind exclusively to active RFC1918 / link-local interfaces and multicast `239.255.255.253`.
/// - Authorizes only peers on active local private subnets (or explicitly pinned private `allowedScannerIP`).
/// - Enforces TCP concurrency cap, short socket timeouts, early HTTP header/body size limits, strict
///   header/XML output sanitization, UDP per-peer cooldown, and IS-magic peek before transmitting `JOBW`/`JOBR`.
public final class NativePushScanListener: @unchecked Sendable {
    public static let multicastAddress = "239.255.255.253"
    public static let defaultPort: UInt16 = 2968
    public static let knownKeepaliveTags: [String] = ["Ver", "ClientName", "IPAddress", "EventPort", "Group"]
    private static let v2DefaultTags: [String] = ["ClientName", "IPAddress", "EventPort"]
    private static let xmlNamespace = "http://schema.epson.net/EpsonNet/Scan/2004/pushscan"
    public static let maxHTTPHeaderBytes = 2048
    public static let maxHTTPBodyBytes = 4096
    private static let maxHTTPRequestBytes = 8 * 1024
    private static let maxConcurrentTCPClients = 2
    private static let udpPeerCooldownSeconds: Double = 3.0

    /// Verified NetScanMonitor v3 `JOBW` dummy-job record (UTF-16LE "Dummy") for `JobList` commit.
    public static let jobWriteDummyPayload = Data([
        0x4A, 0x4F, 0x42, 0x57, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
        0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x01, 0x1A, 0x18, 0x00,
        0x00, 0x00, 0x00, 0x0A, 0x00, 0x00, 0x44, 0x00, 0x75, 0x00, 0x6D, 0x00,
        0x6D, 0x00, 0x79, 0x00, 0x03, 0x00, 0x00, 0x00, 0x02, 0x00, 0x00, 0x02,
        0x01, 0x00
    ])

    public let clientName: String
    public let tcpPort: UInt16
    public let udpPort: UInt16
    public let enableMulticastUDP: Bool
    public let allowedScannerIP: String?
    public let enableV3JobControl: Bool
    private let allowedSubnetsOverride: [LocalPrivateSubnet]?

    public var onLog: ((String) -> Void)?
    public var onScannerAnnounced: ((String, String?) -> Void)?
    public var isScannerBusy: (() -> Bool)?
    public var onPushScanTriggered: ((WiFiPushScanTrigger) -> Void)?

    private var _boundTCPPort: UInt16 = 0
    private var _isRunning: Bool = false

    public var boundTCPPort: UInt16 {
        stateLock.withLock { _boundTCPPort }
    }

    public var isRunning: Bool {
        stateLock.withLock { _isRunning }
    }

    private let queue = DispatchQueue(label: "com.local.ds785w.wifi-pushscan", qos: .utility)
    private let stateLock = NSLock()
    private var tcpFDs: [Int32] = []
    private var tcpSources: [DispatchSourceRead] = []
    private var udpFDs: [Int32] = []
    private var udpSources: [DispatchSourceRead] = []
    private var unicastUDPFDByIP: [String: Int32] = [:]
    private var ephemeralSendFDByIP: [String: Int32] = [:]
    private var boundPrivateIPs: Set<String> = []
    private var interfaceRefreshTimer: DispatchSourceTimer?
    private var activeTCPClients: Int = 0
    private var seenSeqTimestamps: [String: CFAbsoluteTime] = [:]
    private var lastPeerReplyTime: [String: CFAbsoluteTime] = [:]
    private var pendingBurstItems: [UUID: DispatchWorkItem] = [:]

    public init(
        clientName: String = NativePushScanListener.defaultClientName(),
        tcpPort: UInt16 = NativePushScanListener.defaultPort,
        udpPort: UInt16 = NativePushScanListener.defaultPort,
        enableMulticastUDP: Bool = true,
        allowedScannerIP: String? = nil,
        enableV3JobControl: Bool = true,
        allowedSubnetsOverride: [LocalPrivateSubnet]? = nil
    ) {
        self.clientName = Self.sanitizeClientName(clientName)
        self.tcpPort = tcpPort
        self.udpPort = udpPort
        self.enableMulticastUDP = enableMulticastUDP
        let cleanAllowed = allowedScannerIP.map(HybridDiscovery.sanitizeHost) ?? ""
        self.allowedScannerIP = cleanAllowed.isEmpty ? nil : cleanAllowed
        self.enableV3JobControl = enableV3JobControl
        self.allowedSubnetsOverride = allowedSubnetsOverride
    }

    deinit {
        stop()
    }

    private func currentAllowedSubnets() -> [LocalPrivateSubnet] {
        allowedSubnetsOverride ?? LocalPrivateSubnet.activePrivateSubnets()
    }

    // MARK: - Host Name & Local Route Helpers

    public static func defaultClientName() -> String {
        let raw = Host.current().localizedName ?? ProcessInfo.processInfo.hostName
        return sanitizeClientName(raw)
    }

    public static func sanitizeClientName(_ raw: String) -> String {
        var base = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if base.lowercased().hasSuffix(".local") {
            base = String(base.dropLast(6))
        }
        var out = ""
        var lastWasDash = false
        for scalar in base.unicodeScalars {
            let v = scalar.value
            let isAlnum = (v >= 0x30 && v <= 0x39) || (v >= 0x41 && v <= 0x5A) || (v >= 0x61 && v <= 0x7A)
            if isAlnum || v == 0x5F { // ASCII alphanumeric or '_'
                out.append(Character(scalar))
                lastWasDash = false
            } else if v == 0x2D || v == 0x20 { // '-' or space
                if !out.isEmpty && !lastWasDash {
                    out.append("-")
                    lastWasDash = true
                }
            }
            if out.count >= 15 { break }
        }
        out = out.trimmingCharacters(in: CharacterSet(charactersIn: "-_"))
        return out.isEmpty ? "DS785W-Mac" : String(out.prefix(15))
    }

    /// Resolves the local IPv4 address used by the kernel routing table to reach `remoteIP`
    /// without transmitting any packet on the wire.
    public static func localIPv4(forRemoteIP remoteIP: String, port: UInt16 = defaultPort) -> String? {
        let fd = Darwin.socket(AF_INET, SOCK_DGRAM, 0)
        guard fd >= 0 else { return nil }
        defer { Darwin.close(fd) }

        var remote = sockaddr_in()
        remote.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        remote.sin_family = sa_family_t(AF_INET)
        remote.sin_port = port.bigEndian
        guard inet_pton(AF_INET, remoteIP, &remote.sin_addr) == 1 else { return nil }

        let connectResult = withUnsafePointer(to: &remote) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                Darwin.connect(fd, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard connectResult == 0 else { return nil }

        var local = sockaddr_in()
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        let nameResult = withUnsafeMutablePointer(to: &local) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                Darwin.getsockname(fd, sa, &len)
            }
        }
        guard nameResult == 0 else { return nil }

        var buf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
        guard inet_ntop(AF_INET, &local.sin_addr, &buf, socklen_t(buf.count)) != nil else { return nil }
        return String(cString: buf)
    }

    // MARK: - Pure Protocol Parsing & Packet Builders (Unit-Testable)

    public static func parsePrinterAnnouncement(_ data: Data) -> PrinterAnnouncement? {
        let bytes = [UInt8](data)
        guard bytes.count >= 12,
              bytes[0] == 0x02, bytes[1] == 0x06,
              bytes[2] == 0x00, bytes[3] == 0x00 else {
            return nil
        }
        let seq = bytes[11]
        let latin1 = String(bytes: bytes, encoding: .isoLatin1) ?? ""
        let productName = extractProductName(from: latin1)
        let requestedTags = parseRequestedTags(bytes)
        return PrinterAnnouncement(seq: seq, productName: productName, requestedTags: requestedTags)
    }

    public static func isValidEpsonScannerAnnouncement(_ announcement: PrinterAnnouncement) -> Bool {
        if let p = announcement.productName, isSupportedEpsonProduct(p) {
            return true
        }
        if let tags = announcement.requestedTags, !tags.isEmpty {
            return true
        }
        return false
    }

    public static func isSupportedEpsonProduct(_ productName: String) -> Bool {
        let p = productName.uppercased().trimmingCharacters(in: .whitespacesAndNewlines)
        guard !p.isEmpty else { return false }
        let knownPIDs: Set<String> = ["PID 01A3", "PID 02C2", "PID 0169", "PID 016B"]
        if knownPIDs.contains(p) { return true }
        return p.contains("DS-") || p.contains("ES-") || p.contains("FF-")
            || p.contains("RR-") || p.contains("ES02C2") || p.contains("EPSON")
            || p.contains("785")
    }

    private static func extractProductName(from text: String) -> String? {
        if let regex = try? NSRegularExpression(pattern: #"PID\s+([0-9A-Fa-f]{4})"#, options: .caseInsensitive),
           let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
           let codeRange = Range(match.range(at: 1), in: text) {
            return "PID \(text[codeRange].uppercased())"
        }
        if let regex = try? NSRegularExpression(pattern: #"(?:DS|ES|FF|RR)-[0-9A-Za-z]+"#, options: .caseInsensitive),
           let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
           let r = Range(match.range(at: 0), in: text) {
            return String(text[r]).uppercased()
        }
        if text.localizedCaseInsensitiveContains("ES02C2") {
            return "ES02C2"
        }
        return nil
    }

    private static func parseRequestedTags(_ bytes: [UInt8]) -> [String]? {
        guard bytes.count >= 20 else { return nil }
        let svcLen = (Int(bytes[16]) << 24) | (Int(bytes[17]) << 16) | (Int(bytes[18]) << 8) | Int(bytes[19])
        guard svcLen >= 0 else { return nil }
        var offset = 20 + svcLen
        guard offset < bytes.count, bytes[offset] == 0x00 else { return nil }
        offset += 1

        let knownSet = Set(knownKeepaliveTags)
        guard let shapeRegex = try? NSRegularExpression(pattern: #"^[A-Za-z][A-Za-z0-9]*(?:,[A-Za-z][A-Za-z0-9]*)*$"#) else {
            return nil
        }

        while offset < bytes.count && bytes[offset] != 0x00 {
            let recLen = Int(bytes[offset])
            let start = offset + 1
            let end = start + recLen
            guard end < bytes.count, bytes[end] == 0x00 else { return nil }
            let text = String(bytes: bytes[start..<end], encoding: .isoLatin1) ?? ""
            if shapeRegex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil {
                let tags = text.split(separator: ",").map(String.init)
                if tags.contains(where: { knownSet.contains($0) }) {
                    return tags
                }
            }
            offset = end + 1
        }
        return nil
    }

    public static func isDSFamilyV3Product(_ productName: String?) -> Bool {
        guard let p = productName?.uppercased(), !p.isEmpty else { return false }
        let knownV3PIDs: Set<String> = ["PID 01A3", "PID 02C2", "PID 0169", "PID 016B"]
        if knownV3PIDs.contains(p) { return true }
        return p.contains("DS-") || p.contains("ES-") || p.contains("FF-") || p.contains("RR-") || p.contains("ES02C2")
    }

    public static func chooseKeepaliveTags(
        announcement: PrinterAnnouncement,
        forcedVersion: String? = nil
    ) -> (version: String, tags: [String]) {
        if let forced = forcedVersion {
            let isV3 = forced.hasPrefix("3")
            return (isV3 ? "3.0" : "2.0", isV3 ? knownKeepaliveTags : v2DefaultTags)
        }
        let pidIsV3 = isDSFamilyV3Product(announcement.productName)
        let knownSet = Set(knownKeepaliveTags)
        if let requested = announcement.requestedTags,
           !(pidIsV3 && !requested.contains("Ver")) {
            var seen = Set<String>()
            let filtered = requested.filter { knownSet.contains($0) && seen.insert($0).inserted }
            if !filtered.isEmpty {
                let version = filtered.contains("Ver") ? "3.0" : "2.0"
                return (version, filtered)
            }
        }
        if pidIsV3 {
            return ("3.0", knownKeepaliveTags)
        }
        return ("2.0", v2DefaultTags)
    }

    /// Builds the `02 07` NetScanMonitor UDP keepalive reply packet.
    public static func buildKeepalivePacket(
        clientName: String,
        ipAddress: String,
        eventPort: UInt16 = defaultPort,
        destID: UInt8 = 0x02,
        language: String = "en",
        seq: UInt8,
        tags: [String],
        group: Int = 0
    ) -> Data {
        let values: [String: String] = [
            "Ver": "3.0",
            "ClientName": sanitizeClientName(clientName),
            "IPAddress": ipAddress,
            "EventPort": "\(eventPort)",
            "Group": "\(group)"
        ]
        var seen = Set<String>()
        var fields: [String] = []
        for tag in tags where seen.insert(tag).inserted {
            if let v = values[tag] {
                fields.append("(\(tag)=\(v))")
            }
        }
        let kvString = fields.joined(separator: ",")
        var stringBytes = Data(kvString.utf8)
        let strLenWithoutNul = UInt32(stringBytes.count)
        stringBytes.append(0x00)

        let headerLen = 20
        let totalLen = headerLen + stringBytes.count
        var packet = Data(repeating: 0, count: headerLen)
        packet[0] = 0x02
        packet[1] = 0x07
        packet[4] = UInt8(clamping: totalLen)
        packet[11] = seq
        packet[13] = destID

        let langBytes = Array(language.utf8.prefix(2))
        packet[14] = langBytes.count > 0 ? langBytes[0] : 0x65 // 'e'
        packet[15] = langBytes.count > 1 ? langBytes[1] : 0x6E // 'n'

        packet[16] = UInt8((strLenWithoutNul >> 24) & 0xFF)
        packet[17] = UInt8((strLenWithoutNul >> 16) & 0xFF)
        packet[18] = UInt8((strLenWithoutNul >> 8) & 0xFF)
        packet[19] = UInt8(strLenWithoutNul & 0xFF)

        packet.append(stringBytes)
        return packet
    }

    /// Returns `true` if the partial or complete HTTP buffer violates method, header size, or Content-Length bounds
    /// and should be aborted immediately without waiting for more bytes.
    public static func shouldAbortHTTPRead(
        _ rawData: Data,
        maxHeaderBytes: Int = maxHTTPHeaderBytes,
        maxBodyBytes: Int = maxHTTPBodyBytes
    ) -> Bool {
        let sep = Data([0x0D, 0x0A, 0x0D, 0x0A])
        guard let sepRange = rawData.range(of: sep) else {
            return rawData.count > maxHeaderBytes
        }
        let headerData = rawData[rawData.startIndex..<sepRange.lowerBound]
        if headerData.count > maxHeaderBytes { return true }
        let headers = String(decoding: headerData, as: UTF8.self)
        if !headers.uppercased().hasPrefix("POST ") { return true }
        if let lenStr = firstRegexCapture(#"Content-Length[ \t]*:[ \t]*(\S+)"#, in: headers, caseInsensitive: true) {
            guard let len = Int(lenStr), len >= 0, len <= maxBodyBytes else {
                return true
            }
        }
        return false
    }

    /// Parses a complete raw Epson HTTP/1.0 SOAP request (`Header : value` spacing tolerated).
    /// Returns `nil` until both `\r\n\r\n` and all `Content-Length` body bytes have arrived, or if malformed/oversized.
    public static func parsePushScanHTTPRequest(_ rawData: Data) -> ParsedPushScanHTTPRequest? {
        guard !shouldAbortHTTPRead(rawData) else { return nil }
        let sep = Data([0x0D, 0x0A, 0x0D, 0x0A])
        guard let sepRange = rawData.range(of: sep) else { return nil }

        let headerData = rawData[rawData.startIndex..<sepRange.lowerBound]
        let headers = String(decoding: headerData, as: UTF8.self)
        guard headers.uppercased().hasPrefix("POST ") else { return nil }

        let contentLength = firstRegexCapture(#"Content-Length[ \t]*:[ \t]*(\d+)"#, in: headers, caseInsensitive: true)
            .flatMap(Int.init) ?? 0
        guard contentLength >= 0 && contentLength <= maxHTTPBodyBytes else { return nil }

        let bodyStart = sepRange.upperBound
        guard rawData.count - bodyStart >= contentLength else { return nil }

        let bodyEnd = bodyStart + contentLength
        let body = String(decoding: rawData[bodyStart..<bodyEnd], as: UTF8.self)

        let rawXuid = firstRegexCapture(#"x-uid[ \t]*:[ \t]*([^\r\n]+)"#, in: headers, caseInsensitive: true) ?? "1"
        let rawProto = firstRegexCapture(#"x-protocol-version[ \t]*:[ \t]*([^\r\n]+)"#, in: headers, caseInsensitive: true) ?? "2.00"
        let xuid = sanitizeHeaderToken(rawXuid, fallback: "1", maxLength: 32)
        let protocolVersion = sanitizeProtocolVersion(rawProto)

        let kind: PushScanHTTPRequestKind = {
            if body.range(of: #"<(?:\w+:)?JobList(?:\s|>)"#, options: .regularExpression) != nil { return .jobList }
            if body.range(of: #"<(?:\w+:)?PushScan(?:\s|>)"#, options: .regularExpression) != nil { return .pushScan }
            if body.range(of: #"<(?:\w+:)?ScanEnd(?:\s|>)"#, options: .regularExpression) != nil { return .scanEnd }
            return .unknown
        }()

        let pushScanID = extractXMLTag("PushScanIDIn", from: body)
        let jobNumStr = extractXMLTag("JobNumberIn", from: body)
        let jobNumber = jobNumStr.flatMap { Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
        let rawProduct = extractXMLTag("ProductNameIn", from: body)
        let productName = rawProduct.flatMap { extractProductName(from: $0) ?? $0 }
        let ipAddress = extractXMLTag("IPAddressIn", from: body)
        let capabilities = extractAllXMLTags("CapabilityIn", from: body)

        var duplexOverride: Bool? = nil
        var action = "job"
        if let id = pushScanID, !id.isEmpty {
            let chars = Array(id)
            if chars[0] == "0" { duplexOverride = false }
            else if chars[0] == "1" { duplexOverride = true }
            if chars.count >= 2 {
                switch chars[1] {
                case "1": action = "jpg"
                case "2": action = "pdf"
                case "4": action = "preview"
                default: action = "unknown"
                }
            }
        }

        return ParsedPushScanHTTPRequest(
            kind: kind,
            xuid: xuid,
            protocolVersion: protocolVersion,
            pushScanID: pushScanID,
            jobNumber: jobNumber,
            productName: productName,
            ipAddress: ipAddress,
            capabilities: capabilities,
            duplexOverride: duplexOverride,
            action: action
        )
    }

    public static func sanitizeHeaderToken(_ raw: String, fallback: String, maxLength: Int) -> String {
        let trimmedLead = raw.drop(while: { $0 == " " || $0 == "\t" })
        let firstToken = trimmedLead.prefix(while: { $0 != "\r" && $0 != "\n" && !$0.isWhitespace })
        var out = ""
        for scalar in firstToken.unicodeScalars {
            let v = scalar.value
            let ok = (v >= 0x30 && v <= 0x39)
                || (v >= 0x41 && v <= 0x5A)
                || (v >= 0x61 && v <= 0x7A)
                || v == 0x2D || v == 0x2E || v == 0x5F
            if ok {
                out.append(Character(scalar))
                if out.count >= maxLength { break }
            }
        }
        return out.isEmpty ? fallback : out
    }

    public static func sanitizeProtocolVersion(_ raw: String) -> String {
        let trimmedLead = raw.drop(while: { $0 == " " || $0 == "\t" })
        let firstToken = trimmedLead.prefix(while: { $0 != "\r" && $0 != "\n" && !$0.isWhitespace })
        var out = ""
        for scalar in firstToken.unicodeScalars {
            let v = scalar.value
            if (v >= 0x30 && v <= 0x39) || v == 0x2E {
                out.append(Character(scalar))
                if out.count >= 8 { break }
            }
        }
        return out.isEmpty ? "2.00" : out
    }

    public static func sanitizeCapabilityToken(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 32 else { return nil }
        for scalar in trimmed.unicodeScalars {
            let v = scalar.value
            let ok = (v >= 0x30 && v <= 0x39)
                || (v >= 0x41 && v <= 0x5A)
                || (v >= 0x61 && v <= 0x7A)
                || v == 0x2D || v == 0x2E || v == 0x5F
            if !ok { return nil }
        }
        return trimmed
    }

    public static func buildPushScanHTTPResponse(
        xuid: String,
        status: String = "OK",
        protocolVersion: String = "2.00",
        capabilities: [String] = []
    ) -> Data {
        let safeXuid = sanitizeHeaderToken(xuid, fallback: "1", maxLength: 32)
        let safeVersion = sanitizeProtocolVersion(protocolVersion)
        let safeStatus = (status == "ERROR") ? "ERROR" : "OK"
        let safeCaps = capabilities.compactMap(sanitizeCapabilityToken).prefix(8)
        let capLines = safeCaps.map { "      <CapabilityOut>\($0)</CapabilityOut>\r\n" }.joined()
        let body =
            "<?xml version=\"1.0\" ?>\r\n" +
            "<s:Envelope xmlns:s=\"http://www.w3.org/2003/05/soap-envelope\">\r\n" +
            "  <s:Body>\r\n" +
            "    <p:PushScanResponse xmlns:p=\"\(xmlNamespace)\">\r\n" +
            "      <StatusOut>\(safeStatus)</StatusOut>\r\n" +
            capLines +
            "    </p:PushScanResponse>\r\n" +
            "  </s:Body>\r\n" +
            "</s:Envelope>\r\n"
        let bodyBytes = Data(body.utf8)
        let headers =
            "HTTP/1.0 200 OK\r\n" +
            "Server : Epson Net Scan Monitor/2.0\r\n" +
            "Content-Type : application/octet-stream\r\n" +
            "Content-Length : \(bodyBytes.count)\r\n" +
            "x-protocol-name : Epson Network Service Protocol\r\n" +
            "x-protocol-version : \(safeVersion)\r\n" +
            "x-uid : \(safeXuid)\r\n" +
            "x-status : 0001\r\n" +
            "\r\n"
        var out = Data(headers.utf8)
        out.append(bodyBytes)
        return out
    }

    // MARK: - NetScanMonitor v3 Job Control (`JOBW` / `JOBR` over IS `0x2300` on TCP 1865)

    /// Executes a NetScanMonitor v3 `JOBW` (on `JobList`) or `JOBR` (on `PushScan` without `PushScanIDIn`)
    /// transaction against the scanner's plain-TCP port 1865. Peeks for the unsolicited `"IS"` greeting
    /// BEFORE transmitting a single byte so non-Epson endpoints never receive unsolicited traffic.
    @discardableResult
    public static func runV3JobControl(
        host: String,
        port: UInt16 = DS785WConstants.esciNetworkPort,
        isJobList: Bool,
        timeoutSeconds: Double = 1.5
    ) -> Data? {
        guard let hostAddr = LocalPrivateSubnet.parseIPv4HostOrder(host),
              LocalPrivateSubnet.isPrivateOrLinkLocalIPv4(hostAddr) else {
            return nil
        }

        let fd = connectTCPWithTimeout(host: host, port: port, timeoutSeconds: timeoutSeconds)
        guard fd >= 0 else { return nil }

        // Require the remote scanner to proactively send Epson's "IS" (0x49 0x53) greeting before we transmit any byte.
        guard peekISMagic(fd: fd, waitMs: 350) else {
            Darwin.close(fd)
            return nil
        }

        var rUnmanaged: Unmanaged<CFReadStream>?
        var wUnmanaged: Unmanaged<CFWriteStream>?
        CFStreamCreatePairWithSocket(kCFAllocatorDefault, fd, &rUnmanaged, &wUnmanaged)
        guard let rStream = rUnmanaged?.takeRetainedValue(),
              let wStream = wUnmanaged?.takeRetainedValue() else {
            Darwin.close(fd)
            return nil
        }

        let closeKey = CFStreamPropertyKey(rawValue: kCFStreamPropertyShouldCloseNativeSocket)
        CFReadStreamSetProperty(rStream, closeKey, kCFBooleanTrue)
        CFWriteStreamSetProperty(wStream, closeKey, kCFBooleanTrue)

        guard CFReadStreamOpen(rStream), CFWriteStreamOpen(wStream) else {
            CFReadStreamClose(rStream)
            CFWriteStreamClose(wStream)
            return nil
        }

        var locked = false
        defer {
            if locked {
                _ = writeISFrame(to: wStream, type: 0x2101, payload: Data())
            }
            CFReadStreamClose(rStream)
            CFWriteStreamClose(wStream)
        }

        // 1. Welcome (0x8000)
        guard let welcome = readISFrame(from: rStream), welcome.type == 0x8000 else { return nil }

        // 2. Lock (0x2100) with 30s timeout TLV
        let lockPayload = Data([0x01, 0xA0, 0x04, 0x00, 0x00, 0x00, 0x1E])
        guard writeISFrame(to: wStream, type: 0x2100, payload: lockPayload) else { return nil }
        guard let lockAck = readISFrame(from: rStream), lockAck.type == 0xA100, lockAck.payload.first == 0x06 else { return nil }
        locked = true

        // 3. Job packet (0x2300)
        let cmdBytes = isJobList ? jobWriteDummyPayload : Data("JOBR".utf8)
        let expectedReplyLen: UInt32 = isJobList ? 0 : 8
        var jobPayload = Data(capacity: 8 + cmdBytes.count)
        appendBE32(UInt32(cmdBytes.count), to: &jobPayload)
        appendBE32(expectedReplyLen, to: &jobPayload)
        jobPayload.append(cmdBytes)

        guard writeISFrame(to: wStream, type: 0x2300, payload: jobPayload) else { return nil }
        guard let jobReply = readISFrame(from: rStream), jobReply.type == 0xA300 else { return nil }

        // 4. Unlock (0x2101)
        _ = writeISFrame(to: wStream, type: 0x2101, payload: Data())
        _ = readISFrame(from: rStream)
        locked = false

        return jobReply.payload
    }

    // MARK: - Lifecycle (Start / Stop / Private-Interface Refresh)

    public func start() throws {
        let alreadyRunning = stateLock.withLock { _isRunning }
        guard !alreadyRunning else { return }

        let subnets = currentAllowedSubnets()
        try bindPrivateSockets(subnets: subnets)

        stateLock.withLock {
            _isRunning = true
        }

        if allowedSubnetsOverride == nil {
            startInterfaceRefreshTimer()
        }

        if subnets.isEmpty {
            onLog?("Wi-Fi Push Scan 대기: 활성 사설 네트워크 없음 (공인 인터페이스 바인딩 차단됨)")
        } else {
            let ipList = subnets.map(\.ipString).joined(separator: ", ")
            onLog?("Wi-Fi Push Scan 사설망 전용 수신 대기 중 (이름: '\(clientName)', 바인딩: [\(ipList)]:\(boundTCPPort))")
        }
    }

    public func stop() {
        stateLock.lock()
        let wasRunning = _isRunning || !tcpFDs.isEmpty || !udpFDs.isEmpty || !ephemeralSendFDByIP.isEmpty
        _isRunning = false
        let timer = interfaceRefreshTimer
        interfaceRefreshTimer = nil
        let bursts = Array(pendingBurstItems.values)
        pendingBurstItems.removeAll()
        seenSeqTimestamps.removeAll()
        lastPeerReplyTime.removeAll()
        stateLock.unlock()

        timer?.cancel()
        for item in bursts { item.cancel() }
        teardownSockets()

        if wasRunning {
            onLog?("Wi-Fi Push Scan 수신 중지됨")
        }
    }

    private func teardownSockets() {
        stateLock.lock()
        let tSrcs = tcpSources
        tcpSources.removeAll()
        let uSrcs = udpSources
        udpSources.removeAll()
        let tFDs = tcpFDs
        tcpFDs.removeAll()
        let uFDs = udpFDs
        udpFDs.removeAll()
        unicastUDPFDByIP.removeAll()
        let eFDs = Array(ephemeralSendFDByIP.values)
        ephemeralSendFDByIP.removeAll()
        boundPrivateIPs.removeAll()
        _boundTCPPort = 0
        stateLock.unlock()

        for s in tSrcs { s.cancel() }
        for s in uSrcs { s.cancel() }
        if tSrcs.isEmpty {
            for fd in tFDs where fd >= 0 { Darwin.close(fd) }
        }
        if uSrcs.isEmpty {
            for fd in uFDs where fd >= 0 { Darwin.close(fd) }
        }
        for fd in eFDs where fd >= 0 { Darwin.close(fd) }
    }

    private func startInterfaceRefreshTimer() {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 10.0, repeating: 10.0)
        timer.setEventHandler { [weak self] in
            self?.refreshPrivateInterfaceBindingsIfNeeded()
        }
        stateLock.lock()
        let prev = interfaceRefreshTimer
        interfaceRefreshTimer = timer
        stateLock.unlock()
        prev?.cancel()
        timer.resume()
    }

    private func refreshPrivateInterfaceBindingsIfNeeded() {
        stateLock.lock()
        let running = _isRunning
        let previousIPs = boundPrivateIPs
        stateLock.unlock()
        guard running else { return }

        let subnets = LocalPrivateSubnet.activePrivateSubnets()
        let currentIPs = Set(subnets.map(\.ipString))
        guard currentIPs != previousIPs else { return }

        teardownSockets()
        do {
            try bindPrivateSockets(subnets: subnets)
            if subnets.isEmpty {
                onLog?("Wi-Fi Push Scan: 활성 사설 인터페이스 없음 — 소켓 해제됨")
            } else {
                let ipList = subnets.map(\.ipString).joined(separator: ", ")
                onLog?("Wi-Fi Push Scan 사설 인터페이스 변경 반영 -> [\(ipList)]:\(boundTCPPort)")
            }
        } catch {
            onLog?("Wi-Fi Push Scan 인터페이스 재바인딩 경고: \(error.localizedDescription)")
        }
    }

    /// Binds TCP and UDP listeners strictly to private/link-local interface IPv4 addresses and multicast `239.255.255.253`.
    /// Public WAN interfaces are never bound and never receive multicast memberships.
    private func bindPrivateSockets(subnets: [LocalPrivateSubnet]) throws {
        guard !subnets.isEmpty else {
            stateLock.lock()
            boundPrivateIPs = []
            _boundTCPPort = 0
            stateLock.unlock()
            return
        }

        var newTCPFDs: [Int32] = []
        var newTCPSources: [DispatchSourceRead] = []
        var firstTCPPort: UInt16 = 0
        var lastTCPErr: Int32 = 0

        for subnet in subnets {
            let fd = Darwin.socket(AF_INET, SOCK_STREAM, IPPROTO_TCP)
            guard fd >= 0 else {
                lastTCPErr = errno
                continue
            }
            var one: Int32 = 1
            setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &one, socklen_t(MemoryLayout<Int32>.size))
            setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))

            var addr = sockaddr_in()
            addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            addr.sin_family = sa_family_t(AF_INET)
            addr.sin_port = tcpPort.bigEndian
            addr.sin_addr = in_addr(s_addr: subnet.address.bigEndian)

            let bindRC = withUnsafePointer(to: &addr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                    Darwin.bind(fd, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
            guard bindRC == 0, Darwin.listen(fd, 4) == 0 else {
                lastTCPErr = errno
                Darwin.close(fd)
                continue
            }

            if firstTCPPort == 0 {
                var boundAddr = sockaddr_in()
                var boundLen = socklen_t(MemoryLayout<sockaddr_in>.size)
                _ = withUnsafeMutablePointer(to: &boundAddr) { ptr in
                    ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                        Darwin.getsockname(fd, sa, &boundLen)
                    }
                }
                firstTCPPort = UInt16(bigEndian: boundAddr.sin_port)
            }

            let flags = fcntl(fd, F_GETFL, 0)
            _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)

            let src = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
            src.setEventHandler { [weak self] in
                self?.acceptIncomingTCP(listenFD: fd)
            }
            src.setCancelHandler {
                Darwin.close(fd)
            }
            newTCPFDs.append(fd)
            newTCPSources.append(src)
        }

        guard !newTCPFDs.isEmpty else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(lastTCPErr != 0 ? lastTCPErr : EADDRNOTAVAIL))
        }

        var newUDPFDs: [Int32] = []
        var newUDPSources: [DispatchSourceRead] = []
        var newUnicastMap: [String: Int32] = [:]
        var newEphemeralMap: [String: Int32] = [:]

        if enableMulticastUDP {
            // 1. Multicast UDP socket bound strictly to 239.255.255.253:udpPort (no INADDR_ANY, no SO_REUSEPORT)
            let mFD = Darwin.socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
            if mFD >= 0 {
                var one: Int32 = 1
                setsockopt(mFD, SOL_SOCKET, SO_REUSEADDR, &one, socklen_t(MemoryLayout<Int32>.size))

                var mcastAddr = in_addr()
                inet_pton(AF_INET, Self.multicastAddress, &mcastAddr)

                var mBind = sockaddr_in()
                mBind.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
                mBind.sin_family = sa_family_t(AF_INET)
                mBind.sin_port = udpPort.bigEndian
                mBind.sin_addr = mcastAddr

                let mRC = withUnsafePointer(to: &mBind) { ptr in
                    ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                        Darwin.bind(mFD, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
                    }
                }
                if mRC == 0 {
                    var joinedCount = 0
                    for subnet in subnets {
                        var mreq = ip_mreq(imr_multiaddr: mcastAddr, imr_interface: in_addr(s_addr: subnet.address.bigEndian))
                        if setsockopt(mFD, IPPROTO_IP, IP_ADD_MEMBERSHIP, &mreq, socklen_t(MemoryLayout<ip_mreq>.size)) == 0 {
                            joinedCount += 1
                        }
                    }
                    if joinedCount > 0 {
                        let fl = fcntl(mFD, F_GETFL, 0)
                        _ = fcntl(mFD, F_SETFL, fl | O_NONBLOCK)
                        let src = DispatchSource.makeReadSource(fileDescriptor: mFD, queue: queue)
                        src.setEventHandler { [weak self] in
                            self?.drainIncomingUDP(fd: mFD)
                        }
                        src.setCancelHandler {
                            Darwin.close(mFD)
                        }
                        newUDPFDs.append(mFD)
                        newUDPSources.append(src)
                    } else {
                        Darwin.close(mFD)
                    }
                } else {
                    onLog?("Wi-Fi Push Scan UDP 멀티캐스트(239.255.255.253:\(udpPort)) 바인딩 경고: errno=\(errno)")
                    Darwin.close(mFD)
                }
            }

            // 2. Per-private-interface unicast UDP socket (:udpPort) + pinned ephemeral v3 reply socket (:0)
            for subnet in subnets {
                let uFD = Darwin.socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
                if uFD >= 0 {
                    var one: Int32 = 1
                    setsockopt(uFD, SOL_SOCKET, SO_REUSEADDR, &one, socklen_t(MemoryLayout<Int32>.size))
                    var uAddr = sockaddr_in()
                    uAddr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
                    uAddr.sin_family = sa_family_t(AF_INET)
                    uAddr.sin_port = udpPort.bigEndian
                    uAddr.sin_addr = in_addr(s_addr: subnet.address.bigEndian)
                    let uRC = withUnsafePointer(to: &uAddr) { ptr in
                        ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                            Darwin.bind(uFD, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
                        }
                    }
                    if uRC == 0 {
                        let fl = fcntl(uFD, F_GETFL, 0)
                        _ = fcntl(uFD, F_SETFL, fl | O_NONBLOCK)
                        let src = DispatchSource.makeReadSource(fileDescriptor: uFD, queue: queue)
                        src.setEventHandler { [weak self] in
                            self?.drainIncomingUDP(fd: uFD)
                        }
                        src.setCancelHandler {
                            Darwin.close(uFD)
                        }
                        newUDPFDs.append(uFD)
                        newUDPSources.append(src)
                        newUnicastMap[subnet.ipString] = uFD
                    } else {
                        Darwin.close(uFD)
                    }
                }

                let eFD = Darwin.socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
                if eFD >= 0 {
                    var eAddr = sockaddr_in()
                    eAddr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
                    eAddr.sin_family = sa_family_t(AF_INET)
                    eAddr.sin_port = 0
                    eAddr.sin_addr = in_addr(s_addr: subnet.address.bigEndian)
                    let eRC = withUnsafePointer(to: &eAddr) { ptr in
                        ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                            Darwin.bind(eFD, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
                        }
                    }
                    if eRC == 0 {
                        newEphemeralMap[subnet.ipString] = eFD
                    } else {
                        Darwin.close(eFD)
                    }
                }
            }
        }

        stateLock.lock()
        self.tcpFDs = newTCPFDs
        self.tcpSources = newTCPSources
        self.udpFDs = newUDPFDs
        self.udpSources = newUDPSources
        self.unicastUDPFDByIP = newUnicastMap
        self.ephemeralSendFDByIP = newEphemeralMap
        self.boundPrivateIPs = Set(subnets.map(\.ipString))
        self._boundTCPPort = firstTCPPort
        stateLock.unlock()

        for s in newTCPSources { s.resume() }
        for s in newUDPSources { s.resume() }
    }

    // MARK: - UDP Multicast Responder (`239.255.255.253:2968`)

    private func drainIncomingUDP(fd: Int32) {
        var buf = [UInt8](repeating: 0, count: 2048)
        while true {
            var sender = sockaddr_in()
            var senderLen = socklen_t(MemoryLayout<sockaddr_in>.size)
            let n = withUnsafeMutablePointer(to: &sender) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                    Darwin.recvfrom(fd, &buf, buf.count, 0, sa, &senderLen)
                }
            }
            if n <= 0 { break }
            let packet = Data(buf[0..<n])
            var ipBuf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
            guard inet_ntop(AF_INET, &sender.sin_addr, &ipBuf, socklen_t(ipBuf.count)) != nil else { continue }
            let sourceIP = String(cString: ipBuf)
            _ = handleUDPDatagram(packet, from: sourceIP)
        }
    }

    /// Test hook allowing unit tests to exercise UDP subnet filtering, Epson validation, and per-peer cooldowns.
    @discardableResult
    public func processUDPDatagramForTesting(_ data: Data, from sourceIP: String) -> Bool {
        handleUDPDatagram(data, from: sourceIP)
    }

    @discardableResult
    private func handleUDPDatagram(_ data: Data, from sourceIP: String) -> Bool {
        let subnets = currentAllowedSubnets()
        guard LocalPrivateSubnet.isAuthorizedPeerIP(sourceIP, allowedScannerIP: allowedScannerIP, subnets: subnets) else {
            return false
        }
        guard let announcement = Self.parsePrinterAnnouncement(data),
              Self.isValidEpsonScannerAnnouncement(announcement) else {
            return false
        }

        let now = CFAbsoluteTimeGetCurrent()
        let dedupKey = "\(sourceIP):\(announcement.seq)"

        stateLock.lock()
        seenSeqTimestamps = seenSeqTimestamps.filter { now - $0.value < 30.0 }
        lastPeerReplyTime = lastPeerReplyTime.filter { now - $0.value < 60.0 }

        if let prev = seenSeqTimestamps[dedupKey], now - prev < 30.0 {
            stateLock.unlock()
            return false
        }
        if let lastPeer = lastPeerReplyTime[sourceIP], now - lastPeer < Self.udpPeerCooldownSeconds {
            stateLock.unlock()
            return false
        }
        if seenSeqTimestamps.count >= 128 || (lastPeerReplyTime[sourceIP] == nil && lastPeerReplyTime.count >= 32) {
            stateLock.unlock()
            return false
        }

        seenSeqTimestamps[dedupKey] = now
        lastPeerReplyTime[sourceIP] = now
        let activeTCPPort = _boundTCPPort > 0 ? _boundTCPPort : tcpPort
        stateLock.unlock()

        onScannerAnnounced?(sourceIP, announcement.productName)

        let localIP: String? = {
            if let peerAddr = LocalPrivateSubnet.parseIPv4HostOrder(sourceIP),
               let matchingSubnet = subnets.first(where: { $0.contains(peerAddr) }) {
                return matchingSubnet.ipString
            }
            if let routed = Self.localIPv4(forRemoteIP: sourceIP, port: udpPort),
               let routedAddr = LocalPrivateSubnet.parseIPv4HostOrder(routed),
               LocalPrivateSubnet.isPrivateOrLinkLocalIPv4(routedAddr) {
                return routed
            }
            return nil
        }()
        guard let localIP else {
            stateLock.lock()
            seenSeqTimestamps.removeValue(forKey: dedupKey)
            stateLock.unlock()
            return false
        }

        let chosen = Self.chooseKeepaliveTags(announcement: announcement)
        let replyPacket = Self.buildKeepalivePacket(
            clientName: clientName,
            ipAddress: localIP,
            eventPort: activeTCPPort,
            destID: 0x02,
            language: "en",
            seq: announcement.seq,
            tags: chosen.tags
        )

        onLog?("Wi-Fi 스캐너 탐색 응답 -> \(sourceIP) (v\(chosen.version), 이름 '\(clientName)', seq=0x\(String(format: "%02X", announcement.seq)))")

        let useEphemeral = chosen.version.hasPrefix("3")
        for idx in 0..<2 {
            let token = UUID()
            let item = DispatchWorkItem { [weak self] in
                guard let self else { return }
                defer {
                    self.stateLock.lock()
                    self.pendingBurstItems.removeValue(forKey: token)
                    self.stateLock.unlock()
                }
                self.stateLock.lock()
                guard self._isRunning else {
                    self.stateLock.unlock()
                    return
                }
                let sock: Int32 = {
                    if useEphemeral, let efd = self.ephemeralSendFDByIP[localIP], efd >= 0 {
                        return efd
                    }
                    if let ufd = self.unicastUDPFDByIP[localIP], ufd >= 0 {
                        return ufd
                    }
                    return -1
                }()
                self.stateLock.unlock()
                guard sock >= 0 else { return }

                var dest = sockaddr_in()
                dest.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
                dest.sin_family = sa_family_t(AF_INET)
                dest.sin_port = self.udpPort.bigEndian
                guard inet_pton(AF_INET, sourceIP, &dest.sin_addr) == 1 else { return }

                replyPacket.withUnsafeBytes { raw in
                    guard let base = raw.baseAddress else { return }
                    withUnsafePointer(to: &dest) { ptr in
                        ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                            _ = Darwin.sendto(sock, base, replyPacket.count, 0, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
                        }
                    }
                }
            }
            stateLock.lock()
            pendingBurstItems[token] = item
            stateLock.unlock()
            queue.asyncAfter(deadline: .now() + Double(idx) * 0.4, execute: item)
        }
        return true
    }

    // MARK: - Raw TCP `/PushScan` Server (Port 2968)

    private func acceptIncomingTCP(listenFD: Int32) {
        let subnets = currentAllowedSubnets()
        while true {
            var peer = sockaddr_in()
            var peerLen = socklen_t(MemoryLayout<sockaddr_in>.size)
            let clientFD = withUnsafeMutablePointer(to: &peer) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                    Darwin.accept(listenFD, sa, &peerLen)
                }
            }
            if clientFD < 0 { break }

            var ipBuf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
            let peerIP: String = inet_ntop(AF_INET, &peer.sin_addr, &ipBuf, socklen_t(ipBuf.count)) != nil
                ? String(cString: ipBuf)
                : ""

            guard LocalPrivateSubnet.isAuthorizedPeerIP(peerIP, allowedScannerIP: allowedScannerIP, subnets: subnets) else {
                Darwin.close(clientFD)
                continue
            }

            stateLock.lock()
            guard activeTCPClients < Self.maxConcurrentTCPClients else {
                stateLock.unlock()
                Darwin.close(clientFD)
                continue
            }
            activeTCPClients += 1
            stateLock.unlock()

            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                guard let self else {
                    Darwin.close(clientFD)
                    return
                }
                defer {
                    self.stateLock.lock()
                    self.activeTCPClients = max(0, self.activeTCPClients - 1)
                    self.stateLock.unlock()
                }
                self.handleTCPClient(fd: clientFD, peerIP: peerIP)
            }
        }
    }

    /// Test hook allowing unit tests to exercise the exact TCP HTTP/SOAP handler over an `AF_UNIX` `socketpair`
    /// without requiring `AF_INET` loopback socket permissions inside sandboxed environments.
    public func processAcceptedConnectionForTesting(fd: Int32, peerIP: String) {
        stateLock.lock()
        guard activeTCPClients < Self.maxConcurrentTCPClients else {
            stateLock.unlock()
            Darwin.close(fd)
            return
        }
        activeTCPClients += 1
        stateLock.unlock()
        defer {
            stateLock.lock()
            activeTCPClients = max(0, activeTCPClients - 1)
            stateLock.unlock()
        }
        handleTCPClient(fd: fd, peerIP: peerIP)
    }

    private func handleTCPClient(fd: Int32, peerIP: String) {
        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        var tv = timeval(tv_sec: 3, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

        defer {
            Darwin.shutdown(fd, SHUT_WR)
            Darwin.close(fd)
        }

        guard LocalPrivateSubnet.isAuthorizedPeerIP(
            peerIP,
            allowedScannerIP: allowedScannerIP,
            subnets: currentAllowedSubnets()
        ) else {
            return
        }

        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 2048)
        var parsed: ParsedPushScanHTTPRequest?

        while buffer.count < Self.maxHTTPRequestBytes {
            let n = Darwin.recv(fd, &chunk, chunk.count, 0)
            if n <= 0 { break }
            buffer.append(contentsOf: chunk[0..<n])
            if Self.shouldAbortHTTPRead(buffer) {
                return
            }
            if let req = Self.parsePushScanHTTPRequest(buffer) {
                parsed = req
                break
            }
        }

        guard let req = parsed else { return }
        if let product = req.productName, !Self.isSupportedEpsonProduct(product) {
            return
        }

        let isV3 = req.protocolVersion.hasPrefix("3") || Self.isDSFamilyV3Product(req.productName)
        var status = "OK"
        var resolvedJobNumber = req.jobNumber

        switch req.kind {
        case .jobList:
            if enableV3JobControl && isV3 && !peerIP.isEmpty {
                if Self.runV3JobControl(host: peerIP, isJobList: true) == nil {
                    onLog?("Wi-Fi Push Scan JobList JOBW 응답 없음 (\(peerIP)) — OK 응답 계속 진행")
                }
            }
            let resp = Self.buildPushScanHTTPResponse(
                xuid: req.xuid,
                status: "OK",
                protocolVersion: req.protocolVersion,
                capabilities: req.capabilities
            )
            Self.writeAll(fd: fd, data: resp)
            return

        case .scanEnd, .unknown:
            let resp = Self.buildPushScanHTTPResponse(
                xuid: req.xuid,
                status: "OK",
                protocolVersion: req.protocolVersion
            )
            Self.writeAll(fd: fd, data: resp)
            return

        case .pushScan:
            if isScannerBusy?() == true {
                status = "ERROR"
            } else if enableV3JobControl && isV3 && req.pushScanID == nil && !peerIP.isEmpty {
                if let jobBytes = Self.runV3JobControl(host: peerIP, isJobList: false),
                   resolvedJobNumber == nil,
                   let firstByte = jobBytes.first, firstByte > 0 {
                    resolvedJobNumber = Int(firstByte)
                }
            }

            let resp = Self.buildPushScanHTTPResponse(
                xuid: req.xuid,
                status: status,
                protocolVersion: req.protocolVersion
            )
            let wrote = Self.writeAll(fd: fd, data: resp)
            guard wrote && status == "OK" else { return }

            let trigger = WiFiPushScanTrigger(
                peerIP: peerIP,
                productName: req.productName,
                pushScanID: req.pushScanID,
                jobNumber: resolvedJobNumber,
                duplexOverride: req.duplexOverride,
                action: req.action
            )
            onPushScanTriggered?(trigger)
        }
    }

    // MARK: - Low-Level Socket / ISPacket / XML Helpers

    private static func peekISMagic(fd: Int32, waitMs: Int32) -> Bool {
        var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        let rc = poll(&pfd, 1, waitMs)
        guard rc > 0, (pfd.revents & Int16(POLLIN)) != 0 else { return false }
        var peek = [UInt8](repeating: 0, count: 2)
        let n = Darwin.recv(fd, &peek, 2, MSG_PEEK)
        return n >= 2 && peek[0] == 0x49 && peek[1] == 0x53
    }

    @discardableResult
    private static func writeAll(fd: Int32, data: Data) -> Bool {
        return data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return false }
            var sent = 0
            while sent < data.count {
                let n = Darwin.send(fd, base + sent, data.count - sent, 0)
                if n <= 0 { return false }
                sent += n
            }
            return true
        }
    }

    private static func connectTCPWithTimeout(host: String, port: UInt16, timeoutSeconds: Double) -> Int32 {
        var hints = addrinfo(
            ai_flags: 0,
            ai_family: AF_INET,
            ai_socktype: SOCK_STREAM,
            ai_protocol: IPPROTO_TCP,
            ai_addrlen: 0,
            ai_canonname: nil,
            ai_addr: nil,
            ai_next: nil
        )
        var res: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, String(port), &hints, &res) == 0, let first = res else { return -1 }
        defer { freeaddrinfo(res) }

        let timeoutMs = Int32(max(200, Int((timeoutSeconds * 1000.0).rounded())))
        var cur: UnsafeMutablePointer<addrinfo>? = first
        while let ai = cur {
            let fd = Darwin.socket(ai.pointee.ai_family, ai.pointee.ai_socktype, ai.pointee.ai_protocol)
            if fd >= 0 {
                var one: Int32 = 1
                setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
                let flags = fcntl(fd, F_GETFL, 0)
                _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
                let rc = Darwin.connect(fd, ai.pointee.ai_addr, ai.pointee.ai_addrlen)
                var connected = (rc == 0)
                if !connected && errno == EINPROGRESS {
                    var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
                    if poll(&pfd, 1, timeoutMs) > 0 {
                        var soErr: Int32 = 0
                        var soLen = socklen_t(MemoryLayout<Int32>.size)
                        if getsockopt(fd, SOL_SOCKET, SO_ERROR, &soErr, &soLen) == 0 && soErr == 0 {
                            connected = true
                        }
                    }
                }
                if connected {
                    _ = fcntl(fd, F_SETFL, flags)
                    let sec = max(1, Int(ceil(timeoutSeconds)))
                    var tv = timeval(tv_sec: sec, tv_usec: 0)
                    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
                    setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
                    return fd
                }
                Darwin.close(fd)
            }
            cur = ai.pointee.ai_next
        }
        return -1
    }

    private static func writeISFrame(to stream: CFWriteStream, type: UInt16, payload: Data) -> Bool {
        var hdr = Data(capacity: 12 + payload.count)
        hdr.append(contentsOf: [
            0x49, 0x53,
            UInt8((type >> 8) & 0xFF),
            UInt8(type & 0xFF),
            0x00, 0x0C
        ])
        appendBE32(UInt32(payload.count), to: &hdr)
        hdr.append(contentsOf: [0x00, 0x00])
        hdr.append(payload)

        return hdr.withUnsafeBytes { raw in
            guard let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return false }
            var sent = 0
            while sent < hdr.count {
                let n = CFWriteStreamWrite(stream, base + sent, hdr.count - sent)
                if n <= 0 { return false }
                sent += n
            }
            return true
        }
    }

    private static func readISFrame(from stream: CFReadStream) -> (type: UInt16, payload: Data)? {
        guard let hdr = readExact(from: stream, length: 12),
              hdr[0] == 0x49, hdr[1] == 0x53 else { return nil }
        let type = (UInt16(hdr[2]) << 8) | UInt16(hdr[3])
        let len = (Int(hdr[6]) << 24) | (Int(hdr[7]) << 16) | (Int(hdr[8]) << 8) | Int(hdr[9])
        guard len >= 0 && len <= 65536 else { return nil }
        let payload = len > 0 ? (readExact(from: stream, length: len) ?? Data()) : Data()
        if len > 0 && payload.count != len { return nil }
        return (type, payload)
    }

    private static func readExact(from stream: CFReadStream, length: Int) -> Data? {
        guard length > 0 else { return Data() }
        var out = Data(capacity: min(length, 4096))
        var tmp = [UInt8](repeating: 0, count: min(length, 4096))
        while out.count < length {
            let want = min(tmp.count, length - out.count)
            let n = tmp.withUnsafeMutableBufferPointer { buf -> CFIndex in
                guard let base = buf.baseAddress else { return -1 }
                return CFReadStreamRead(stream, base, want)
            }
            if n <= 0 { return nil }
            out.append(contentsOf: tmp[0..<n])
        }
        return out
    }

    private static func appendBE32(_ v: UInt32, to data: inout Data) {
        data.append(contentsOf: [
            UInt8((v >> 24) & 0xFF),
            UInt8((v >> 16) & 0xFF),
            UInt8((v >> 8) & 0xFF),
            UInt8(v & 0xFF)
        ])
    }

    private static func firstRegexCapture(_ pattern: String, in text: String, caseInsensitive: Bool) -> String? {
        let opts: NSRegularExpression.Options = caseInsensitive ? [.caseInsensitive] : []
        guard let regex = try? NSRegularExpression(pattern: pattern, options: opts),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              match.numberOfRanges >= 2,
              let range = Range(match.range(at: 1), in: text) else {
            return nil
        }
        return String(text[range])
    }

    private static func extractXMLTag(_ tag: String, from xml: String) -> String? {
        let esc = NSRegularExpression.escapedPattern(for: tag)
        let pattern = "<(?:[A-Za-z0-9_]+:)?\(esc)>([^<]*)</(?:[A-Za-z0-9_]+:)?\(esc)>"
        return firstRegexCapture(pattern, in: xml, caseInsensitive: false)
    }

    private static func extractAllXMLTags(_ tag: String, from xml: String) -> [String] {
        let esc = NSRegularExpression.escapedPattern(for: tag)
        let pattern = "<(?:[A-Za-z0-9_]+:)?\(esc)>([^<]*)</(?:[A-Za-z0-9_]+:)?\(esc)>"
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        return regex.matches(in: xml, range: NSRange(xml.startIndex..., in: xml)).compactMap { m in
            guard m.numberOfRanges >= 2, let r = Range(m.range(at: 1), in: xml) else { return nil }
            return String(xml[r])
        }
    }
}
