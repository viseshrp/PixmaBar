import Foundation
import Network
import Darwin

/// Real-time hardware push event received from the Canon MX490 via WS-Eventing (`DeliveryModes/Push`).
public struct WSDPushEvent: Identifiable, Sendable, Hashable {
    public let id: UUID
    public let receivedAt: Date
    public let source: String          // "Print" or "Scan"
    public let action: String          // Short action name, e.g. "PrinterStatusSummaryEvent"
    public let state: String?          // e.g. "Idle", "Processing", "Stopped"
    public let stateReason: String?
    public let jobID: Int?
    public let jobState: String?
    public let summary: String
    public let rawXML: String

    public init(
        id: UUID = UUID(),
        receivedAt: Date = Date(),
        source: String,
        action: String,
        state: String? = nil,
        stateReason: String? = nil,
        jobID: Int? = nil,
        jobState: String? = nil,
        summary: String,
        rawXML: String
    ) {
        self.id = id
        self.receivedAt = receivedAt
        self.source = source
        self.action = action
        self.state = state
        self.stateReason = stateReason
        self.jobID = jobID
        self.jobState = jobState
        self.summary = summary
        self.rawXML = rawXML
    }
}

/// Subscribes to Canon MX490 WSD Print & WSD Scan hardware push notifications via WS-Eventing
/// (`http://schemas.xmlsoap.org/ws/2004/08/eventing/DeliveryModes/Push`) using a lightweight local
/// `NWListener` HTTP/1.1 callback endpoint on the Mac's LAN interface, with automatic lease renewal
/// and clean `wse:Unsubscribe` on teardown.
public final class WSDEventSubscriber: @unchecked Sendable {
    private struct ActiveLease: Sendable {
        let source: String
        let serviceURL: URL
        let identifier: String
    }

    private let session: URLSession
    private let logger: ProtocolLogStore
    private let queue = DispatchQueue(label: "com.pixmabar.wsdeventing")
    private let lock = NSLock()

    private var listener: NWListener?
    private var listeningPort: UInt16 = 0
    private var leases: [ActiveLease] = []
    private var renewTask: Task<Void, Never>?
    private var currentPrinter: DiscoveredPrinter?
    private var onEvent: (@Sendable (WSDPushEvent) -> Void)?
    private var onSubscriptionStateChanged: (@Sendable (Bool) -> Void)?

    public init(session: URLSession = LocalPrinterSession.shared.session, logger: ProtocolLogStore = .shared) {
        self.session = session
        self.logger = logger
    }

    /// Starts the local HTTP push receiver and subscribes to both WSD Print and WSD Scan events on the MX490.
    public func start(
        printer: DiscoveredPrinter,
        onSubscriptionStateChanged: @escaping @Sendable (Bool) -> Void,
        onEvent: @escaping @Sendable (WSDPushEvent) -> Void
    ) async {
        await stop()

        lock.withLock {
            self.currentPrinter = printer
            self.onEvent = onEvent
            self.onSubscriptionStateChanged = onSubscriptionStateChanged
        }

        guard let localIP = Self.localIPv4Address(matchingPeer: printer.preferredAddress) else {
            onSubscriptionStateChanged(false)
            return
        }

        guard let port = await startLocalHTTPListener() else {
            onSubscriptionStateChanged(false)
            return
        }

        let callbackURL = "http://\(localIP):\(port)/wsd-events"

        // Subscribe to WSD Print events
        let printActions = [
            "http://schemas.microsoft.com/windows/2006/08/wdp/print/PrinterStatusSummaryEvent",
            "http://schemas.microsoft.com/windows/2006/08/wdp/print/JobStatusEvent",
            "http://schemas.microsoft.com/windows/2006/08/wdp/print/PrinterElementsChangeEvent",
            "http://schemas.microsoft.com/windows/2006/08/wdp/print/PrinterStatusConditionEvent",
            "http://schemas.microsoft.com/windows/2006/08/wdp/print/PrinterStatusConditionClearedEvent",
        ].joined(separator: " ")

        // Subscribe to WSD Scan events
        let scanActions = [
            "http://schemas.microsoft.com/windows/2006/08/wdp/scan/ScannerStatusSummaryEvent",
            "http://schemas.microsoft.com/windows/2006/08/wdp/scan/JobStatusEvent",
            "http://schemas.microsoft.com/windows/2006/08/wdp/scan/ScannerElementsChangeEvent",
        ].joined(separator: " ")

        var active: [ActiveLease] = []
        if let printID = try? await subscribe(serviceURL: printer.effectiveWSDPrintURL, callbackURL: callbackURL, filterActions: printActions, label: "Print") {
            active.append(ActiveLease(source: "Print", serviceURL: printer.effectiveWSDPrintURL, identifier: printID))
        }
        if let scanID = try? await subscribe(serviceURL: printer.effectiveWSDScanURL, callbackURL: callbackURL, filterActions: scanActions, label: "Scan") {
            active.append(ActiveLease(source: "Scan", serviceURL: printer.effectiveWSDScanURL, identifier: scanID))
        }

        lock.withLock {
            self.leases = active
        }

        let isActive = !active.isEmpty
        onSubscriptionStateChanged(isActive)

        if isActive {
            startRenewalLoop(callbackURL: callbackURL, printActions: printActions, scanActions: scanActions)
        }
    }

    public func stop() async {
        renewTask?.cancel()
        renewTask = nil

        let (existingLeases, activeListener, stateCb): ([ActiveLease], NWListener?, (@Sendable (Bool) -> Void)?) = lock.withLock {
            let l = leases
            leases = []
            let lst = listener
            listener = nil
            listeningPort = 0
            return (l, lst, onSubscriptionStateChanged)
        }

        activeListener?.cancel()
        stateCb?(false)

        for lease in existingLeases {
            try? await unsubscribe(lease: lease)
        }
    }

    // MARK: - WS-Eventing SOAP Operations (Subscribe / Renew / Unsubscribe)

    private func subscribe(serviceURL: URL, callbackURL: String, filterActions: String, label: String) async throws -> String {
        let start = Date()
        let soap = """
        <?xml version="1.0" encoding="utf-8"?>
        <soap:Envelope xmlns:soap="http://www.w3.org/2003/05/soap-envelope"
                       xmlns:wsa="http://schemas.xmlsoap.org/ws/2004/08/addressing"
                       xmlns:wse="http://schemas.xmlsoap.org/ws/2004/08/eventing">
          <soap:Header>
            <wsa:To>\(serviceURL.absoluteString)</wsa:To>
            <wsa:Action>http://schemas.xmlsoap.org/ws/2004/08/eventing/Subscribe</wsa:Action>
            <wsa:MessageID>urn:uuid:\(UUID().uuidString.lowercased())</wsa:MessageID>
            <wsa:ReplyTo><wsa:Address>http://schemas.xmlsoap.org/ws/2004/08/addressing/role/anonymous</wsa:Address></wsa:ReplyTo>
          </soap:Header>
          <soap:Body>
            <wse:Subscribe>
              <wse:Delivery Mode="http://schemas.xmlsoap.org/ws/2004/08/eventing/DeliveryModes/Push">
                <wse:NotifyTo>
                  <wsa:Address>\(callbackURL)</wsa:Address>
                </wse:NotifyTo>
              </wse:Delivery>
              <wse:Expires>PT300S</wse:Expires>
              <wse:Filter Dialect="http://schemas.xmlsoap.org/ws/2006/02/devprof/Action">\(filterActions)</wse:Filter>
            </wse:Subscribe>
          </soap:Body>
        </soap:Envelope>
        """

        let xml = try await postEventingSOAP(url: serviceURL, soap: soap, operation: "WSD Subscribe (\(label))", start: start)
        guard let id = Self.extractXMLValue("Identifier", in: xml), !id.isEmpty else {
            throw WSDError.missingField("wse:Identifier")
        }
        return id
    }

    private func renew(lease: ActiveLease) async throws {
        let start = Date()
        let soap = """
        <?xml version="1.0" encoding="utf-8"?>
        <soap:Envelope xmlns:soap="http://www.w3.org/2003/05/soap-envelope"
                       xmlns:wsa="http://schemas.xmlsoap.org/ws/2004/08/addressing"
                       xmlns:wse="http://schemas.xmlsoap.org/ws/2004/08/eventing">
          <soap:Header>
            <wsa:To>\(lease.serviceURL.absoluteString)</wsa:To>
            <wsa:Action>http://schemas.xmlsoap.org/ws/2004/08/eventing/Renew</wsa:Action>
            <wsa:MessageID>urn:uuid:\(UUID().uuidString.lowercased())</wsa:MessageID>
            <wsa:ReplyTo><wsa:Address>http://schemas.xmlsoap.org/ws/2004/08/addressing/role/anonymous</wsa:Address></wsa:ReplyTo>
            <wse:Identifier>\(lease.identifier)</wse:Identifier>
          </soap:Header>
          <soap:Body>
            <wse:Renew>
              <wse:Expires>PT300S</wse:Expires>
            </wse:Renew>
          </soap:Body>
        </soap:Envelope>
        """
        _ = try await postEventingSOAP(url: lease.serviceURL, soap: soap, operation: "WSD Renew (\(lease.source))", start: start)
    }

    private func unsubscribe(lease: ActiveLease) async throws {
        let start = Date()
        let soap = """
        <?xml version="1.0" encoding="utf-8"?>
        <soap:Envelope xmlns:soap="http://www.w3.org/2003/05/soap-envelope"
                       xmlns:wsa="http://schemas.xmlsoap.org/ws/2004/08/addressing"
                       xmlns:wse="http://schemas.xmlsoap.org/ws/2004/08/eventing">
          <soap:Header>
            <wsa:To>\(lease.serviceURL.absoluteString)</wsa:To>
            <wsa:Action>http://schemas.xmlsoap.org/ws/2004/08/eventing/Unsubscribe</wsa:Action>
            <wsa:MessageID>urn:uuid:\(UUID().uuidString.lowercased())</wsa:MessageID>
            <wsa:ReplyTo><wsa:Address>http://schemas.xmlsoap.org/ws/2004/08/addressing/role/anonymous</wsa:Address></wsa:ReplyTo>
            <wse:Identifier>\(lease.identifier)</wse:Identifier>
          </soap:Header>
          <soap:Body>
            <wse:Unsubscribe/>
          </soap:Body>
        </soap:Envelope>
        """
        _ = try await postEventingSOAP(url: lease.serviceURL, soap: soap, operation: "WSD Unsubscribe (\(lease.source))", start: start)
    }

    private func postEventingSOAP(url: URL, soap: String, operation: String, start: Date) async throws -> String {
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/soap+xml; charset=utf-8", forHTTPHeaderField: "Content-Type")
        req.setValue("close", forHTTPHeaderField: "Connection")
        req.httpBody = Data(soap.utf8)
        req.timeoutInterval = 8

        let (data, resp) = try await session.data(for: req)
        let status = (resp as? HTTPURLResponse)?.statusCode ?? -1
        let text = String(data: data, encoding: .utf8) ?? ""
        await logger.record(
            kind: .wsd,
            operation: operation,
            endpoint: url.absoluteString,
            startTime: start,
            statusText: "HTTP \(status)",
            isError: !(200...299).contains(status),
            details: "\(data.count) B"
        )
        guard (200...299).contains(status) else {
            throw WSDError.httpError(status, HTTPURLResponse.localizedString(forStatusCode: status))
        }
        return text
    }

    private func startRenewalLoop(callbackURL: String, printActions: String, scanActions: String) {
        renewTask?.cancel()
        renewTask = Task { [weak self] in
            while !Task.isCancelled {
                // Renew every 240s (before the 300s lease expires)
                try? await Task.sleep(nanoseconds: 240_000_000_000)
                guard !Task.isCancelled, let self else { break }
                let (currentLeases, hasPrinter): ([ActiveLease], Bool) = self.lock.withLock {
                    (self.leases, self.currentPrinter != nil)
                }

                var renewed: [ActiveLease] = []
                for lease in currentLeases {
                    do {
                        try await self.renew(lease: lease)
                        renewed.append(lease)
                    } catch {
                        // Re-subscribe cleanly if the printer rebooted or dropped the lease
                        if hasPrinter {
                            let actions = lease.source == "Print" ? printActions : scanActions
                            if let newID = try? await self.subscribe(serviceURL: lease.serviceURL, callbackURL: callbackURL, filterActions: actions, label: lease.source) {
                                renewed.append(ActiveLease(source: lease.source, serviceURL: lease.serviceURL, identifier: newID))
                            }
                        }
                    }
                }
                let cb: (@Sendable (Bool) -> Void)? = self.lock.withLock {
                    self.leases = renewed
                    return self.onSubscriptionStateChanged
                }
                cb?(!renewed.isEmpty)
            }
        }
    }

    // MARK: - Local HTTP/1.1 Push Receiver (Network.framework NWListener)

    private func startLocalHTTPListener() async -> UInt16? {
        do {
            let params = NWParameters.tcp
            params.allowLocalEndpointReuse = true
            let newListener = try NWListener(using: params, on: .any)
            let readyGate = ListenerReadyGate()

            newListener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    readyGate.resume(port: newListener.port?.rawValue)
                case .failed, .cancelled:
                    readyGate.resume(port: nil)
                default:
                    break
                }
            }

            newListener.newConnectionHandler = { [weak self] conn in
                self?.handleIncomingHTTPConnection(conn)
            }

            newListener.start(queue: queue)

            let port = await withCheckedContinuation { (cont: CheckedContinuation<UInt16?, Never>) in
                readyGate.attach(cont)
            }
            guard let port, port > 0 else {
                newListener.cancel()
                return nil
            }
            lock.withLock {
                self.listener = newListener
                self.listeningPort = port
            }
            return port
        } catch {
            return nil
        }
    }

    private func handleIncomingHTTPConnection(_ conn: NWConnection) {
        let buffer = HTTPConnectionBuffer()
        conn.stateUpdateHandler = { [weak self] state in
            if case .ready = state {
                self?.receiveChunk(conn: conn, buffer: buffer)
            } else if case .failed = state {
                conn.cancel()
            }
        }
        conn.start(queue: queue)
    }

    private func receiveChunk(conn: NWConnection, buffer: HTTPConnectionBuffer) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            guard let self else {
                conn.cancel()
                return
            }
            if let data, !data.isEmpty {
                buffer.append(data)
            }
            if let bodyXML = buffer.extractCompleteHTTPBody() ?? (isComplete ? buffer.extractBestEffortBody() : nil) {
                let response = Data("HTTP/1.1 202 Accepted\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8)
                conn.send(content: response, completion: .contentProcessed { _ in
                    conn.cancel()
                })
                if !bodyXML.isEmpty {
                    let event = Self.parsePushSOAPEvent(bodyXML)
                    self.lock.lock()
                    let cb = self.onEvent
                    self.lock.unlock()
                    Task {
                        await self.logger.record(
                            kind: .wsd,
                            operation: "PUSH \(event.action)",
                            endpoint: "local://wsd-events",
                            startTime: event.receivedAt,
                            statusText: event.state ?? event.jobState ?? "Event",
                            details: event.summary
                        )
                    }
                    cb?(event)
                }
                return
            }
            if isComplete || error != nil {
                conn.cancel()
                return
            }
            self.receiveChunk(conn: conn, buffer: buffer)
        }
    }

    // MARK: - Push Event Parser & Local LAN IP Helper

    public static func parsePushSOAPEvent(_ xml: String) -> WSDPushEvent {
        let rawAction = extractXMLValue("Action", in: xml) ?? "WSDEvent"
        let shortAction = rawAction.components(separatedBy: "/").last ?? rawAction
        let isScan = rawAction.localizedCaseInsensitiveContains("scan") || xml.contains("wscn:")
        let source = isScan ? "Scan" : "Print"

        let state = extractXMLValue("PrinterState", in: xml)
            ?? extractXMLValue("ScannerState", in: xml)
            ?? extractXMLValue("State", in: xml)
        let reason = extractXMLValue("PrinterPrimaryStateReason", in: xml)
            ?? extractXMLValue("ScannerStateReason", in: xml)
            ?? extractXMLValue("StateReason", in: xml)
        let jobID = extractXMLValue("JobId", in: xml).flatMap(Int.init)
        let jobState = extractXMLValue("JobState", in: xml)

        var parts: [String] = []
        if let state { parts.append(state) }
        if let reason, reason != "None" { parts.append(reason) }
        if let jobID { parts.append("Job #\(jobID)") }
        if let jobState { parts.append(jobState) }
        let summary = parts.isEmpty ? shortAction : parts.joined(separator: " · ")

        return WSDPushEvent(
            source: source,
            action: shortAction,
            state: state,
            stateReason: reason,
            jobID: jobID,
            jobState: jobState,
            summary: summary,
            rawXML: xml
        )
    }

    public static func extractXMLValue(_ localTag: String, in xml: String) -> String? {
        let pattern = "<(?:[A-Za-z0-9_\\-]+:)?\(NSRegularExpression.escapedPattern(for: localTag))\\b[^>]*>([^<]*)</(?:[A-Za-z0-9_\\-]+:)?\(NSRegularExpression.escapedPattern(for: localTag))>"
        guard let regex = try? NSRegularExpression(pattern: pattern, options: []),
              let match = regex.firstMatch(in: xml, range: NSRange(xml.startIndex..., in: xml)),
              let range = Range(match.range(at: 1), in: xml) else {
            return nil
        }
        return String(xml[range]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Finds the Mac's active LAN IPv4 address matching the printer's subnet (e.g. `192.168.1.20` for `192.168.1.50`).
    public static func localIPv4Address(matchingPeer peerIP: String) -> String? {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return nil }
        defer { freeifaddrs(first) }

        let peerPrefix = peerIP.split(separator: ".").prefix(2).joined(separator: ".")
        var fallbackIP: String?

        var ptr: UnsafeMutablePointer<ifaddrs>? = first
        while let current = ptr {
            let flags = Int32(current.pointee.ifa_flags)
            let isUp = (flags & IFF_UP) != 0 && (flags & IFF_RUNNING) != 0
            let isLoopback = (flags & IFF_LOOPBACK) != 0
            if isUp && !isLoopback, let addr = current.pointee.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET) {
                var hostBuf = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                if getnameinfo(addr, socklen_t(addr.pointee.sa_len), &hostBuf, socklen_t(hostBuf.count), nil, 0, NI_NUMERICHOST) == 0 {
                    let bytes = hostBuf.prefix(while: { $0 != 0 }).map { UInt8(bitPattern: $0) }
                    let ip = String(decoding: bytes, as: UTF8.self)
                    if !ip.hasPrefix("169.254.") {
                        if !peerPrefix.isEmpty && ip.hasPrefix(peerPrefix + ".") {
                            return ip
                        }
                        if fallbackIP == nil {
                            fallbackIP = ip
                        }
                    }
                }
            }
            ptr = current.pointee.ifa_next
        }
        return fallbackIP
    }
}

private final class ListenerReadyGate: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<UInt16?, Never>?
    private var resolvedPort: UInt16?? = nil

    func attach(_ cont: CheckedContinuation<UInt16?, Never>) {
        lock.lock()
        if let port = resolvedPort {
            lock.unlock()
            cont.resume(returning: port)
        } else {
            continuation = cont
            lock.unlock()
        }
    }

    func resume(port: UInt16?) {
        lock.lock()
        guard resolvedPort == nil else {
            lock.unlock()
            return
        }
        resolvedPort = port
        let cont = continuation
        continuation = nil
        lock.unlock()
        cont?.resume(returning: port)
    }
}

private final class HTTPConnectionBuffer: @unchecked Sendable {
    private var raw = Data()

    func append(_ data: Data) {
        raw.append(data)
    }

    func extractCompleteHTTPBody() -> String? {
        let sep = Data("\r\n\r\n".utf8)
        guard let headerEnd = raw.range(of: sep) else { return nil }
        let headerData = raw[..<headerEnd.lowerBound]
        let headerStr = String(data: headerData, encoding: .utf8) ?? ""
        let bodyData = raw[headerEnd.upperBound...]

        var contentLength: Int?
        for line in headerStr.components(separatedBy: "\r\n") {
            let lower = line.lowercased()
            if lower.hasPrefix("content-length:") {
                contentLength = Int(line.dropFirst("content-length:".count).trimmingCharacters(in: .whitespaces))
            }
        }

        if let len = contentLength {
            guard bodyData.count >= len else { return nil }
            let slice = bodyData.prefix(len)
            return String(data: slice, encoding: .utf8) ?? ""
        }

        // Handle chunked or body-delimited SOAP envelopes
        let bodyStr = String(data: bodyData, encoding: .utf8) ?? ""
        if bodyStr.contains("</soap:Envelope>") || bodyStr.contains("</s:Envelope>") || bodyStr.contains("</Envelope>") {
            return bodyStr
        }
        return nil
    }

    func extractBestEffortBody() -> String {
        let sep = Data("\r\n\r\n".utf8)
        if let headerEnd = raw.range(of: sep) {
            return String(data: raw[headerEnd.upperBound...], encoding: .utf8) ?? ""
        }
        return String(data: raw, encoding: .utf8) ?? ""
    }
}
