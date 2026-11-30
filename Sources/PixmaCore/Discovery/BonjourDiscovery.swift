import Foundation
import Network
import Darwin

/// Discovers Canon / IPP / WSD printers on the local network using `Network.framework` (`NWBrowser`),
/// reading Bonjour TXT records (`mac`, `UUID`, `adminurl`, `rp`, `Color`, `Duplex`, `Scan`, `ty`),
/// detecting macOS Local Network Privacy denial (`kDNSServiceErr_PolicyDenied = -65570`),
/// and providing non-mDNS fallback discovery via the local ARP table (Canon MAC OUIs) and CUPS.
public final class BonjourDiscovery: @unchecked Sendable {
    private let serviceTypes = [
        "_ipp._tcp",
        "_ipps._tcp",
        "_scanner._tcp",
        "_canon-bjnp1._tcp",
        "_http._tcp",
        "_privet._tcp",
    ]
    private let queue = DispatchQueue(label: "com.pixmabar.discovery")
    private var browsers: [NWBrowser] = []
    private var printersByName: [String: DiscoveredPrinter] = [:]
    private let lock = NSLock()
    private var onChange: (@Sendable ([DiscoveredPrinter]) -> Void)?
    private var onPolicyDenied: (@Sendable () -> Void)?
    private let logger: ProtocolLogStore

    public init(logger: ProtocolLogStore = .shared) {
        self.logger = logger
    }

    public func start(
        onPolicyDenied: (@Sendable () -> Void)? = nil,
        onChange: @escaping @Sendable ([DiscoveredPrinter]) -> Void
    ) {
        stop()
        self.onChange = onChange
        self.onPolicyDenied = onPolicyDenied

        var created: [NWBrowser] = []
        for svcType in serviceTypes {
            let params = NWParameters()
            params.includePeerToPeer = false
            let descriptor = NWBrowser.Descriptor.bonjourWithTXTRecord(type: svcType, domain: "local.")
            let browser = NWBrowser(for: descriptor, using: params)

            browser.stateUpdateHandler = { [weak self] state in
                switch state {
                case .waiting(let err), .failed(let err):
                    if Self.isLocalNetworkNWError(err) {
                        self?.onPolicyDenied?()
                        Task {
                            await self?.logger.record(
                                kind: .mdns,
                                operation: "Bonjour \(svcType)",
                                endpoint: "local.",
                                startTime: Date(),
                                statusText: "Local Network Blocked",
                                isError: true,
                                details: "\(err)"
                            )
                        }
                    }
                default:
                    break
                }
            }

            browser.browseResultsChangedHandler = { [weak self] results, _ in
                self?.handleResults(results, serviceType: svcType)
            }
            browser.start(queue: queue)
            created.append(browser)
        }
        lock.lock()
        browsers = created
        lock.unlock()
    }

    public func stop() {
        lock.lock()
        let active = browsers
        browsers.removeAll()
        lock.unlock()
        for b in active {
            b.stateUpdateHandler = nil
            b.browseResultsChangedHandler = nil
            b.cancel()
        }
    }

    /// One-shot discovery helper (used by CLI and manual Refresh).
    public static func discoverOnce(timeoutSeconds: Double = 3.0) async -> [DiscoveredPrinter] {
        let engine = BonjourDiscovery()
        let box = DiscoveryBox()
        engine.start { list in
            box.set(list)
        }
        try? await Task.sleep(nanoseconds: UInt64(timeoutSeconds * 1_000_000_000))
        engine.stop()
        let mdnsFound = box.get().filter(\.hasValidNetworkAddress)
        if !mdnsFound.isEmpty { return mdnsFound }
        return discoverFromARPAndCUPS()
    }

    /// Non-mDNS fallback discovery: inspects macOS's local ARP table for Canon MAC OUIs
    /// (works even when mDNS multicast packets drop on Mesh Wi-Fi or the printer is in Wi-Fi power-save).
    public static func discoverFromARPAndCUPS() -> [DiscoveredPrinter] {
        // Common Canon Inc. IEEE OUI prefixes (colon-hex normalized to lowercase 2-digit octets)
        let canonOUIs: Set<String> = [
            "f4:a9:97", "00:1e:8f", "18:0c:ac", "88:87:17", "d8:49:2f",
            "c4:36:6c", "34:9f:7b", "00:bb:c1", "2c:9e:fc", "60:12:8b",
            "74:38:b7", "84:ba:3b", "9c:32:ce", "e4:fd:a1", "00:00:85",
            "d4:0b:1a", "c0:e8:62", "50:32:37", "ec:2e:98", "98:4b:e1",
        ]

        let arpOut = runReadOnlyProcess("/usr/sbin/arp", ["-an"]) ?? ""
        let cupsOut = runReadOnlyProcess("/usr/bin/lpstat", ["-v"]) ?? ""
        var cupsUUID: String = ""
        if let range = cupsOut.range(of: #"uuid=([0-9a-fA-F\-]+)"#, options: .regularExpression) {
            cupsUUID = String(cupsOut[range]).replacingOccurrences(of: "uuid=", with: "")
        }

        var found: [DiscoveredPrinter] = []
        var seenIPs: Set<String> = []

        for line in arpOut.components(separatedBy: .newlines) {
            guard let ipStart = line.range(of: "("),
                  let ipEnd = line.range(of: ")", range: ipStart.upperBound..<line.endIndex),
                  let atRange = line.range(of: " at ") else { continue }
            let ip = String(line[ipStart.upperBound..<ipEnd.lowerBound])
            guard !ip.hasPrefix("169.254."), !ip.hasSuffix(".255"), !seenIPs.contains(ip) else { continue }

            let afterAt = String(line[atRange.upperBound...])
            let rawMAC = afterAt.split(separator: " ").first.map(String.init) ?? ""
            guard rawMAC != "(incomplete)", rawMAC.contains(":") else { continue }

            let parts = rawMAC.split(separator: ":").map { p -> String in
                p.count == 1 ? "0\(p.lowercased())" : p.lowercased()
            }
            guard parts.count == 6 else { continue }
            let oui = "\(parts[0]):\(parts[1]):\(parts[2])"
            guard canonOUIs.contains(oui) else { continue }

            let normalizedMAC = parts.joined(separator: ":").uppercased()
            let macNoColon = parts.joined().lowercased()
            let matchesCups = !cupsUUID.isEmpty && cupsUUID.lowercased().hasSuffix(macNoColon)
            seenIPs.insert(ip)

            let canonHost = "\(parts[3])\(parts[4])\(parts[5])000000.local".uppercased().replacingOccurrences(of: ".LOCAL", with: ".local")
            let p = DiscoveredPrinter(
                name: "Canon MX490 series",
                model: "Canon MX490 series",
                host: canonHost,
                ipv4: ip,
                macAddress: normalizedMAC,
                uuid: matchesCups ? cupsUUID : "00000000-0000-1000-8000-\(macNoColon)",
                servicesFound: ["arp-canon"]
            )
            found.append(p)
        }
        return found
    }

    public static func isLocalNetworkNWError(_ error: NWError) -> Bool {
        switch error {
        case .dns(let dnsErr):
            return dnsErr == -65570 // kDNSServiceErr_PolicyDenied
        case .posix(let code):
            return code == .EPERM || code == .EHOSTUNREACH || code == .ENETUNREACH
        default:
            return "\(error)".contains("-65570") || "\(error)".localizedCaseInsensitiveContains("PolicyDenied")
        }
    }

    public static func isLocalNetworkBlockedError(_ error: Error) -> Bool {
        if let nwErr = error as? NWError, isLocalNetworkNWError(nwErr) { return true }
        let nsErr = error as NSError
        if nsErr.domain == NSPOSIXErrorDomain && (nsErr.code == 1 || nsErr.code == 65) { return true }
        // Apple TN3179: macOS Sequoia/Tahoe Local Network Privacy fails URLSession to local IPs
        // with NSURLErrorNotConnectedToInternet (-1009, "The Internet connection appears to be offline.")
        // or NSURLErrorCannotConnectToHost (-1004) with underlying POSIX EHOSTUNREACH/EPERM.
        if nsErr.domain == NSURLErrorDomain && nsErr.code == NSURLErrorNotConnectedToInternet {
            return true
        }
        if nsErr.domain == NSURLErrorDomain && nsErr.code == NSURLErrorCannotConnectToHost {
            if let underlying = nsErr.userInfo[NSUnderlyingErrorKey] as? NSError {
                if underlying.domain == NSPOSIXErrorDomain && (underlying.code == 1 || underlying.code == 65) {
                    return true
                }
            }
        }
        let desc = nsErr.localizedDescription.lowercased()
        return desc.contains("local network") || desc.contains("policy denied") || desc.contains("-65570")
    }

    private func handleResults(_ results: Set<NWBrowser.Result>, serviceType: String) {
        for result in results {
            guard case .service(let name, let type, _, _) = result.endpoint else { continue }
            var txtMap: [String: String] = [:]
            if case .bonjour(let txt) = result.metadata {
                txtMap = txt.dictionary
            }

            let isPrinterSvc = ["_ipp._tcp", "_ipps._tcp", "_scanner._tcp", "_canon-bjnp1._tcp"].contains(serviceType)
            let looksLikePrinter = isPrinterSvc
                || name.lowercased().contains("canon")
                || name.lowercased().contains("mx490")
                || name.lowercased().contains("pixma")
                || txtMap["type"] == "printer"
            guard looksLikePrinter else { continue }

            let extractedHost = Self.extractHost(from: txtMap)
            let resolvedIPs: (ipv4: String?, ipv6: String?) = if let extractedHost {
                Self.resolveIPs(hostname: extractedHost)
            } else {
                (nil, nil)
            }

            lock.lock()
            var printer = printersByName[name] ?? DiscoveredPrinter(
                name: name,
                model: txtMap["ty"] ?? txtMap["usb_MDL"] ?? name,
                host: extractedHost ?? "",
                ipv4: resolvedIPs.ipv4,
                ipv6: resolvedIPs.ipv6,
                macAddress: txtMap["mac"],
                uuid: txtMap["UUID"] ?? txtMap["uuid"] ?? ""
            )

            printer.servicesFound.insert(type)
            if let ty = txtMap["ty"], !ty.isEmpty { printer.model = ty }
            if let mac = txtMap["mac"], !mac.isEmpty { printer.macAddress = mac }
            if let uuid = txtMap["UUID"] ?? txtMap["uuid"], !uuid.isEmpty { printer.uuid = uuid }
            if let rp = txtMap["rp"], !rp.isEmpty { printer.ippResourcePath = rp }
            if let admin = txtMap["adminurl"], !admin.isEmpty { printer.adminURL = admin }
            if let color = txtMap["Color"] { printer.supportsColor = (color.uppercased() == "T") }
            if let duplex = txtMap["Duplex"] { printer.supportsDuplex = (duplex.uppercased() == "T") }
            if let scan = txtMap["Scan"] { printer.supportsScan = (scan.uppercased() == "T") }
            if let h = extractedHost, !h.isEmpty {
                printer.host = h
                if let v4 = resolvedIPs.ipv4 { printer.ipv4 = v4 }
                if let v6 = resolvedIPs.ipv6 { printer.ipv6 = v6 }
            }
            printersByName[name] = printer
            let snapshot = Array(printersByName.values)
                .filter(\.hasValidNetworkAddress)
                .sorted { $0.name < $1.name }
            let needsEndpointResolve = (printer.ipv4 == nil)
            lock.unlock()

            if printer.hasValidNetworkAddress {
                Task {
                    await logger.record(
                        kind: .mdns,
                        operation: "Found \(serviceType)",
                        endpoint: "\(name) (\(printer.preferredAddress))",
                        startTime: Date(),
                        statusText: "Active",
                        details: "MAC=\(printer.macAddress ?? "?")"
                    )
                }
            }

            if needsEndpointResolve {
                resolveViaConnection(endpoint: result.endpoint, serviceName: name)
            }
            if !snapshot.isEmpty {
                onChange?(snapshot)
            }
        }
    }

    private func resolveViaConnection(endpoint: NWEndpoint, serviceName: String) {
        let conn = NWConnection(to: endpoint, using: .tcp)
        conn.stateUpdateHandler = { [weak self] state in
            if case .ready = state {
                if let remote = conn.currentPath?.remoteEndpoint,
                   case .hostPort(let host, _) = remote {
                    let ipStr = Self.cleanHostString("\(host)")
                    self?.lock.lock()
                    if var p = self?.printersByName[serviceName] {
                        if ipStr.contains(":") {
                            p.ipv6 = ipStr
                        } else if !ipStr.isEmpty {
                            p.ipv4 = ipStr
                            if p.host.isEmpty { p.host = ipStr }
                        }
                        self?.printersByName[serviceName] = p
                        let snap = Array(self?.printersByName.values ?? [:].values)
                            .filter(\.hasValidNetworkAddress)
                            .sorted { $0.name < $1.name }
                        self?.lock.unlock()
                        if !snap.isEmpty {
                            self?.onChange?(snap)
                        }
                    } else {
                        self?.lock.unlock()
                    }
                }
                conn.cancel()
            } else if case .waiting(let err) = state {
                if Self.isLocalNetworkNWError(err) {
                    self?.onPolicyDenied?()
                }
            } else if case .failed(let err) = state {
                if Self.isLocalNetworkNWError(err) {
                    self?.onPolicyDenied?()
                }
                conn.cancel()
            }
        }
        conn.start(queue: queue)
    }

    private static func extractHost(from txt: [String: String]) -> String? {
        guard let admin = txt["adminurl"], let url = URL(string: admin), var h = url.host else {
            return nil
        }
        if h.hasSuffix(".") { h.removeLast() }
        guard !h.isEmpty, !h.contains(" ") else { return nil }
        return h
    }

    private static func cleanHostString(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: CharacterSet(charactersIn: "[]\" "))
        if let pct = trimmed.firstIndex(of: "%"), !trimmed.contains(":") {
            return String(trimmed[..<pct])
        }
        return trimmed
    }

    private static func runReadOnlyProcess(_ path: String, _ args: [String]) -> String? {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: path)
        proc.arguments = args
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = FileHandle.nullDevice
        do {
            try proc.run()
            proc.waitUntilExit()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            return String(data: data, encoding: .utf8)
        } catch {
            return nil
        }
    }

    public static func resolveIPs(hostname: String) -> (ipv4: String?, ipv6: String?) {
        guard !hostname.isEmpty, !hostname.contains(" ") else { return (nil, nil) }
        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_STREAM
        var res: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(hostname, nil, &hints, &res) == 0, let first = res else {
            return (nil, nil)
        }
        defer { freeaddrinfo(first) }

        var ipv4: String?
        var ipv6: String?
        var ptr: UnsafeMutablePointer<addrinfo>? = first
        while let current = ptr {
            var hostBuf = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(current.pointee.ai_addr, current.pointee.ai_addrlen, &hostBuf, socklen_t(hostBuf.count), nil, 0, NI_NUMERICHOST) == 0 {
                let bytes = hostBuf.prefix(while: { $0 != 0 }).map { UInt8(bitPattern: $0) }
                let addrStr = String(decoding: bytes, as: UTF8.self)
                if current.pointee.ai_family == AF_INET, ipv4 == nil {
                    ipv4 = addrStr
                } else if current.pointee.ai_family == AF_INET6, ipv6 == nil {
                    ipv6 = addrStr
                }
            }
            ptr = current.pointee.ai_next
        }
        return (ipv4, ipv6)
    }
}

private final class DiscoveryBox: @unchecked Sendable {
    private let lock = NSLock()
    private var list: [DiscoveredPrinter] = []
    func set(_ newList: [DiscoveredPrinter]) {
        lock.lock(); list = newList; lock.unlock()
    }
    func get() -> [DiscoveredPrinter] {
        lock.lock(); defer { lock.unlock() }; return list
    }
}
