import CDS785WUSB
import Foundation
import Network
import CoreGraphics
import ImageIO
import Darwin

public struct ESCLScannerStatus: Codable, Sendable {
    public let state: String          // Idle, Processing, Stopped
    public let adfState: String       // ScannerAdfLoaded, ScannerAdfEmpty, ScannerAdfJam, ...
    public let modelAndMake: String?

    public var isPaperLoaded: Bool {
        adfState.localizedCaseInsensitiveContains("Loaded")
    }

    public var isIdle: Bool {
        state.localizedCaseInsensitiveContains("Idle")
    }
}

/// Shared stateless `URLSessionDelegate` for local eSCL scanners.
/// Keeping this separate from `ESCLClient` avoids the classic `URLSession -> delegate` retain cycle,
/// and restricts self-signed TLS acceptance strictly to private/link-local LAN or `.local` scanner hosts.
private final class LocalScannerURLSessionDelegate: NSObject, URLSessionDelegate, @unchecked Sendable {
    static let shared = LocalScannerURLSessionDelegate()

    func urlSession(
        _ session: URLSession,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        let host = challenge.protectionSpace.host.lowercased()
        let isLocalScannerHost = HybridDiscovery.isPrivateOrLinkLocalIPv4(host)
            || host.hasSuffix(".local")
            || host.hasSuffix(".local.")
        if isLocalScannerHost,
           challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
           let trust = challenge.protectionSpace.serverTrust {
            completionHandler(.useCredential, URLCredential(trust: trust))
        } else {
            completionHandler(.performDefaultHandling, nil)
        }
    }
}

/// Lightweight HTTP/HTTPS eSCL (AirScan) client for zero-lock paper-loaded polling and driverless Wi-Fi scanning.
public final class ESCLClient: @unchecked Sendable {
    public let host: String
    public let port: UInt16
    public let useHTTPS: Bool
    private let session: URLSession

    public init(host: String, port: UInt16 = 80, useHTTPS: Bool = false) {
        self.host = HybridDiscovery.sanitizeHost(host)
        self.port = port
        self.useHTTPS = useHTTPS
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 6
        cfg.timeoutIntervalForResource = 120
        self.session = URLSession(configuration: cfg, delegate: LocalScannerURLSessionDelegate.shared, delegateQueue: nil)
    }

    deinit {
        session.finishTasksAndInvalidate()
    }

    private func endpoint(_ path: String) -> URL {
        var comps = URLComponents()
        comps.scheme = useHTTPS ? "https" : "http"
        comps.host = host
        comps.port = Int(port)
        comps.path = path.hasPrefix("/") ? path : "/\(path)"
        return comps.url ?? URL(fileURLWithPath: "/")
    }

    public func fetchStatus() async throws -> ESCLScannerStatus {
        let (data, resp) = try await session.data(from: endpoint("/eSCL/ScannerStatus"))
        guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw URLError(.badServerResponse)
        }
        let xml = String(decoding: data, as: UTF8.self)
        let state = Self.extractXMLTag("State", from: xml) ?? "Unknown"
        let adfState = Self.extractXMLTag("AdfState", from: xml) ?? "Unknown"
        return ESCLScannerStatus(state: state, adfState: adfState, modelAndMake: nil)
    }

    public func fetchCapabilitiesXML() async throws -> String {
        let (data, resp) = try await session.data(from: endpoint("/eSCL/ScannerCapabilities"))
        guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw URLError(.badServerResponse)
        }
        return String(decoding: data, as: UTF8.self)
    }

    /// Streams scanned pages directly from `/eSCL/ScanJobs/.../NextDocument` as `RawScannedPagePacket`s
    /// so eSCL shares the exact same zero-RAM-buffering parallel ISP+OCR streaming pipeline as ESC/I-2.
    public func streamDriverlessPackets(
        spec: HardwareCaptureSpec,
        onRawPagePacket: (RawScannedPagePacket) -> Void
    ) async throws -> Int {
        let capsXML = (try? await fetchCapabilitiesXML()) ?? ""
        let colorModeXML: String = {
            switch spec.pixelFormat {
            case .rgb24: return "RGB24"
            case .grayscale8: return "Grayscale8"
            case .monochrome1:
                return capsXML.localizedCaseInsensitiveContains("BlackAndWhite1") ? "BlackAndWhite1" : "Grayscale8"
            }
        }()
        let hwDPI = min(spec.opticalDPI, DS785WConstants.maxSensorOpticalDPI)
        let widthUnits = Int((spec.pageWidthMm / 25.4) * 300.0)
        let heightUnits = Int((spec.pageHeightMm / 25.4) * 300.0)
        let wantsLossless = (spec.transferFormat == .rawLossless)
        let docFormat = (wantsLossless && capsXML.localizedCaseInsensitiveContains("image/tiff")) ? "image/tiff" : "image/jpeg"
        let inputSource = (spec.unit == .flatbed) ? "Platen" : "Feeder"
        let duplexFlag = (spec.unit == .flatbed) ? false : spec.duplex

        let ticket = """
        <?xml version="1.0" encoding="UTF-8"?>
        <scan:ScanSettings xmlns:pwg="http://www.pwg.org/schemas/2010/12/sm" xmlns:scan="http://schemas.hp.com/imaging/escl/2011/05/03">
          <pwg:Version>2.63</pwg:Version>
          <pwg:InputSource>\(inputSource)</pwg:InputSource>
          <scan:Duplex>\(duplexFlag ? "true" : "false")</scan:Duplex>
          <scan:ColorMode>\(colorModeXML)</scan:ColorMode>
          <pwg:DocumentFormat>\(docFormat)</pwg:DocumentFormat>
          <scan:XResolution>\(hwDPI)</scan:XResolution>
          <scan:YResolution>\(hwDPI)</scan:YResolution>
          <pwg:ScanRegions>
            <pwg:ScanRegion>
              <pwg:ContentRegionUnits>escl:ThreeHundredthsOfInches</pwg:ContentRegionUnits>
              <pwg:XOffset>0</pwg:XOffset>
              <pwg:YOffset>0</pwg:YOffset>
              <pwg:Width>\(widthUnits)</pwg:Width>
              <pwg:Height>\(heightUnits)</pwg:Height>
            </pwg:ScanRegion>
          </pwg:ScanRegions>
        </scan:ScanSettings>
        """

        var req = URLRequest(url: endpoint("/eSCL/ScanJobs"))
        req.httpMethod = "POST"
        req.timeoutInterval = 35
        req.setValue("text/xml", forHTTPHeaderField: "Content-Type")
        req.httpBody = Data(ticket.utf8)

        let (_, createResp) = try await session.data(for: req)
        guard let http = createResp as? HTTPURLResponse,
              (200..<300).contains(http.statusCode),
              let locationStr = http.value(forHTTPHeaderField: "Location"),
              let jobURL = URL(string: locationStr, relativeTo: endpoint("/"))?.absoluteURL else {
            throw DS785WBridgeError.scanFailed(message: "eSCL ScanJob 생성 실패 (급지대 용지를 확인해 주세요)")
        }

        let nextDocURL = jobURL.appendingPathComponent("NextDocument")
        var emittedCount = 0

        let cleanupJob: () async -> Void = {
            var delReq = URLRequest(url: jobURL)
            delReq.httpMethod = "DELETE"
            _ = try? await self.session.data(for: delReq)
        }

        do {
            while true {
                var nextReq = URLRequest(url: nextDocURL)
                nextReq.timeoutInterval = 35
                let (docData, docResp) = try await session.data(for: nextReq)
                guard let docHTTP = docResp as? HTTPURLResponse else { break }
                if docHTTP.statusCode == 404 {
                    break // End of ADF batch per eSCL spec
                }
                if docHTTP.statusCode == 503 {
                    try await Task.sleep(for: .milliseconds(250))
                    continue
                }
                guard (200..<300).contains(docHTTP.statusCode), !docData.isEmpty else { break }

                var pixelW = 0
                var pixelH = 0
                if let src = CGImageSourceCreateWithData(docData as CFData, nil),
                   let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] {
                    pixelW = (props[kCGImagePropertyPixelWidth] as? Int) ?? 0
                    pixelH = (props[kCGImagePropertyPixelHeight] as? Int) ?? 0
                }
                emittedCount += 1
                let surface: ScannedSurface = (duplexFlag && emittedCount % 2 == 0) ? .back : .front
                let paperSerial = duplexFlag ? ((emittedCount + 1) / 2) : emittedCount
                let samplesPerPixel = (spec.pixelFormat == .rgb24) ? 3 : 1
                let packet = RawScannedPagePacket(
                    pageIndex: emittedCount,
                    paperSerial: paperSerial,
                    surface: surface,
                    rawData: docData,
                    imageFormat: 1, // Encoded container (JPEG/TIFF decoded via ImageIO in `decodeRawPacket`)
                    upsideDown: false,
                    width: pixelW,
                    height: pixelH,
                    bitsPerSample: 8,
                    samplesPerPixel: samplesPerPixel,
                    reportedBytesPerRow: 0,
                    dpi: hwDPI,
                    doubleFeedDetected: false
                )
                onRawPagePacket(packet)
                if spec.maxPages > 0 && emittedCount >= spec.maxPages {
                    break
                }
            }
        } catch {
            await cleanupJob()
            throw error
        }

        await cleanupJob()
        return emittedCount
    }

    public func performDriverlessScan(parameters: ScanParameters) async throws -> [ScannedPage] {
        let capsXML = (try? await fetchCapabilitiesXML()) ?? ""
        let colorModeXML: String = {
            switch parameters.colorMode {
            case .color24, .autoColor: return "RGB24"
            case .grayscale8: return "Grayscale8"
            case .mono1:
                return capsXML.localizedCaseInsensitiveContains("BlackAndWhite1") ? "BlackAndWhite1" : "Grayscale8"
            }
        }()
        let targetDPI = max(DS785WConstants.minResolution, min(DS785WConstants.maxUpscaledResolution, parameters.dpi))
        let hwDPI = min(targetDPI, DS785WConstants.maxSensorOpticalDPI)
        let widthUnits = Int((parameters.pageWidthMm / 25.4) * 300.0)
        let heightUnits = Int((parameters.pageHeightMm / 25.4) * 300.0)
        let wantsLossless = (parameters.pipelineMode == .macDirectISP || parameters.transferFormat == .rawLossless)
        let docFormat = (wantsLossless && capsXML.localizedCaseInsensitiveContains("image/tiff")) ? "image/tiff" : "image/jpeg"

        let ticket = """
        <?xml version="1.0" encoding="UTF-8"?>
        <scan:ScanSettings xmlns:pwg="http://www.pwg.org/schemas/2010/12/sm" xmlns:scan="http://schemas.hp.com/imaging/escl/2011/05/03">
          <pwg:Version>2.63</pwg:Version>
          <pwg:InputSource>Feeder</pwg:InputSource>
          <scan:Duplex>\(parameters.duplex ? "true" : "false")</scan:Duplex>
          <scan:ColorMode>\(colorModeXML)</scan:ColorMode>
          <pwg:DocumentFormat>\(docFormat)</pwg:DocumentFormat>
          <scan:XResolution>\(hwDPI)</scan:XResolution>
          <scan:YResolution>\(hwDPI)</scan:YResolution>
          <pwg:ScanRegions>
            <pwg:ScanRegion>
              <pwg:ContentRegionUnits>escl:ThreeHundredthsOfInches</pwg:ContentRegionUnits>
              <pwg:XOffset>0</pwg:XOffset>
              <pwg:YOffset>0</pwg:YOffset>
              <pwg:Width>\(widthUnits)</pwg:Width>
              <pwg:Height>\(heightUnits)</pwg:Height>
            </pwg:ScanRegion>
          </pwg:ScanRegions>
        </scan:ScanSettings>
        """

        var req = URLRequest(url: endpoint("/eSCL/ScanJobs"))
        req.httpMethod = "POST"
        req.timeoutInterval = 35
        req.setValue("text/xml", forHTTPHeaderField: "Content-Type")
        req.httpBody = Data(ticket.utf8)

        let (_, createResp) = try await session.data(for: req)
        guard let http = createResp as? HTTPURLResponse,
              (200..<300).contains(http.statusCode),
              let locationStr = http.value(forHTTPHeaderField: "Location"),
              let jobURL = URL(string: locationStr, relativeTo: endpoint("/"))?.absoluteURL else {
            throw DS785WBridgeError.scanFailed(message: "eSCL ScanJob 생성 실패 (급지대 용지를 확인해 주세요)")
        }

        let nextDocURL = jobURL.appendingPathComponent("NextDocument")
        var pages: [ScannedPage] = []
        var idx = 0

        while true {
            var nextReq = URLRequest(url: nextDocURL)
            nextReq.timeoutInterval = 35
            let (docData, docResp) = try await session.data(for: nextReq)
            guard let docHTTP = docResp as? HTTPURLResponse else { break }
            if docHTTP.statusCode == 404 {
                break // End of ADF batch per eSCL spec
            }
            if docHTTP.statusCode == 503 {
                try await Task.sleep(for: .milliseconds(250))
                continue
            }
            guard (200..<300).contains(docHTTP.statusCode), !docData.isEmpty else { break }

            if let src = CGImageSourceCreateWithData(docData as CFData, nil),
               let cgImage = CGImageSourceCreateImageAtIndex(src, 0, nil) {
                idx += 1
                let surface: ScannedSurface = (parameters.duplex && idx % 2 == 0) ? .back : .front
                let paperSerial = parameters.duplex ? ((idx + 1) / 2) : idx
                pages.append(
                    ScannedPage(
                        pageIndex: idx,
                        paperSerial: paperSerial,
                        surface: surface,
                        cgImage: cgImage,
                        dpi: hwDPI
                    )
                )
                if parameters.maxPages > 0 && pages.count >= parameters.maxPages {
                    break
                }
            }
        }

        // Clean up job slot cleanly
        var delReq = URLRequest(url: jobURL)
        delReq.httpMethod = "DELETE"
        _ = try? await session.data(for: delReq)

        return pages
    }

    public static func extractXMLTag(_ tag: String, from xml: String) -> String? {
        let escaped = NSRegularExpression.escapedPattern(for: tag)
        let pattern = "<(?:[A-Za-z0-9_]+:)?\(escaped)>([^<]+)</(?:[A-Za-z0-9_]+:)?\(escaped)>"
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: xml, range: NSRange(xml.startIndex..., in: xml)),
              let range = Range(match.range(at: 1), in: xml) else {
            return nil
        }
        return String(xml[range]).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Discovers Epson DS-785W across USB (`0x04B8:0x01A3`), Bonjour (`_scanner._tcp` / `_uscan._tcp`), and direct IP.
public enum HybridDiscovery {
    public static func sanitizeHost(_ raw: String) -> String {
        ObjCInvoke.sanitizeHost(raw)
    }

    /// Reads Epson Scan 2's system-registered network scanner IPs (`/Library/Preferences/com.epson.EpsonScan2.devices.plist`)
    /// in read-only mode so DS-785W Studio automatically finds `192.168.x.x` even when Bonjour multicast is filtered.
    public static func registeredEpsonScan2Hosts(plistPath: String = "/Library/Preferences/com.epson.EpsonScan2.devices.plist") -> [String] {
        guard let root = NSDictionary(contentsOfFile: plistPath) as? [String: Any],
              let global = root["global"] as? [String: Any],
              let devices = global["devices"] as? [[String: Any]] else {
            return []
        }
        var hosts: [String] = []
        for dev in devices {
            let modelID = (dev["modelID"] as? String) ?? ""
            let deviceID = (dev["deviceID"] as? String) ?? ""
            let displayName = (dev["displayName"] as? String) ?? ""
            let matchesKnown = ScannerModelRegistry.shared.matchesKnownBonjourOrEpsonName(modelID)
                || ScannerModelRegistry.shared.matchesKnownBonjourOrEpsonName(deviceID)
                || ScannerModelRegistry.shared.matchesKnownBonjourOrEpsonName(displayName)
                || modelID.localizedCaseInsensitiveContains("02C2")
            guard matchesKnown, let rawIP = dev["ipAddress"] as? String else { continue }
            let clean = sanitizeHost(rawIP)
            if !clean.isEmpty, !hosts.contains(clean) {
                hosts.append(clean)
            }
        }
        return hosts
    }

    public static func discoverAll(timeoutSeconds: Double = 2.0, knownHost: String? = nil) async -> [ScannerConnectionTarget] {
        var found: [ScannerConnectionTarget] = []

        // 1. USB Discovery via Epson's USBInterface
        for dev in discoverUSB() {
            if !found.contains(dev) { found.append(dev) }
        }

        // 2. Wi-Fi Discovery (Direct IP + Epson Scan 2 registered IPs + Bonjour)
        let wifiTargets = await discoverWiFi(timeoutSeconds: timeoutSeconds, knownHost: knownHost)
        for t in wifiTargets where !found.contains(t) {
            found.append(t)
        }

        return found
    }

    public static func discoverWiFi(timeoutSeconds: Double = 2.0, knownHost: String? = nil) async -> [ScannerConnectionTarget] {
        var found: [ScannerConnectionTarget] = []
        var seenHosts = Set<String>()

        var candidateHosts: [String] = []
        if let rawHost = knownHost {
            let clean = sanitizeHost(rawHost)
            if !clean.isEmpty { candidateHosts.append(clean) }
        }
        for regHost in registeredEpsonScan2Hosts() where !candidateHosts.contains(regHost) {
            candidateHosts.append(regHost)
        }
        for directHost in localWiFiDirectCandidateHosts() where !candidateHosts.contains(directHost) {
            candidateHosts.append(directHost)
        }

        if !candidateHosts.isEmpty {
            let probed = await withTaskGroup(of: (Int, ScannerConnectionTarget?).self) { group in
                for (index, host) in candidateHosts.enumerated() {
                    group.addTask {
                        async let probe1865 = isTCPPortOpen(host: host, port: DS785WConstants.esciNetworkPort, timeout: 1.2)
                        async let probe443 = isTCPPortOpen(host: host, port: 443, timeout: 0.8)
                        async let probe80 = isTCPPortOpen(host: host, port: 80, timeout: 0.8)
                        let has1865 = await probe1865
                        let has443 = await probe443
                        let has80 = await probe80
                        guard has1865 || has443 || has80 else {
                            return (index, nil)
                        }
                        let esclPort: UInt16? = has443 ? 443 : (has80 ? 80 : nil)
                        let target = ScannerConnectionTarget.network(
                            host: host,
                            esciPort: DS785WConstants.esciNetworkPort,
                            esclPort: esclPort,
                            name: DS785WConstants.modelName
                        )
                        return (index, target)
                    }
                }
                var ordered: [(Int, ScannerConnectionTarget)] = []
                for await (idx, maybeTarget) in group {
                    if let target = maybeTarget {
                        ordered.append((idx, target))
                    }
                }
                return ordered.sorted { $0.0 < $1.0 }.map(\.1)
            }

            for target in probed {
                if case let .network(host, _, _, _) = target {
                    seenHosts.insert(host.lowercased())
                }
                found.append(target)
            }
        }

        async let enpcHostsTask = discoverENPC(timeoutSeconds: min(1.2, max(0.6, timeoutSeconds * 0.55)))
        async let mdnsTargetsTask = browseBonjour(timeoutSeconds: timeoutSeconds)
        let (enpcHosts, mdnsTargets) = await (enpcHostsTask, mdnsTargetsTask)

        for host in enpcHosts {
            let key = host.lowercased()
            guard !seenHosts.contains(key) else { continue }
            seenHosts.insert(key)
            let has443 = await isTCPPortOpen(host: host, port: 443, timeout: 0.7)
            let has80 = has443 ? false : await isTCPPortOpen(host: host, port: 80, timeout: 0.7)
            let esclPort: UInt16? = has443 ? 443 : (has80 ? 80 : nil)
            let target = ScannerConnectionTarget.network(
                host: host,
                esciPort: DS785WConstants.esciNetworkPort,
                esclPort: esclPort,
                name: DS785WConstants.modelName
            )
            if !found.contains(target) {
                found.append(target)
            }
        }

        for t in mdnsTargets {
            if case let .network(h, _, _, _) = t {
                let key = h.lowercased()
                guard !seenHosts.contains(key) else { continue }
                seenHosts.insert(key)
            }
            if !found.contains(t) {
                found.append(t)
            }
        }

        return found
    }

    fileprivate static func isPrivateOrLinkLocalIPv4(_ ip: String) -> Bool {
        if ip.hasPrefix("192.168.") || ip.hasPrefix("10.") || ip.hasPrefix("169.254.") {
            return true
        }
        if ip.hasPrefix("172.") {
            let parts = ip.split(separator: ".")
            if parts.count >= 2, let second = Int(parts[1]), (16...31).contains(second) {
                return true
            }
        }
        return false
    }

    /// Detects Epson Wi-Fi Direct / SimpleAP mode (`192.168.223.x`) and suggests the scanner AP gateway `192.168.223.1`.
    private static func localWiFiDirectCandidateHosts() -> [String] {
        var ifaddrPtr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddrPtr) == 0, let first = ifaddrPtr else { return [] }
        defer { freeifaddrs(first) }
        var cur: UnsafeMutablePointer<ifaddrs>? = first
        while let iface = cur {
            let flags = Int32(iface.pointee.ifa_flags)
            if (flags & IFF_UP) != 0, (flags & IFF_LOOPBACK) == 0,
               let sa = iface.pointee.ifa_addr, sa.pointee.sa_family == sa_family_t(AF_INET) {
                var addr = sa.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr }
                var buf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
                if inet_ntop(AF_INET, &addr, &buf, socklen_t(buf.count)) != nil {
                    let ip = String(cString: buf)
                    if ip.hasPrefix("192.168.223.") {
                        return ["192.168.223.1"]
                    }
                }
            }
            cur = iface.pointee.ifa_next
        }
        return []
    }

    /// Sends Epson ENPC UDP port 3289 discovery probes (`EPSONP` & `EPSONQ`) across every active private/link-local
    /// IPv4 interface (such as Wi-Fi `en1` on a multi-homed Mac whose primary Ethernet `en0` has a public IP).
    public static func discoverENPC(timeoutSeconds: Double = 0.9) async -> [String] {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                var ifaddrPtr: UnsafeMutablePointer<ifaddrs>?
                guard getifaddrs(&ifaddrPtr) == 0, let first = ifaddrPtr else {
                    continuation.resume(returning: [])
                    return
                }
                defer { freeifaddrs(first) }

                struct LocalSubnet {
                    let localAddr: in_addr
                    let broadcastAddr: in_addr
                }
                var subnets: [LocalSubnet] = []
                var cur: UnsafeMutablePointer<ifaddrs>? = first
                while let iface = cur {
                    let flags = Int32(iface.pointee.ifa_flags)
                    if (flags & IFF_UP) != 0, (flags & IFF_LOOPBACK) == 0, (flags & IFF_BROADCAST) != 0,
                       let sa = iface.pointee.ifa_addr, sa.pointee.sa_family == sa_family_t(AF_INET),
                       let bsa = iface.pointee.ifa_dstaddr, bsa.pointee.sa_family == sa_family_t(AF_INET) {
                        var localIn = sa.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr }
                        let bcastIn = bsa.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr }
                        var ipBuf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
                        if inet_ntop(AF_INET, &localIn, &ipBuf, socklen_t(ipBuf.count)) != nil {
                            let ipStr = String(cString: ipBuf)
                            if isPrivateOrLinkLocalIPv4(ipStr),
                               !subnets.contains(where: { $0.localAddr.s_addr == localIn.s_addr }) {
                                subnets.append(LocalSubnet(localAddr: localIn, broadcastAddr: bcastIn))
                            }
                        }
                    }
                    cur = iface.pointee.ifa_next
                }

                guard !subnets.isEmpty else {
                    continuation.resume(returning: [])
                    return
                }

                let probes: [Data] = [
                    Data([0x45, 0x50, 0x53, 0x4F, 0x4E, 0x50, 0x00, 0xFF, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00]),
                    Data([0x45, 0x50, 0x53, 0x4F, 0x4E, 0x51, 0x03, 0x00, 0x00, 0x00, 0x10, 0x00, 0x00, 0x00])
                ]
                var sockets: [Int32] = []
                defer {
                    for fd in sockets { Darwin.close(fd) }
                }

                for subnet in subnets {
                    let fd = Darwin.socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
                    guard fd >= 0 else { continue }
                    var one: Int32 = 1
                    setsockopt(fd, SOL_SOCKET, SO_BROADCAST, &one, socklen_t(MemoryLayout<Int32>.size))
                    let fl = fcntl(fd, F_GETFL, 0)
                    _ = fcntl(fd, F_SETFL, fl | O_NONBLOCK)

                    var bindAddr = sockaddr_in()
                    bindAddr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
                    bindAddr.sin_family = sa_family_t(AF_INET)
                    bindAddr.sin_port = 0
                    bindAddr.sin_addr = subnet.localAddr
                    let brc = withUnsafePointer(to: &bindAddr) { ptr in
                        ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                            Darwin.bind(fd, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
                        }
                    }
                    guard brc == 0 else {
                        Darwin.close(fd)
                        continue
                    }

                    let targets: [in_addr] = [subnet.broadcastAddr, in_addr(s_addr: INADDR_BROADCAST)]
                    for destIP in targets {
                        var dest = sockaddr_in()
                        dest.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
                        dest.sin_family = sa_family_t(AF_INET)
                        dest.sin_port = UInt16(3289).bigEndian
                        dest.sin_addr = destIP
                        for pkt in probes {
                            pkt.withUnsafeBytes { raw in
                                guard let base = raw.baseAddress else { return }
                                withUnsafePointer(to: &dest) { ptr in
                                    ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                                        _ = Darwin.sendto(fd, base, pkt.count, 0, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
                                    }
                                }
                            }
                        }
                    }
                    sockets.append(fd)
                }

                guard !sockets.isEmpty else {
                    continuation.resume(returning: [])
                    return
                }

                var foundIPs: [String] = []
                let deadline = CFAbsoluteTimeGetCurrent() + max(0.3, timeoutSeconds)
                var buf = [UInt8](repeating: 0, count: 1024)

                while true {
                    let remMs = Int32(((deadline - CFAbsoluteTimeGetCurrent()) * 1000.0).rounded())
                    if remMs <= 0 { break }
                    var pfds = sockets.map { pollfd(fd: $0, events: Int16(POLLIN), revents: 0) }
                    let ready = poll(&pfds, nfds_t(pfds.count), min(remMs, 200))
                    if ready <= 0 { continue }

                    for pfd in pfds where (pfd.revents & Int16(POLLIN)) != 0 {
                        while true {
                            var sender = sockaddr_in()
                            var slen = socklen_t(MemoryLayout<sockaddr_in>.size)
                            let n = withUnsafeMutablePointer(to: &sender) { ptr in
                                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                                    Darwin.recvfrom(pfd.fd, &buf, buf.count, 0, sa, &slen)
                                }
                            }
                            if n <= 0 { break }
                            let reply = Data(buf[0..<n])
                            let text = String(decoding: reply, as: UTF8.self)
                            guard text.hasPrefix("EPSON") else { continue }
                            var ipBuf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
                            guard inet_ntop(AF_INET, &sender.sin_addr, &ipBuf, socklen_t(ipBuf.count)) != nil else { continue }
                            let ip = String(cString: ipBuf)
                            let looksLikeScanner = text.localizedCaseInsensitiveContains("785")
                                || text.localizedCaseInsensitiveContains("DS-")
                                || text.localizedCaseInsensitiveContains("ES02C2")
                                || text.localizedCaseInsensitiveContains("EPSON")
                            if looksLikeScanner && !foundIPs.contains(ip) {
                                foundIPs.append(ip)
                            }
                        }
                    }
                }

                // Filter ENPC responders to hosts actually speaking ESC/I-2 (port 1865) so printers without scan are excluded.
                let verified = foundIPs.filter { ip in
                    let fd = Darwin.socket(AF_INET, SOCK_STREAM, IPPROTO_TCP)
                    guard fd >= 0 else { return false }
                    defer { Darwin.close(fd) }
                    let fl = fcntl(fd, F_GETFL, 0)
                    _ = fcntl(fd, F_SETFL, fl | O_NONBLOCK)
                    var addr = sockaddr_in()
                    addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
                    addr.sin_family = sa_family_t(AF_INET)
                    addr.sin_port = DS785WConstants.esciNetworkPort.bigEndian
                    guard inet_pton(AF_INET, ip, &addr.sin_addr) == 1 else { return false }
                    let rc = withUnsafePointer(to: &addr) { ptr in
                        ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                            Darwin.connect(fd, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
                        }
                    }
                    if rc == 0 { return true }
                    if errno == EINPROGRESS {
                        var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
                        if poll(&pfd, 1, 500) > 0 {
                            var soErr: Int32 = 0
                            var soLen = socklen_t(MemoryLayout<Int32>.size)
                            return getsockopt(fd, SOL_SOCKET, SO_ERROR, &soErr, &soLen) == 0 && soErr == 0
                        }
                    }
                    return false
                }
                continuation.resume(returning: verified)
            }
        }
    }

    /// Discovers connected USB scanners across registered `ScannerModelRegistry` profiles directly via macOS IOKit,
    /// requiring zero Epson software or external frameworks (DS-785W `0x04B8:0x01A3` is always checked first).
    public static func discoverUSB(
        profiles: [ScannerModelProfile] = ScannerModelRegistry.shared.usbProfiles
    ) -> [ScannerConnectionTarget] {
        var results: [ScannerConnectionTarget] = []
        var seenLocations = Set<UInt32>()
        var rawList = [ds785w_usb_device_info_t](repeating: ds785w_usb_device_info_t(), count: 16)

        for profile in profiles {
            let count = Int(ds785w_usb_list_devices(
                profile.vendorID,
                profile.productID,
                &rawList,
                Int32(rawList.count)
            ))
            guard count > 0 else { continue }
            for i in 0..<count {
                let item = rawList[i]
                guard seenLocations.insert(item.location_id).inserted else { continue }
                let name = withUnsafeBytes(of: item.product_name) { buf -> String in
                    String(decoding: buf.prefix(while: { $0 != 0 }), as: UTF8.self)
                }
                let display = name.isEmpty ? profile.displayName : name
                results.append(.usb(locationID: item.location_id, name: display))
            }
        }
        return results
    }

    private final class OneShotContinuationGate: @unchecked Sendable {
        private let lock = NSLock()
        private var completed = false

        func tryAcquire() -> Bool {
            lock.withLock {
                guard !completed else { return false }
                completed = true
                return true
            }
        }
    }

    private final class BonjourBrowseCoordinator: @unchecked Sendable {
        private let queue: DispatchQueue
        private let lock = NSLock()
        private var finished = false
        private var targets: [ScannerConnectionTarget] = []
        private var seenHosts = Set<String>()
        private var browsers: [NWBrowser] = []
        private var activeResolvers: [NWConnection] = []

        init(queue: DispatchQueue) {
            self.queue = queue
        }

        func start(serviceTypes: [String]) {
            for svcType in serviceTypes {
                let browser = NWBrowser(for: .bonjour(type: svcType, domain: "local."), using: .tcp)
                browser.browseResultsChangedHandler = { [weak self] results, _ in
                    guard let self else { return }
                    for result in results {
                        guard case let .service(name, type, _, _) = result.endpoint else { continue }
                        guard ScannerModelRegistry.shared.matchesKnownBonjourOrEpsonName(name) else {
                            continue
                        }
                        self.resolveEndpoint(result.endpoint, serviceType: type, serviceName: name)
                    }
                }
                lock.withLock { browsers.append(browser) }
                browser.start(queue: queue)
            }
        }

        private func recordResolved(ip: String, serviceType: String, serviceName: String, resolvedPort: UInt16?) {
            let clean = HybridDiscovery.sanitizeHost(ip)
            guard !clean.isEmpty, !clean.hasPrefix("127.") else { return }
            let key = clean.lowercased()
            lock.withLock {
                guard !finished, !seenHosts.contains(key) else { return }
                seenHosts.insert(key)
                let esclPort: UInt16 = {
                    if serviceType == "_uscans._tcp" { return resolvedPort ?? 443 }
                    if serviceType == "_uscan._tcp" { return resolvedPort ?? 80 }
                    return 80
                }()
                let target = ScannerConnectionTarget.network(
                    host: clean,
                    esciPort: DS785WConstants.esciNetworkPort,
                    esclPort: esclPort,
                    name: serviceName
                )
                if !targets.contains(target) {
                    targets.append(target)
                }
            }
        }

        private func resolveEndpoint(_ endpoint: NWEndpoint, serviceType: String, serviceName: String) {
            let params = NWParameters.tcp
            if let ipOpts = params.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options {
                ipOpts.version = .v4
            }
            let conn = NWConnection(to: endpoint, using: params)
            let accepted = lock.withLock { () -> Bool in
                guard !finished else { return false }
                activeResolvers.append(conn)
                return true
            }
            guard accepted else { return }

            conn.stateUpdateHandler = { [weak self] state in
                if case .ready = state {
                    if let remote = conn.currentPath?.remoteEndpoint,
                       case let .hostPort(host, port) = remote {
                        switch host {
                        case let .ipv4(addr):
                            let rawIP = "\(addr)"
                            let stripped = rawIP.split(separator: "%").first.map(String.init) ?? rawIP
                            self?.recordResolved(ip: stripped, serviceType: serviceType, serviceName: serviceName, resolvedPort: port.rawValue)
                        case let .name(nameStr, _):
                            self?.recordResolved(ip: nameStr, serviceType: serviceType, serviceName: serviceName, resolvedPort: port.rawValue)
                        default:
                            break
                        }
                    }
                    conn.cancel()
                } else if case .failed = state {
                    conn.cancel()
                }
            }
            conn.start(queue: queue)
        }

        func finish() -> [ScannerConnectionTarget] {
            let (finalTargets, toCancelBrowsers, toCancelConns) = lock.withLock {
                () -> ([ScannerConnectionTarget], [NWBrowser], [NWConnection]) in
                finished = true
                let t = targets
                let b = browsers
                let c = activeResolvers
                browsers.removeAll()
                activeResolvers.removeAll()
                return (t, b, c)
            }
            for b in toCancelBrowsers { b.cancel() }
            for c in toCancelConns { c.cancel() }
            return finalTargets
        }
    }

    public static func isTCPPortOpen(host: String, port: UInt16, timeout: Double = 1.2) async -> Bool {
        guard let nwPort = NWEndpoint.Port(rawValue: port) else { return false }
        let conn = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: .tcp)
        return await withCheckedContinuation { continuation in
            let gate = OneShotContinuationGate()
            let complete: @Sendable (Bool) -> Void = { ok in
                guard gate.tryAcquire() else { return }
                conn.cancel()
                continuation.resume(returning: ok)
            }

            conn.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    complete(true)
                case .failed, .cancelled:
                    complete(false)
                default:
                    break
                }
            }
            conn.start(queue: .global(qos: .utility))
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout) {
                complete(false)
            }
        }
    }

    private static func browseBonjour(timeoutSeconds: Double) async -> [ScannerConnectionTarget] {
        await withCheckedContinuation { continuation in
            let queue = DispatchQueue(label: "com.local.ds785w.bonjour", qos: .utility)
            let coordinator = BonjourBrowseCoordinator(queue: queue)
            coordinator.start(serviceTypes: ["_scanner._tcp", "_uscan._tcp", "_uscans._tcp"])

            queue.asyncAfter(deadline: .now() + max(0.8, timeoutSeconds)) {
                let finalTargets = coordinator.finish()
                continuation.resume(returning: finalTargets)
            }
        }
    }
}
