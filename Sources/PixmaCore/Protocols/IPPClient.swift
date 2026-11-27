import Foundation

public struct IPPClient: Sendable {
    public static let allowedDocumentFormats: Set<String> = [
        "image/urf",
        "image/pwg-raster",
        "image/jpeg",
        "application/octet-stream",
    ]

    private let session: URLSession
    private let logger: ProtocolLogStore

    public init(session: URLSession = LocalPrinterSession.shared.session, logger: ProtocolLogStore = .shared) {
        self.session = session
        self.logger = logger
    }

    // MARK: - Core Transport

    public func sendRequest(
        to printer: DiscoveredPrinter,
        useTLS: Bool = false,
        operationName: String,
        body: Data,
        timeout: TimeInterval = 15
    ) async throws -> IPPResponse {
        let url = printer.ippEndpointURL(useTLS: useTLS)
        let kind: ProtocolKind = useTLS ? .ipps : .ipp
        let start = Date()

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/ipp", forHTTPHeaderField: "Content-Type")
        request.httpBody = body
        request.timeoutInterval = timeout

        var lastError: Error?
        for attempt in 0..<2 {
            do {
                let (data, response) = try await session.data(for: request)
                guard let http = response as? HTTPURLResponse else {
                    throw IPPCodecError.httpError(-1, "Non-HTTP response")
                }
                guard (200...299).contains(http.statusCode) else {
                    await logger.record(
                        kind: kind, operation: operationName, endpoint: url.absoluteString,
                        startTime: start, statusText: "HTTP \(http.statusCode)", isError: true
                    )
                    throw IPPCodecError.httpError(http.statusCode, HTTPURLResponse.localizedString(forStatusCode: http.statusCode))
                }
                let parsed = try IPPParser.parse(data)
                await logger.record(
                    kind: kind,
                    operation: operationName,
                    endpoint: url.absoluteString,
                    startTime: start,
                    statusText: String(format: "0x%04x (%@)", parsed.statusCode, parsed.statusDescription),
                    isError: !parsed.isSuccess,
                    details: "\(data.count) B"
                )
                return parsed
            } catch let nsErr as NSError where attempt == 0 && nsErr.domain == NSURLErrorDomain &&
                (nsErr.code == NSURLErrorTimedOut || nsErr.code == NSURLErrorNetworkConnectionLost) {
                lastError = nsErr
                try? await Task.sleep(nanoseconds: 500_000_000)
                continue
            } catch {
                await logger.record(
                    kind: kind, operation: operationName, endpoint: url.absoluteString,
                    startTime: start, statusText: "Error", isError: true, details: error.localizedDescription
                )
                throw error
            }
        }
        throw lastError ?? IPPCodecError.httpError(-1, "Request failed")
    }

    // MARK: - Get-Printer-Attributes

    public func getPrinterAttributes(
        printer: DiscoveredPrinter,
        useTLS: Bool = false,
        requestedAttributes: [String] = ["all", "media-col-database"]
    ) async throws -> IPPResponse {
        var builder = IPPRequestBuilder(operation: .getPrinterAttributes, requestID: nextRequestID())
        builder.beginGroup(.operationAttributes)
        builder.addString(.charset, name: "attributes-charset", value: "utf-8")
        builder.addString(.naturalLanguage, name: "attributes-natural-language", value: "en")
        builder.addString(.uri, name: "printer-uri", value: printer.ippRequestURI(useTLS: useTLS))
        builder.addStrings(.keyword, name: "requested-attributes", values: requestedAttributes)
        let payload = builder.finish()
        return try await sendRequest(to: printer, useTLS: useTLS, operationName: "Get-Printer-Attributes", body: payload)
    }

    public func parsePrinterSnapshot(from response: IPPResponse) -> PrinterTelemetry {
        var telemetry = PrinterTelemetry(updatedAt: Date())
        guard let pg = response.printerGroup else { return telemetry }

        let stateEnum = pg.firstInt("printer-state") ?? 0
        switch stateEnum {
        case 3: telemetry.operationalState = .idle
        case 4: telemetry.operationalState = .processing
        case 5: telemetry.operationalState = .stopped
        default: telemetry.operationalState = .unknown
        }

        telemetry.stateReasons = pg.allStrings("printer-state-reasons")
        telemetry.isAcceptingJobs = pg.firstBool("printer-is-accepting-jobs") ?? true
        telemetry.queuedJobCount = pg.firstInt("queued-job-count") ?? 0
        telemetry.uptimeSeconds = pg.firstInt("printer-up-time") ?? 0
        telemetry.deviceID = pg.firstString("printer-device-id") ?? ""
        telemetry.pagesPerMinute = pg.firstInt("pages-per-minute") ?? 6
        telemetry.pagesPerMinuteColor = pg.firstInt("pages-per-minute-color") ?? 2

        if let verRange = telemetry.deviceID.range(of: #"VER:([^;]+)"#, options: .regularExpression) {
            telemetry.firmwareVersion = String(telemetry.deviceID[verRange]).replacingOccurrences(of: "VER:", with: "")
        }

        if let jpegRange = pg.attributes["jpeg-k-octets-supported"]?.first,
           case .range(_, let hi) = jpegRange {
            telemetry.maxJPEGBytes = Int(hi) * 1024
        }

        // Parse markers -> InkCartridge array
        let names = pg.allStrings("marker-names")
        let colors = pg.allStrings("marker-colors")
        let levels = pg.allInts("marker-levels")
        let lows = pg.allInts("marker-low-levels")

        var cartridges: [InkCartridge] = []
        for idx in 0..<names.count {
            let name = names[idx]
            let level = idx < levels.count ? levels[idx] : 0
            let low = idx < lows.count ? lows[idx] : 15
            let rawHex = idx < colors.count ? colors[idx] : "#101010"
            let hexList = splitHexSwatches(rawHex)
            let isColor = name.lowercased().contains("color") || hexList.count > 1
            let health: CartridgeHealth = level <= 0 ? .veryLow : (level <= low ? .low : .ok)
            cartridges.append(InkCartridge(
                slotCode: isColor ? "CL" : "BK",
                name: name,
                modelPartNumber: nil,
                levelPercent: level,
                lowThreshold: low,
                hexColors: hexList,
                health: health
            ))
        }
        telemetry.cartridges = cartridges

        // Flatten all IPP attributes for Advanced Inspector
        var rawMap: [String: String] = [:]
        for (key, vals) in pg.attributes {
            if key == "media-col-database" {
                rawMap[key] = "\(vals.count) media-col entries"
            } else {
                rawMap[key] = vals.map(\.description).joined(separator: ", ")
            }
        }
        telemetry.rawIPPAttributes = rawMap
        return telemetry
    }

    // MARK: - Get-Jobs & Get-Job-Attributes

    public func getJobs(
        printer: DiscoveredPrinter,
        whichJobs: String = "not-completed",
        useTLS: Bool = false
    ) async throws -> [PrintJobRecord] {
        var builder = IPPRequestBuilder(operation: .getJobs, requestID: nextRequestID())
        builder.beginGroup(.operationAttributes)
        builder.addString(.charset, name: "attributes-charset", value: "utf-8")
        builder.addString(.naturalLanguage, name: "attributes-natural-language", value: "en")
        builder.addString(.uri, name: "printer-uri", value: printer.ippRequestURI(useTLS: useTLS))
        builder.addString(.keyword, name: "which-jobs", value: whichJobs)
        builder.addString(.keyword, name: "requested-attributes", value: "all")
        let resp = try await sendRequest(
            to: printer, useTLS: useTLS, operationName: "Get-Jobs(\(whichJobs))", body: builder.finish()
        )
        return resp.jobGroups.compactMap(parseJobGroup)
    }

    public func getJobAttributes(
        printer: DiscoveredPrinter,
        jobID: Int,
        useTLS: Bool = false
    ) async throws -> PrintJobRecord? {
        var builder = IPPRequestBuilder(operation: .getJobAttributes, requestID: nextRequestID())
        builder.beginGroup(.operationAttributes)
        builder.addString(.charset, name: "attributes-charset", value: "utf-8")
        builder.addString(.naturalLanguage, name: "attributes-natural-language", value: "en")
        builder.addString(.uri, name: "printer-uri", value: printer.ippRequestURI(useTLS: useTLS))
        builder.addInteger("job-id", value: Int32(jobID))
        builder.addString(.keyword, name: "requested-attributes", value: "all")
        let resp = try await sendRequest(
            to: printer, useTLS: useTLS, operationName: "Get-Job-Attributes(#\(jobID))", body: builder.finish()
        )
        return resp.jobGroups.first.flatMap(parseJobGroup)
    }

    // MARK: - Validate-Job (Non-Printing, Guarded Against Firmware Hang Bugs!)

    public func validateJob(
        printer: DiscoveredPrinter,
        settings: PrintJobSettings,
        documentFormat: String,
        jobName: String,
        userName: String = NSUserName()
    ) async throws -> IPPResponse {
        try enforceMX490SafetyGuards(settings: settings, documentFormat: documentFormat)

        var builder = IPPRequestBuilder(operation: .validateJob, requestID: nextRequestID())
        builder.beginGroup(.operationAttributes)
        builder.addString(.charset, name: "attributes-charset", value: "utf-8")
        builder.addString(.naturalLanguage, name: "attributes-natural-language", value: "en")
        builder.addString(.uri, name: "printer-uri", value: printer.ippRequestURI(useTLS: settings.useIPPS))
        builder.addString(.nameWithoutLanguage, name: "requesting-user-name", value: userName)
        builder.addString(.nameWithoutLanguage, name: "job-name", value: jobName)
        builder.addString(.mimeMediaType, name: "document-format", value: documentFormat)
        // Deliberately omit `ipp-attribute-fidelity=true`: MX490 returns 0x0500 on strict fidelity mismatches.
        appendJobTemplateAttributes(to: &builder, settings: settings)

        return try await sendRequest(
            to: printer,
            useTLS: settings.useIPPS,
            operationName: "Validate-Job(\(documentFormat))",
            body: builder.finish(),
            timeout: 10
        )
    }

    // MARK: - Create-Job + Send-Document (ONLY Called After Explicit User Confirmation!)

    public func createJob(
        printer: DiscoveredPrinter,
        settings: PrintJobSettings,
        jobName: String,
        userName: String = NSUserName()
    ) async throws -> (jobID: Int, jobURI: String) {
        try enforceMX490SafetyGuards(settings: settings, documentFormat: "image/urf")

        var builder = IPPRequestBuilder(operation: .createJob, requestID: nextRequestID())
        builder.beginGroup(.operationAttributes)
        builder.addString(.charset, name: "attributes-charset", value: "utf-8")
        builder.addString(.naturalLanguage, name: "attributes-natural-language", value: "en")
        builder.addString(.uri, name: "printer-uri", value: printer.ippRequestURI(useTLS: settings.useIPPS))
        builder.addString(.nameWithoutLanguage, name: "requesting-user-name", value: userName)
        builder.addString(.nameWithoutLanguage, name: "job-name", value: jobName)
        appendJobTemplateAttributes(to: &builder, settings: settings)

        let resp = try await sendRequest(
            to: printer, useTLS: settings.useIPPS, operationName: "Create-Job", body: builder.finish(), timeout: 15
        )
        guard resp.isSuccess, let jg = resp.jobGroups.first, let jobID = jg.firstInt("job-id") else {
            throw IPPCodecError.ippError(resp.statusCode, resp.statusDescription)
        }
        let jobURI = jg.firstString("job-uri") ?? "ipp://\(printer.preferredAddress)/jobs?\(jobID)"
        return (jobID, jobURI)
    }

    public func sendDocument(
        printer: DiscoveredPrinter,
        jobID: Int,
        documentFormat: String,
        documentData: Data,
        documentName: String,
        useTLS: Bool,
        userName: String = NSUserName()
    ) async throws -> IPPResponse {
        guard Self.allowedDocumentFormats.contains(documentFormat) else {
            throw IPPCodecError.invalidPrintParameters("Unsupported MX490 format '\(documentFormat)' (would hang printer)")
        }
        var builder = IPPRequestBuilder(operation: .sendDocument, requestID: nextRequestID())
        builder.beginGroup(.operationAttributes)
        builder.addString(.charset, name: "attributes-charset", value: "utf-8")
        builder.addString(.naturalLanguage, name: "attributes-natural-language", value: "en")
        builder.addString(.uri, name: "printer-uri", value: printer.ippRequestURI(useTLS: useTLS))
        builder.addInteger("job-id", value: Int32(jobID))
        builder.addString(.nameWithoutLanguage, name: "requesting-user-name", value: userName)
        builder.addString(.nameWithoutLanguage, name: "document-name", value: documentName)
        builder.addString(.mimeMediaType, name: "document-format", value: documentFormat)
        builder.addBoolean("last-document", value: true)

        let payload = builder.finish(documentData: documentData)
        return try await sendRequest(
            to: printer,
            useTLS: useTLS,
            operationName: "Send-Document(#\(jobID), \(documentFormat))",
            body: payload,
            timeout: 120
        )
    }

    // MARK: - Cancel-Job & Identify-Printer

    public func cancelJob(
        printer: DiscoveredPrinter,
        jobID: Int,
        useTLS: Bool = false,
        userName: String = NSUserName()
    ) async throws -> IPPResponse {
        var builder = IPPRequestBuilder(operation: .cancelJob, requestID: nextRequestID())
        builder.beginGroup(.operationAttributes)
        builder.addString(.charset, name: "attributes-charset", value: "utf-8")
        builder.addString(.naturalLanguage, name: "attributes-natural-language", value: "en")
        builder.addString(.uri, name: "printer-uri", value: printer.ippRequestURI(useTLS: useTLS))
        builder.addInteger("job-id", value: Int32(jobID))
        builder.addString(.nameWithoutLanguage, name: "requesting-user-name", value: userName)
        return try await sendRequest(
            to: printer, useTLS: useTLS, operationName: "Cancel-Job(#\(jobID))", body: builder.finish()
        )
    }

    public func identifyPrinter(
        printer: DiscoveredPrinter,
        action: String = "flash",
        useTLS: Bool = false
    ) async throws -> IPPResponse {
        let safeAction = (action == "sound") ? "sound" : "flash"
        var builder = IPPRequestBuilder(operation: .identifyPrinter, requestID: nextRequestID())
        builder.beginGroup(.operationAttributes)
        builder.addString(.charset, name: "attributes-charset", value: "utf-8")
        builder.addString(.naturalLanguage, name: "attributes-natural-language", value: "en")
        builder.addString(.uri, name: "printer-uri", value: printer.ippRequestURI(useTLS: useTLS))
        builder.addString(.keyword, name: "identify-actions", value: safeAction)
        return try await sendRequest(
            to: printer, useTLS: useTLS, operationName: "Identify-Printer(\(safeAction))", body: builder.finish()
        )
    }

    // MARK: - Helpers

    public func enforceMX490SafetyGuards(settings: PrintJobSettings, documentFormat: String) throws {
        guard Self.allowedDocumentFormats.contains(documentFormat) else {
            throw IPPCodecError.invalidPrintParameters(
                "Format '\(documentFormat)' is unsupported by Canon MX490 firmware (sending application/pdf or image/png hangs Validate-Job). Rasterize to image/urf or image/jpeg."
            )
        }
        guard (1...99).contains(settings.copies) else {
            throw IPPCodecError.invalidPrintParameters(
                "Copies must be 1...99 on Canon MX490 (copies >= 100 hangs IPP Validate-Job)."
            )
        }
    }

    private func appendJobTemplateAttributes(to builder: inout IPPRequestBuilder, settings: PrintJobSettings) {
        builder.beginGroup(.jobAttributes)
        builder.addInteger("copies", value: Int32(settings.clampedCopies))
        builder.addString(.keyword, name: "sides", value: "one-sided")
        builder.addString(.keyword, name: "print-color-mode", value: settings.colorMode.rawValue)
        builder.addEnum("print-quality", value: Int32(settings.quality.rawValue))
        builder.addString(.keyword, name: "print-scaling", value: settings.scaling.rawValue)

        let dims = settings.mediaSize.dimensionsHundredthsMM
        let margins = settings.effectiveBorderless
            ? (left: 0, right: 0, top: 0, bottom: 0)
            : settings.mediaSize.standardMarginsHundredthsMM

        // Match macOS CUPS exact verified pattern: omit media-type when `.auto` or `.photographic`
        // only when needed, or include user selection (printer accepts 0x0000/0x0001).
        let explicitType: String? = settings.mediaType == .auto ? nil : settings.mediaType.rawValue
        builder.addMediaCol(
            xDimension: dims.x,
            yDimension: dims.y,
            leftMargin: margins.left,
            rightMargin: margins.right,
            topMargin: margins.top,
            bottomMargin: margins.bottom,
            mediaSource: nil,
            mediaType: explicitType
        )
    }

    private func parseJobGroup(_ g: IPPAttributeGroup) -> PrintJobRecord? {
        guard let jobID = g.firstInt("job-id") else { return nil }
        return PrintJobRecord(
            id: jobID,
            uri: g.firstString("job-uri") ?? "",
            uuid: g.firstString("job-uuid"),
            name: g.firstString("job-name") ?? "Untitled Job #\(jobID)",
            userName: g.firstString("job-originating-user-name") ?? g.firstString("requesting-user-name") ?? "",
            stateCode: g.firstInt("job-state") ?? 0,
            stateReasons: g.allStrings("job-state-reasons"),
            impressions: g.firstInt("job-impressions") ?? 0,
            impressionsCompleted: g.firstInt("job-impressions-completed") ?? 0,
            colorMode: g.firstString("print-color-mode"),
            quality: g.firstInt("print-quality"),
            timeAtCreation: g.firstInt("time-at-creation"),
            timeAtCompleted: g.firstInt("time-at-completed"),
            printerUpTimeSnapshot: g.firstInt("job-printer-up-time")
        )
    }

    private func splitHexSwatches(_ raw: String) -> [String] {
        // Canon encodes tri-color cartridge as "#39D2E7#D945DD#DFD31D"
        let parts = raw.split(separator: "#").filter { $0.count == 6 }.map { "#\($0)" }
        return parts.isEmpty ? ["#101010"] : parts
    }

    private func nextRequestID() -> UInt32 {
        UInt32.random(in: 1...999_999)
    }
}
