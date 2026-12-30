import Foundation
import Network

public enum WSDError: Error, LocalizedError, Sendable {
    case discoveryTimeout
    case soapFault(code: String, reason: String)
    case scannerNotAcceptingJobs(String)
    case missingField(String)
    case noImagesAvailable
    case invalidMTOM(String)
    case httpError(Int, String)

    public var errorDescription: String? {
        switch self {
        case .discoveryTimeout: return "WS-Discovery UDP 3702 probe timed out"
        case .soapFault(let code, let reason): return "WSD SOAP Fault (\(code)): \(reason)"
        case .scannerNotAcceptingJobs(let reason): return "Scanner busy / not accepting jobs: \(reason)"
        case .missingField(let f): return "Missing expected WSD XML field: \(f)"
        case .noImagesAvailable: return "No more scanned pages available from ADF"
        case .invalidMTOM(let m): return "Invalid WSD MTOM multipart payload: \(m)"
        case .httpError(let c, let m): return "WSD HTTP \(c): \(m)"
        }
    }
}

public struct WSDResolvedEndpoints: Sendable, Codable, Hashable {
    public var deviceUUID: String
    public var metadataURL: String
    public var friendlyName: String
    public var firmwareVersion: String
    public var printServiceURL: String?
    public var scanServiceURL: String?
    public var faxServiceURL: String?
}

public struct WSDScanTicketValidation: Sendable, Hashable {
    public var validTicket: Bool
    public var pixelsPerLine: Int
    public var numberOfLines: Int
    public var clientWarnings: [String]
}

public struct WSDScanJobHandle: Sendable, Hashable {
    public var jobID: Int
    public var jobToken: String
    public var pixelsPerLine: Int
    public var numberOfLines: Int
}

public struct WSDClient: Sendable {
    private let session: URLSession
    private let logger: ProtocolLogStore

    public init(session: URLSession = LocalPrinterSession.shared.session, logger: ProtocolLogStore = .shared) {
        self.session = session
        self.logger = logger
    }

    // MARK: - 1. WS-Discovery (UDP 3702) & WS-Transfer Get

    public func probeAndResolveEndpoints(host: String) async throws -> WSDResolvedEndpoints {
        let start = Date()
        let probeXML = """
        <?xml version="1.0" encoding="utf-8"?>
        <soap:Envelope xmlns:soap="http://www.w3.org/2003/05/soap-envelope"
                       xmlns:wsa="http://schemas.xmlsoap.org/ws/2004/08/addressing"
                       xmlns:wsd="http://schemas.xmlsoap.org/ws/2005/04/discovery">
          <soap:Header>
            <wsa:To>urn:schemas-xmlsoap-org:ws:2005:04/discovery</wsa:To>
            <wsa:Action>http://schemas.xmlsoap.org/ws/2005/04/discovery/Probe</wsa:Action>
            <wsa:MessageID>urn:uuid:\(UUID().uuidString.lowercased())</wsa:MessageID>
          </soap:Header>
          <soap:Body><wsd:Probe/></soap:Body>
        </soap:Envelope>
        """
        let replyData = try await sendUDPProbe(host: host, port: 3702, payload: Data(probeXML.utf8), timeoutSeconds: 4.0)
        let replyXML = String(data: replyData, encoding: .utf8) ?? ""
        let (deviceUUID, xaddr) = try Self.parseProbeMatches(replyXML)

        await logger.record(
            kind: .wsd, operation: "WS-Discovery Probe", endpoint: "udp://\(host):3702",
            startTime: start, statusText: "OK", details: xaddr
        )

        // CRITICAL MX490 rule: <wsa:To> MUST be the urn:uuid:... EndpointReference Address!
        let transferBody = """
        <?xml version="1.0" encoding="utf-8"?>
        <soap:Envelope xmlns:soap="http://www.w3.org/2003/05/soap-envelope"
                       xmlns:wsa="http://schemas.xmlsoap.org/ws/2004/08/addressing"
                       xmlns:wsx="http://schemas.xmlsoap.org/ws/2004/09/mex">
          <soap:Header>
            <wsa:To>\(deviceUUID)</wsa:To>
            <wsa:Action>http://schemas.xmlsoap.org/ws/2004/09/transfer/Get</wsa:Action>
            <wsa:MessageID>urn:uuid:\(UUID().uuidString.lowercased())</wsa:MessageID>
            <wsa:ReplyTo><wsa:Address>http://schemas.xmlsoap.org/ws/2004/08/addressing/role/anonymous</wsa:Address></wsa:ReplyTo>
          </soap:Header>
          <soap:Body/>
        </soap:Envelope>
        """
        guard let metaURL = URL(string: xaddr) else {
            throw WSDError.missingField("Valid XAddrs URL")
        }
        let (_, metaData) = try await postRawSOAP(url: metaURL, operationName: "WS-Transfer Get", xml: transferBody)
        let metaXML = String(data: metaData, encoding: .utf8) ?? ""
        return Self.parseTransferMetadata(metaXML, deviceUUID: deviceUUID, metadataURL: xaddr)
    }

    // MARK: - 2. WSD Scan Operations (scanservice.cgi)

    public func getScannerElements(printer: DiscoveredPrinter) async throws -> ScannerCapabilities {
        let body = """
        <wscn:GetScannerElementsRequest>
          <wscn:RequestedElements>
            <wscn:Name>wscn:ScannerDescription</wscn:Name>
            <wscn:Name>wscn:ScannerConfiguration</wscn:Name>
            <wscn:Name>wscn:ScannerStatus</wscn:Name>
            <wscn:Name>wscn:DefaultScanTicket</wscn:Name>
          </wscn:RequestedElements>
        </wscn:GetScannerElementsRequest>
        """
        let (http, data) = try await postSOAP(
            url: printer.effectiveWSDScanURL,
            action: "http://schemas.microsoft.com/windows/2006/08/wdp/scan/GetScannerElements",
            operationName: "WSD GetScannerElements",
            bodyXML: body
        )
        let xml = String(data: data, encoding: .utf8) ?? ""
        try Self.throwIfFault(xml)
        guard (200...299).contains(http.statusCode) else {
            throw WSDError.httpError(http.statusCode, HTTPURLResponse.localizedString(forStatusCode: http.statusCode))
        }
        return Self.parseScannerElements(xml)
    }

    public func validateScanTicket(
        printer: DiscoveredPrinter,
        settings: ScanJobSettings,
        capabilities: ScannerCapabilities = .mx490Default
    ) async throws -> WSDScanTicketValidation {
        var warnings: [String] = []
        let region = settings.clampedRegion(using: capabilities)
        if settings.regionPreset == .custom &&
           (region.x != settings.xOffsetThousandths || region.y != settings.yOffsetThousandths ||
            region.w != settings.widthThousandths || region.h != settings.heightThousandths) {
            warnings.append("Scan region clamped to hardware bounds (\(region.w)×\(region.h) mil).")
        }
        if settings.postColorMode != .photo {
            warnings.append("Hardware scans in RGB24 EXIF/JPEG; \(settings.postColorMode.rawValue) filter (level \(settings.filterIntensity)/5) will be applied via CoreImage post-scan.")
        }

        let ticketXML = Self.buildScanTicketXML(settings: settings, capabilities: capabilities, jobName: "PixmaBarValidate")
        let body = "<wscn:ValidateScanTicketRequest>\(ticketXML)</wscn:ValidateScanTicketRequest>"
        let (http, data) = try await postSOAP(
            url: printer.effectiveWSDScanURL,
            action: "http://schemas.microsoft.com/windows/2006/08/wdp/scan/ValidateScanTicket",
            operationName: "WSD ValidateScanTicket",
            bodyXML: body
        )
        let xml = String(data: data, encoding: .utf8) ?? ""
        try Self.throwIfFault(xml)
        guard (200...299).contains(http.statusCode) else {
            throw WSDError.httpError(http.statusCode, HTTPURLResponse.localizedString(forStatusCode: http.statusCode))
        }
        let valid = (Self.firstTagValue("wscn:ValidTicket", in: xml) ?? "false").lowercased() == "true"
        let ppl = Int(Self.firstTagValue("wscn:PixelsPerLine", in: xml) ?? "0") ?? 0
        let nol = Int(Self.firstTagValue("wscn:NumberOfLines", in: xml) ?? "0") ?? 0
        return WSDScanTicketValidation(validTicket: valid, pixelsPerLine: ppl, numberOfLines: nol, clientWarnings: warnings)
    }

    public func createScanJob(
        printer: DiscoveredPrinter,
        settings: ScanJobSettings,
        capabilities: ScannerCapabilities = .mx490Default
    ) async throws -> WSDScanJobHandle {
        let ticketXML = Self.buildScanTicketXML(settings: settings, capabilities: capabilities, jobName: "PixmaBarScan")
        let body = "<wscn:CreateScanJobRequest>\(ticketXML)</wscn:CreateScanJobRequest>"
        let (http, data) = try await postSOAP(
            url: printer.effectiveWSDScanURL,
            action: "http://schemas.microsoft.com/windows/2006/08/wdp/scan/CreateScanJob",
            operationName: "WSD CreateScanJob",
            bodyXML: body,
            timeout: 30
        )
        let xml = String(data: data, encoding: .utf8) ?? ""
        try Self.throwIfFault(xml)
        guard (200...299).contains(http.statusCode) else {
            throw WSDError.httpError(http.statusCode, HTTPURLResponse.localizedString(forStatusCode: http.statusCode))
        }
        guard let jobIDStr = Self.firstTagValue("wscn:JobId", in: xml),
              let jobID = Int(jobIDStr),
              let token = Self.firstTagValue("wscn:JobToken", in: xml) else {
            throw WSDError.missingField("JobId/JobToken in CreateScanJobResponse")
        }
        let ppl = Int(Self.firstTagValue("wscn:PixelsPerLine", in: xml) ?? "0") ?? 0
        let nol = Int(Self.firstTagValue("wscn:NumberOfLines", in: xml) ?? "0") ?? 0
        return WSDScanJobHandle(jobID: jobID, jobToken: token, pixelsPerLine: ppl, numberOfLines: nol)
    }

    /// Retrieves one scanned EXIF/JPEG image via MTOM `multipart/related`.
    /// For multi-page ADF scans, call repeatedly until `WSDError.noImagesAvailable` is thrown.
    public func retrieveImage(
        printer: DiscoveredPrinter,
        jobID: Int,
        jobToken: String,
        documentName: String = "scan.jpg"
    ) async throws -> Data {
        let safeDocName = Self.xmlEscape(documentName)
        let body = """
        <wscn:RetrieveImageRequest>
          <wscn:JobId>\(jobID)</wscn:JobId>
          <wscn:JobToken>\(Self.xmlEscape(jobToken))</wscn:JobToken>
          <wscn:DocumentDescription>
            <wscn:DocumentName>\(safeDocName)</wscn:DocumentName>
          </wscn:DocumentDescription>
        </wscn:RetrieveImageRequest>
        """
        let (http, data) = try await postSOAP(
            url: printer.effectiveWSDScanURL,
            action: "http://schemas.microsoft.com/windows/2006/08/wdp/scan/RetrieveImage",
            operationName: "WSD RetrieveImage(#\(jobID))",
            bodyXML: body,
            timeout: 120
        )
        let contentType = http.value(forHTTPHeaderField: "Content-Type") ?? ""
        if (200...299).contains(http.statusCode), contentType.lowercased().contains("multipart/related") {
            return try Self.extractBinaryFromMTOM(data: data, contentTypeHeader: contentType)
        }
        // Check if SOAP fault (e.g. ClientErrorNoImagesAvailable when ADF empties)
        let xml = String(data: data, encoding: .utf8) ?? ""
        try Self.throwIfFault(xml)
        guard (200...299).contains(http.statusCode) else {
            throw WSDError.httpError(http.statusCode, HTTPURLResponse.localizedString(forStatusCode: http.statusCode))
        }
        // Fallback: look for raw JPEG SOI/EOI markers directly
        if let jpeg = Self.extractEmbeddedJPEG(from: data) {
            return jpeg
        }
        throw WSDError.invalidMTOM("Expected multipart/related JPEG, got \(contentType)")
    }

    public func cancelScanJob(printer: DiscoveredPrinter, jobID: Int) async throws {
        let body = "<wscn:CancelJobRequest><wscn:JobId>\(jobID)</wscn:JobId></wscn:CancelJobRequest>"
        _ = try await postSOAP(
            url: printer.effectiveWSDScanURL,
            action: "http://schemas.microsoft.com/windows/2006/08/wdp/scan/CancelJob",
            operationName: "WSD CancelScanJob(#\(jobID))",
            bodyXML: body
        )
    }

    // MARK: - 3. WSD Print v2.0 & WSD Fax (Read-Only Telemetry)

    public func getPrintDeviceCapabilitiesXML(printer: DiscoveredPrinter) async throws -> String {
        let body = """
        <wprt20:GetPrintDeviceCapabilitiesRequest>
          <wprt20:PrintDeviceCapabilitiesFormat>application/vnd.ms-PrintDeviceCapabilities+xml</wprt20:PrintDeviceCapabilitiesFormat>
        </wprt20:GetPrintDeviceCapabilitiesRequest>
        """
        let (http, data) = try await postSOAP(
            url: printer.effectiveWSDPrintURL,
            action: "http://schemas.microsoft.com/windows/2014/04/wdp/printV20/GetPrintDeviceCapabilities",
            operationName: "WSD GetPrintDeviceCapabilities",
            bodyXML: body
        )
        let ct = http.value(forHTTPHeaderField: "Content-Type") ?? ""
        if ct.lowercased().contains("multipart/related"),
           let xmlData = try? Self.extractBinaryFromMTOM(data: data, contentTypeHeader: ct, preferJPEG: false),
           let xmlStr = String(data: xmlData, encoding: .utf8) {
            return xmlStr
        }
        let raw = String(data: data, encoding: .utf8) ?? ""
        if let start = raw.range(of: "<PrintDeviceCapabilities"),
           let end = raw.range(of: "</PrintDeviceCapabilities>") {
            return String(raw[start.lowerBound..<end.upperBound])
        }
        return raw
    }

    public func getFaxStatus(printer: DiscoveredPrinter) async throws -> String {
        let body = """
        <wprt:GetPrinterElementsRequest>
          <wprt:RequestedElements>
            <wprt:Name>wprt:PrinterStatus</wprt:Name>
          </wprt:RequestedElements>
        </wprt:GetPrinterElementsRequest>
        """
        let (_, data) = try await postSOAP(
            url: printer.effectiveWSDFaxURL,
            action: "http://schemas.microsoft.com/windows/2006/08/wdp/print/GetPrinterElements",
            operationName: "WSD Fax GetPrinterElements",
            bodyXML: body
        )
        let xml = String(data: data, encoding: .utf8) ?? ""
        try Self.throwIfFault(xml)
        let state = Self.firstTagValue("wprt:PrinterState", in: xml) ?? "Unknown"
        let reason = Self.firstTagValue("wprt:PrinterPrimaryStateReason", in: xml) ?? "None"
        return reason == "None" ? state : "\(state) (\(reason))"
    }

    // MARK: - Pure XML & MTOM Parsers (Unit-Testable)

    public static func parseProbeMatches(_ xml: String) throws -> (uuid: String, xaddr: String) {
        guard let uuid = firstTagValue("wsa:Address", in: xml),
              let xaddr = firstTagValue("wsdisco:XAddrs", in: xml)?.split(separator: " ").first.map(String.init) else {
            throw WSDError.missingField("wsa:Address or wsdisco:XAddrs in ProbeMatches")
        }
        return (uuid, xaddr)
    }

    public static func parseTransferMetadata(_ xml: String, deviceUUID: String, metadataURL: String) -> WSDResolvedEndpoints {
        let friendly = firstTagValue("wsdp:FriendlyName", in: xml) ?? "Canon MX490 series"
        let fw = firstTagValue("wsdp:FirmwareVersion", in: xml) ?? "4.030"

        var printURL: String?
        var scanURL: String?
        var faxURL: String?

        // Split by <wsdp:Hosted> sections
        let hostedSections = xml.components(separatedBy: "<wsdp:Hosted>")
        for sec in hostedSections.dropFirst() {
            let addr = firstTagValue("wsa:Address", in: sec)
            let serviceId = firstTagValue("wsdp:ServiceId", in: sec) ?? ""
            let types = firstTagValue("wsdp:Types", in: sec) ?? ""
            if types.contains("ScannerServiceType") || serviceId.contains("Scanner") {
                scanURL = addr
            } else if serviceId.contains("Fax") || (addr?.contains("faxservice") == true) {
                faxURL = addr
            } else if types.contains("PrinterServiceType") || serviceId.contains("Printer") {
                printURL = addr
            }
        }

        return WSDResolvedEndpoints(
            deviceUUID: deviceUUID,
            metadataURL: metadataURL,
            friendlyName: friendly,
            firmwareVersion: fw,
            printServiceURL: printURL,
            scanServiceURL: scanURL,
            faxServiceURL: faxURL
        )
    }

    public static func parseScannerElements(_ xml: String) -> ScannerCapabilities {
        var caps = ScannerCapabilities.mx490Default
        if let name = firstTagValue("wscn:ScannerName", in: xml) { caps.scannerName = name }
        if let state = firstTagValue("wscn:ScannerState", in: xml) { caps.state = state }
        if let reason = firstTagValue("wscn:ScannerStateReason", in: xml) { caps.stateReason = reason }

        let formats = allTagValues("wscn:FormatValue", in: xml)
        if !formats.isEmpty { caps.formatsSupported = formats }
        let contents = allTagValues("wscn:ContentTypeValue", in: xml)
        if !contents.isEmpty { caps.contentTypesSupported = contents }

        if let platen = sliceSection("wscn:Platen", in: xml) {
            if let resSec = sliceSection("wscn:PlatenResolutions", in: platen) {
                let ws = allTagValues("wscn:Width", in: resSec).compactMap(Int.init)
                if !ws.isEmpty { caps.platenResolutions = Array(Set(ws)).sorted() }
            }
            if let minSec = sliceSection("wscn:PlatenMinimumSize", in: platen) {
                caps.platenMinWidth = Int(firstTagValue("wscn:Width", in: minSec) ?? "") ?? caps.platenMinWidth
                caps.platenMinHeight = Int(firstTagValue("wscn:Height", in: minSec) ?? "") ?? caps.platenMinHeight
            }
            if let maxSec = sliceSection("wscn:PlatenMaximumSize", in: platen) {
                caps.platenMaxWidth = Int(firstTagValue("wscn:Width", in: maxSec) ?? "") ?? caps.platenMaxWidth
                caps.platenMaxHeight = Int(firstTagValue("wscn:Height", in: maxSec) ?? "") ?? caps.platenMaxHeight
            }
        }

        if let adf = sliceSection("wscn:ADF", in: xml) {
            caps.adfSupported = true
            caps.adfDuplex = (firstTagValue("wscn:ADFSupportsDuplex", in: adf)?.lowercased() == "true")
            if let resSec = sliceSection("wscn:ADFResolutions", in: adf) {
                let ws = allTagValues("wscn:Width", in: resSec).compactMap(Int.init)
                if !ws.isEmpty { caps.adfResolutions = Array(Set(ws)).sorted() }
            }
            if let minSec = sliceSection("wscn:ADFMinimumSize", in: adf) {
                caps.adfMinWidth = Int(firstTagValue("wscn:Width", in: minSec) ?? "") ?? caps.adfMinWidth
                caps.adfMinHeight = Int(firstTagValue("wscn:Height", in: minSec) ?? "") ?? caps.adfMinHeight
            }
            if let maxSec = sliceSection("wscn:ADFMaximumSize", in: adf) {
                caps.adfMaxWidth = Int(firstTagValue("wscn:Width", in: maxSec) ?? "") ?? caps.adfMaxWidth
                caps.adfMaxHeight = Int(firstTagValue("wscn:Height", in: maxSec) ?? "") ?? caps.adfMaxHeight
            }
        }
        return caps
    }

    public static func extractBinaryFromMTOM(
        data: Data,
        contentTypeHeader: String,
        preferJPEG: Bool = true
    ) throws -> Data {
        // Parse boundary=... from Content-Type header
        var boundary: String?
        for param in contentTypeHeader.split(separator: ";") {
            let trimmed = param.trimmingCharacters(in: .whitespaces)
            let parts = trimmed.split(separator: "=", maxSplits: 1)
            if parts.count == 2,
               parts[0].trimmingCharacters(in: .whitespaces).lowercased() == "boundary" {
                boundary = parts[1].trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "\""))
                break
            }
        }
        guard let boundary, !boundary.isEmpty else {
            if preferJPEG, let jpeg = extractEmbeddedJPEG(from: data) { return jpeg }
            throw WSDError.invalidMTOM("Missing MIME boundary in Content-Type: \(contentTypeHeader)")
        }

        let delim = Data("--\(boundary)".utf8)
        let crlfHeaderSep = Data("\r\n\r\n".utf8)
        let lfHeaderSep = Data("\n\n".utf8)
        var cursor = data.startIndex
        var candidateParts: [(headers: String, body: Data)] = []

        while let startRange = data.range(of: delim, in: cursor..<data.endIndex) {
            let afterDelim = startRange.upperBound
            // Check end marker "--"
            if afterDelim + 2 <= data.endIndex && data[afterDelim..<(afterDelim + 2)] == Data("--".utf8) {
                break
            }
            let nextRange = data.range(of: delim, in: afterDelim..<data.endIndex)
            let partEnd = nextRange?.lowerBound ?? data.endIndex
            let partSlice = data[afterDelim..<partEnd]

            if let sep = partSlice.range(of: crlfHeaderSep) ?? partSlice.range(of: lfHeaderSep) {
                let hdrStr = String(data: partSlice[partSlice.startIndex..<sep.lowerBound], encoding: .utf8) ?? ""
                var body = Data(partSlice[sep.upperBound..<partSlice.endIndex])
                // Trim trailing \r\n or \n before next boundary
                if body.count >= 2 && body.suffix(2) == Data("\r\n".utf8) {
                    body.removeLast(2)
                } else if body.count >= 1 && body.last == 0x0A {
                    body.removeLast(1)
                }
                candidateParts.append((hdrStr, body))
            }
            cursor = partEnd
        }

        // First look for explicit image/jpeg or non-xop part
        for part in candidateParts {
            let lowerHdr = part.headers.lowercased()
            if preferJPEG {
                if lowerHdr.contains("image/jpeg") || lowerHdr.contains("application/octet-stream") ||
                   (part.body.count >= 2 && part.body[part.body.startIndex] == 0xFF && part.body[part.body.startIndex + 1] == 0xD8) {
                    return part.body
                }
            } else if !lowerHdr.contains("application/xop+xml") && !part.body.isEmpty {
                return part.body
            }
        }

        // Fallback: second part if present
        if candidateParts.count >= 2 {
            return candidateParts[1].body
        }
        if preferJPEG, let jpeg = extractEmbeddedJPEG(from: data) {
            return jpeg
        }
        throw WSDError.invalidMTOM("No binary attachment found across \(candidateParts.count) MIME parts")
    }

    public static func extractEmbeddedJPEG(from data: Data) -> Data? {
        let soi = Data([0xFF, 0xD8, 0xFF])
        let eoi = Data([0xFF, 0xD9])
        guard let start = data.range(of: soi)?.lowerBound,
              let end = data.range(of: eoi, options: .backwards, in: start..<data.endIndex)?.upperBound else {
            return nil
        }
        return Data(data[start..<end])
    }

    public static func throwIfFault(_ xml: String) throws {
        guard xml.contains("<soap:Fault") || xml.contains(":Fault>") || xml.contains("<Fault>") else { return }
        let subcode = firstLocalTagValue("Subcode", in: xml)
            .flatMap { firstLocalTagValue("Value", in: $0) }
            ?? firstLocalTagValue("Value", in: xml)
            ?? "Fault"
        let baseReason = firstLocalTagValue("Text", in: xml) ?? "SOAP Fault"
        let detail = firstLocalTagValue("Detail", in: xml) ?? ""
        let reason = detail.isEmpty ? baseReason : "\(baseReason) [\(detail)]"

        if subcode.contains("ClientErrorNoImagesAvailable") || baseReason.lowercased().contains("no images") {
            throw WSDError.noImagesAvailable
        }
        if subcode.contains("ServerErrorNotAcceptingJobs") {
            throw WSDError.scannerNotAcceptingJobs(reason)
        }
        throw WSDError.soapFault(code: subcode, reason: reason)
    }

    // MARK: - Scan Ticket Builder (Unit-Testable)

    /// Builds a WSD `ScanTicket` strictly conforming to Canon PIXMA `KS_HTTP/1.0` firmware requirements.
    /// NOTE: Although `<wscn:JobInformation>` is optional in Microsoft's WS-Scan XSD (and Canon's
    /// `ValidateScanTicket` accepts tickets without it), Canon's `CreateScanJob` strictly requires
    /// `<wscn:JobInformation>` inside `<wscn:JobDescription>` or rejects with `wscn:InvalidArgs`
    /// (`<soap:Detail>JobInformation</soap:Detail>`) while leaving the scanner locked in `Processing`.
    public static func buildScanTicketXML(
        settings: ScanJobSettings,
        capabilities: ScannerCapabilities = .mx490Default,
        jobName: String,
        userName: String = NSUserName()
    ) -> String {
        let r = settings.clampedRegion(using: capabilities)
        let imagesToTransfer = (settings.source == .adf && settings.scanAllADFPages) ? 0 : 1
        let safeJobName = xmlEscape(jobName.isEmpty ? "PixmaBarScan" : jobName)
        let trimmedUser = userName.trimmingCharacters(in: .whitespacesAndNewlines)
        let safeUser = xmlEscape(trimmedUser.isEmpty ? "PixmaBar" : trimmedUser)
        // Always request RGB24 + exif + compression 50 on wire (exact MX490 hardware capabilities).
        return """
        <wscn:ScanTicket>
          <wscn:JobDescription>
            <wscn:JobName>\(safeJobName)</wscn:JobName>
            <wscn:JobOriginatingUserName>\(safeUser)</wscn:JobOriginatingUserName>
            <wscn:JobInformation>PixmaBar WSD Scan</wscn:JobInformation>
          </wscn:JobDescription>
          <wscn:DocumentParameters>
            <wscn:Format>exif</wscn:Format>
            <wscn:CompressionQualityFactor>50</wscn:CompressionQualityFactor>
            <wscn:ImagesToTransfer>\(imagesToTransfer)</wscn:ImagesToTransfer>
            <wscn:InputSource>\(settings.source.rawValue)</wscn:InputSource>
            <wscn:ContentType>\(settings.contentType.rawValue)</wscn:ContentType>
            <wscn:InputSize>
              <wscn:InputMediaSize>
                <wscn:Width>\(r.x + r.w)</wscn:Width>
                <wscn:Height>\(r.y + r.h)</wscn:Height>
              </wscn:InputMediaSize>
            </wscn:InputSize>
            <wscn:Scaling>
              <wscn:ScalingWidth>100</wscn:ScalingWidth>
              <wscn:ScalingHeight>100</wscn:ScalingHeight>
            </wscn:Scaling>
            <wscn:Rotation>0</wscn:Rotation>
            <wscn:MediaSides>
              <wscn:MediaFront>
                <wscn:ScanRegion>
                  <wscn:ScanRegionXOffset>\(r.x)</wscn:ScanRegionXOffset>
                  <wscn:ScanRegionYOffset>\(r.y)</wscn:ScanRegionYOffset>
                  <wscn:ScanRegionWidth>\(r.w)</wscn:ScanRegionWidth>
                  <wscn:ScanRegionHeight>\(r.h)</wscn:ScanRegionHeight>
                </wscn:ScanRegion>
                <wscn:ColorProcessing>RGB24</wscn:ColorProcessing>
                <wscn:Resolution>
                  <wscn:Width>\(settings.dpi.rawValue)</wscn:Width>
                  <wscn:Height>\(settings.dpi.rawValue)</wscn:Height>
                </wscn:Resolution>
              </wscn:MediaFront>
            </wscn:MediaSides>
          </wscn:DocumentParameters>
        </wscn:ScanTicket>
        """
    }

    private static func xmlEscape(_ raw: String) -> String {
        raw.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&apos;")
    }

    private func postSOAP(
        url: URL,
        action: String,
        operationName: String,
        bodyXML: String,
        timeout: TimeInterval = 15
    ) async throws -> (HTTPURLResponse, Data) {
        let envelope = """
        <?xml version="1.0" encoding="utf-8"?>
        <soap:Envelope xmlns:soap="http://www.w3.org/2003/05/soap-envelope"
                       xmlns:wsa="http://schemas.xmlsoap.org/ws/2004/08/addressing"
                       xmlns:wprt="http://schemas.microsoft.com/windows/2006/08/wdp/print"
                       xmlns:wprt20="http://schemas.microsoft.com/windows/2014/04/wdp/printV20"
                       xmlns:wscn="http://schemas.microsoft.com/windows/2006/08/wdp/scan">
          <soap:Header>
            <wsa:To>\(url.absoluteString)</wsa:To>
            <wsa:Action>\(action)</wsa:Action>
            <wsa:MessageID>urn:uuid:\(UUID().uuidString.lowercased())</wsa:MessageID>
            <wsa:ReplyTo><wsa:Address>http://schemas.xmlsoap.org/ws/2004/08/addressing/role/anonymous</wsa:Address></wsa:ReplyTo>
          </soap:Header>
          <soap:Body>\(bodyXML)</soap:Body>
        </soap:Envelope>
        """
        return try await postRawSOAP(url: url, operationName: operationName, xml: envelope, timeout: timeout)
    }

    private func postRawSOAP(
        url: URL,
        operationName: String,
        xml: String,
        timeout: TimeInterval = 15
    ) async throws -> (HTTPURLResponse, Data) {
        let start = Date()
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/soap+xml; charset=utf-8", forHTTPHeaderField: "Content-Type")
        req.setValue("close", forHTTPHeaderField: "Connection")
        req.httpBody = Data(xml.utf8)
        req.timeoutInterval = timeout

        do {
            let (data, resp) = try await session.data(for: req)
            guard let http = resp as? HTTPURLResponse else {
                throw WSDError.httpError(-1, "Non-HTTP response")
            }
            let isErr = !(200...299).contains(http.statusCode)
            await logger.record(
                kind: .wsd, operation: operationName, endpoint: url.absoluteString,
                startTime: start, statusText: "HTTP \(http.statusCode)", isError: isErr, details: "\(data.count) B"
            )
            return (http, data)
        } catch {
            await logger.record(
                kind: .wsd, operation: operationName, endpoint: url.absoluteString,
                startTime: start, statusText: "Error", isError: true, details: error.localizedDescription
            )
            throw error
        }
    }

    private static func firstLocalTagValue(_ localTag: String, in xml: String) -> String? {
        let escaped = NSRegularExpression.escapedPattern(for: localTag)
        let pattern = "<(?:[A-Za-z0-9_\\-]+:)?\(escaped)(?:\\s[^>]*)?>([\\s\\S]*?)</(?:[A-Za-z0-9_\\-]+:)?\(escaped)>"
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let m = regex.firstMatch(in: xml, range: NSRange(xml.startIndex..., in: xml)),
              let range = Range(m.range(at: 1), in: xml) else {
            return nil
        }
        return String(xml[range]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func firstTagValue(_ tag: String, in xml: String) -> String? {
        // Handle both <tag>val</tag> and <tag attr="...">val</tag>
        let pattern = "<\(NSRegularExpression.escapedPattern(for: tag))(?:\\s[^>]*)?>([\\s\\S]*?)</\(NSRegularExpression.escapedPattern(for: tag))>"
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let m = regex.firstMatch(in: xml, range: NSRange(xml.startIndex..., in: xml)),
              let range = Range(m.range(at: 1), in: xml) else {
            return nil
        }
        return String(xml[range]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func allTagValues(_ tag: String, in xml: String) -> [String] {
        let pattern = "<\(NSRegularExpression.escapedPattern(for: tag))(?:\\s[^>]*)?>([\\s\\S]*?)</\(NSRegularExpression.escapedPattern(for: tag))>"
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let matches = regex.matches(in: xml, range: NSRange(xml.startIndex..., in: xml))
        return matches.compactMap { m in
            Range(m.range(at: 1), in: xml).map { String(xml[$0]).trimmingCharacters(in: .whitespacesAndNewlines) }
        }
    }

    private static func sliceSection(_ tag: String, in xml: String) -> String? {
        firstTagValue(tag, in: xml)
    }

    private func sendUDPProbe(host: String, port: UInt16, payload: Data, timeoutSeconds: Double) async throws -> Data {
        guard let nwPort = NWEndpoint.Port(rawValue: port) else {
            throw WSDError.discoveryTimeout
        }
        return try await withCheckedThrowingContinuation { continuation in
            let queue = DispatchQueue(label: "com.pixmabar.wsd.\(UUID().uuidString)")
            let conn = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: .udp)
            let gate = WSDContinuationGate(connection: conn, continuation: continuation)

            queue.asyncAfter(deadline: .now() + timeoutSeconds) {
                gate.finish(.failure(WSDError.discoveryTimeout))
            }

            conn.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    conn.send(content: payload, completion: .contentProcessed { err in
                        if let err {
                            gate.finish(.failure(err))
                            return
                        }
                        conn.receiveMessage { content, _, _, rerr in
                            if let rerr {
                                gate.finish(.failure(rerr))
                            } else if let content, !content.isEmpty {
                                gate.finish(.success(content))
                            } else {
                                gate.finish(.failure(WSDError.discoveryTimeout))
                            }
                        }
                    })
                case .failed(let err):
                    gate.finish(.failure(err))
                default:
                    break
                }
            }
            conn.start(queue: queue)
        }
    }
}

private final class WSDContinuationGate: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    private let connection: NWConnection
    private let continuation: CheckedContinuation<Data, Error>

    init(connection: NWConnection, continuation: CheckedContinuation<Data, Error>) {
        self.connection = connection
        self.continuation = continuation
    }

    func finish(_ result: Result<Data, Error>) {
        lock.lock()
        guard !done else {
            lock.unlock()
            return
        }
        done = true
        lock.unlock()
        connection.cancel()
        continuation.resume(with: result)
    }
}
