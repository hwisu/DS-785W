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

/// Lightweight HTTP/HTTPS eSCL (AirScan) client for zero-lock paper-loaded polling and driverless Wi-Fi scanning.
public final class ESCLClient: NSObject, URLSessionDelegate {
    public let host: String
    public let port: UInt16
    public let useHTTPS: Bool

    public init(host: String, port: UInt16 = 80, useHTTPS: Bool = false) {
        self.host = HybridDiscovery.sanitizeHost(host)
        self.port = port
        self.useHTTPS = useHTTPS
        super.init()
    }

    private lazy var session: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 6
        cfg.timeoutIntervalForResource = 120
        return URLSession(configuration: cfg, delegate: self, delegateQueue: nil)
    }()

    public func urlSession(
        _ session: URLSession,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        if challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
           let trust = challenge.protectionSpace.serverTrust {
            completionHandler(.useCredential, URLCredential(trust: trust))
        } else {
            completionHandler(.performDefaultHandling, nil)
        }
    }

    private func endpoint(_ path: String) -> URL {
        var comps = URLComponents()
        comps.scheme = useHTTPS ? "https" : "http"
        comps.host = host
        comps.port = Int(port)
        comps.path = path.hasPrefix("/") ? path : "/\(path)"
        return comps.url ?? URL(string: "http://127.0.0.1\(path)")!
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
            let (docData, docResp) = try await session.data(from: nextDocURL)
            guard let docHTTP = docResp as? HTTPURLResponse else { break }
            if docHTTP.statusCode == 404 {
                break // End of ADF batch per eSCL spec
            }
            if docHTTP.statusCode == 503 {
                try await Task.sleep(nanoseconds: 250_000_000)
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
        let pattern = "<(?:[A-Za-z0-9_]+:)?\(NSRegularExpression.escapedPattern(for: tag))>([^<]+)</(?:[A-Za-z0-9_]+:)?\(NSRegularExpression.escapedPattern(for: tag))>"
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
            let matchesDS785W = modelID.localizedCaseInsensitiveContains("02C2")
                || deviceID.localizedCaseInsensitiveContains("785")
                || displayName.localizedCaseInsensitiveContains("785")
            guard matchesDS785W, let rawIP = dev["ipAddress"] as? String else { continue }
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

        let mdnsTargets = await browseBonjour(timeoutSeconds: timeoutSeconds)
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

    /// Discovers connected DS-785W USB scanners directly via macOS IOKit (`0x04B8:0x01A3`),
    /// requiring zero Epson software or external frameworks.
    public static func discoverUSB() -> [ScannerConnectionTarget] {
        var rawList = [ds785w_usb_device_info_t](repeating: ds785w_usb_device_info_t(), count: 16)
        let count = Int(ds785w_usb_list_devices(
            DS785WConstants.vendorID,
            DS785WConstants.productID,
            &rawList,
            Int32(rawList.count)
        ))
        guard count > 0 else { return [] }
        var results: [ScannerConnectionTarget] = []
        results.reserveCapacity(count)
        for i in 0..<count {
            let item = rawList[i]
            let name = withUnsafeBytes(of: item.product_name) { buf -> String in
                let cStr = buf.bindMemory(to: CChar.self)
                return String(cString: cStr.baseAddress!)
            }
            let display = name.isEmpty ? DS785WConstants.modelName : name
            results.append(.usb(locationID: item.location_id, name: display))
        }
        return results
    }

    public static func isTCPPortOpen(host: String, port: UInt16, timeout: Double = 1.2) async -> Bool {
        guard let nwPort = NWEndpoint.Port(rawValue: port) else { return false }
        let conn = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: .tcp)
        return await withCheckedContinuation { continuation in
            let lock = NSLock()
            var finished = false
            let complete: (Bool) -> Void = { ok in
                lock.lock()
                defer { lock.unlock() }
                guard !finished else { return }
                finished = true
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
            final class BonjourCollector: NSObject, NetServiceBrowserDelegate, NetServiceDelegate {
                let scannerBrowser = NetServiceBrowser()
                let esclBrowser = NetServiceBrowser()
                var services: [NetService] = []
                var targets: [ScannerConnectionTarget] = []
                var seenHosts = Set<String>()

                func netServiceBrowser(_ browser: NetServiceBrowser, didFind service: NetService, moreComing: Bool) {
                    guard service.name.localizedCaseInsensitiveContains("785")
                            || service.name.localizedCaseInsensitiveContains("EPSON") else {
                        return
                    }
                    service.delegate = self
                    services.append(service)
                    service.resolve(withTimeout: 1.5)
                }

                func netServiceDidResolveAddress(_ sender: NetService) {
                    let resolvedHost = Self.extractPreferredIPv4(from: sender.addresses)
                        ?? sender.hostName.map { HybridDiscovery.sanitizeHost($0) }
                    guard let host = resolvedHost, !host.isEmpty else { return }
                    let key = host.lowercased()
                    guard !seenHosts.contains(key) else { return }
                    seenHosts.insert(key)

                    let esclPort: UInt16 = (sender.type.contains("_uscan") && sender.port > 0) ? UInt16(sender.port) : 80
                    let target = ScannerConnectionTarget.network(
                        host: host,
                        esciPort: DS785WConstants.esciNetworkPort,
                        esclPort: esclPort,
                        name: sender.name
                    )
                    if !targets.contains(target) {
                        targets.append(target)
                    }
                }

                private static func extractPreferredIPv4(from addresses: [Data]?) -> String? {
                    guard let addresses else { return nil }
                    var fallbackLinkLocal: String?
                    for data in addresses {
                        guard data.count >= MemoryLayout<sockaddr_in>.size else { continue }
                        let candidate: String? = data.withUnsafeBytes { rawBuf in
                            guard let base = rawBuf.baseAddress else { return nil }
                            let family = base.assumingMemoryBound(to: sockaddr.self).pointee.sa_family
                            guard family == sa_family_t(AF_INET) else { return nil }
                            var addr = base.assumingMemoryBound(to: sockaddr_in.self).pointee.sin_addr
                            var buf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
                            guard inet_ntop(AF_INET, &addr, &buf, socklen_t(INET_ADDRSTRLEN)) != nil else {
                                return nil
                            }
                            return String(cString: buf)
                        }
                        guard let ip = candidate, !ip.hasPrefix("127.") else { continue }
                        if ip.hasPrefix("169.254.") {
                            fallbackLinkLocal = fallbackLinkLocal ?? ip
                        } else {
                            return ip
                        }
                    }
                    return fallbackLinkLocal
                }
            }

            DispatchQueue.main.async {
                let collector = BonjourCollector()
                collector.scannerBrowser.delegate = collector
                collector.esclBrowser.delegate = collector
                collector.scannerBrowser.searchForServices(ofType: "_scanner._tcp.", inDomain: "local.")
                collector.esclBrowser.searchForServices(ofType: "_uscan._tcp.", inDomain: "local.")
                DispatchQueue.main.asyncAfter(deadline: .now() + timeoutSeconds) {
                    collector.scannerBrowser.stop()
                    collector.esclBrowser.stop()
                    continuation.resume(returning: collector.targets)
                }
            }
        }
    }
}
