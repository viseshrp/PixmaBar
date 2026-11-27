import Foundation

public struct CUPSQueueInfo: Sendable, Hashable {
    public var queueName: String
    public var deviceURI: String
    public var isInstalled: Bool
    public var ppdPath: String?
    public var summary: String
}

/// Read-only inspection and optional AirPrint/IPP Everywhere registration via macOS CUPS CLI.
public enum CUPSBridge {
    public static func inspectCanonQueue() -> CUPSQueueInfo? {
        let output = runProcess("/usr/bin/lpstat", args: ["-v"])
        for line in output.split(separator: "\n") {
            let s = String(line)
            if s.lowercased().contains("canon") || s.lowercased().contains("mx490") || s.lowercased().contains("pixma") {
                // Format: "device for Canon_MX490_series: dnssd://..."
                let trimmed = s.replacingOccurrences(of: "device for ", with: "")
                if let colon = trimmed.firstIndex(of: ":") {
                    let qName = String(trimmed[..<colon]).trimmingCharacters(in: .whitespaces)
                    let uri = String(trimmed[trimmed.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
                    let ppd = "/private/etc/cups/ppd/\(qName).ppd"
                    let hasPPD = FileManager.default.fileExists(atPath: ppd)
                    let details = runProcess("/usr/bin/lpstat", args: ["-l", "-p", qName])
                    return CUPSQueueInfo(
                        queueName: qName,
                        deviceURI: uri,
                        isInstalled: true,
                        ppdPath: hasPPD ? ppd : nil,
                        summary: details.trimmingCharacters(in: .whitespacesAndNewlines)
                    )
                }
            }
        }
        return nil
    }

    public static func registerAirPrintQueue(printer: DiscoveredPrinter, queueName: String = "Canon_MX490_series") -> (ok: Bool, message: String) {
        let uri = printer.ippRequestURI(useTLS: false)
        let out = runProcess("/usr/sbin/lpadmin", args: ["-p", queueName, "-E", "-v", uri, "-m", "everywhere"])
        let ok = out.isEmpty || !out.lowercased().contains("error")
        return (ok, ok ? "Registered \(queueName) → \(uri)" : out)
    }

    /// Configures user-level macOS CUPS queue defaults (`~/.cups/lpoptions`) for system-wide `⌘P` printing
    /// to either strictly Monochrome/Grayscale (`ColorModel=Gray`, `print-color-mode=monochrome`) or standard Color (`RGB`).
    public static func setDefaultColorMode(queueName: String, monochrome: Bool) -> (ok: Bool, message: String) {
        let args: [String]
        if monochrome {
            args = [
                "-p", queueName,
                "-o", "ColorModel=Gray",
                "-o", "print-color-mode=monochrome",
                "-o", "MediaType=stationery",
            ]
        } else {
            args = [
                "-p", queueName,
                "-o", "ColorModel=RGB",
                "-o", "print-color-mode=color",
                "-r", "MediaType",
            ]
        }
        let out = runProcess("/usr/bin/lpoptions", args: args)
        let lower = out.lowercased()
        let ok = !lower.contains("error") && !lower.contains("unknown destination") && !lower.contains("unable")
        let label = monochrome ? "Black & White (Grayscale)" : "Color (RGB)"
        return (ok, ok ? "macOS ⌘P queue '\(queueName)' set to \(label)." : out.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// Reads whether the macOS CUPS queue currently defaults to Grayscale / Monochrome.
    public static func isDefaultMonochrome(queueName: String) -> Bool {
        let out = runProcess("/usr/bin/lpoptions", args: ["-p", queueName]).lowercased()
        return out.contains("colormodel=gray") || out.contains("print-color-mode=monochrome")
    }

    /// Queries the local macOS CUPS scheduler (`http://localhost:631/printers/<queueName>`) via native IPP `Get-Jobs`
    /// (`which-jobs=completed`) to import real historical macOS `⌘P` print jobs (Color vs. Gray, pages, timestamps, app name, payload KB).
    public static func fetchCompletedJobs(queueName: String, printerKey: String) async -> [UsageJobRecord] {
        guard let encodedQueue = queueName.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
              let url = URL(string: "http://localhost:631/printers/\(encodedQueue)") else {
            return []
        }

        var builder = IPPRequestBuilder(operation: .getJobs, requestID: 901)
        builder.beginGroup(.operationAttributes)
        builder.addString(.charset, name: "attributes-charset", value: "utf-8")
        builder.addString(.naturalLanguage, name: "attributes-natural-language", value: "en")
        builder.addString(.uri, name: "printer-uri", value: "ipp://localhost:631/printers/\(encodedQueue)")
        builder.addString(.keyword, name: "which-jobs", value: "completed")
        builder.addString(.keyword, name: "requested-attributes", value: "all")

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 3.0
        req.setValue("application/ipp", forHTTPHeaderField: "Content-Type")
        req.httpBody = builder.finish()

        do {
            let (data, response) = try await URLSession.shared.data(for: req)
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                return []
            }
            let parsed = try IPPParser.parse(data)
            guard parsed.isSuccess else { return [] }

            // CUPS evicts completed job control files from RAM after ~5 minutes so `Get-Jobs` omits
            // `ColorModel`, `PMApplicationName`, and `job-impressions-completed`. Hydrate any sparse job
            // via local `Get-Job-Attributes` (`/jobs/<id>`) so Color vs. B&W classification is 100% accurate.
            let initialGroups = Array(parsed.jobGroups.prefix(100))
            let hydratedGroups: [IPPAttributeGroup] = await withTaskGroup(of: (Int, IPPAttributeGroup).self) { group in
                for (index, jobGroup) in initialGroups.enumerated() {
                    let needsHydration = jobGroup.firstString("ColorModel") == nil
                        && jobGroup.firstString("print-color-mode") == nil
                        && jobGroup.firstString("com.apple.print.JobInfo.PMApplicationName") == nil
                    if needsHydration, let jobID = jobGroup.firstInt("job-id") {
                        group.addTask {
                            if let full = await fetchCUPSJobAttributes(jobID: jobID) {
                                return (index, full)
                            }
                            return (index, jobGroup)
                        }
                    } else {
                        group.addTask { (index, jobGroup) }
                    }
                }
                var ordered: [(Int, IPPAttributeGroup)] = []
                for await pair in group { ordered.append(pair) }
                return ordered.sorted { $0.0 < $1.0 }.map(\.1)
            }

            let hydratedResponse = IPPResponse(
                versionMajor: parsed.versionMajor,
                versionMinor: parsed.versionMinor,
                statusCode: parsed.statusCode,
                requestID: parsed.requestID,
                groups: hydratedGroups
            )
            return parseCUPSCompletedJobs(hydratedResponse, queueName: queueName, printerKey: printerKey)
        } catch {
            return []
        }
    }

    private static func fetchCUPSJobAttributes(jobID: Int) async -> IPPAttributeGroup? {
        guard let url = URL(string: "http://localhost:631/jobs/\(jobID)") else { return nil }
        var builder = IPPRequestBuilder(operation: .getJobAttributes, requestID: UInt32(900 + (jobID % 10_000)))
        builder.beginGroup(.operationAttributes)
        builder.addString(.charset, name: "attributes-charset", value: "utf-8")
        builder.addString(.naturalLanguage, name: "attributes-natural-language", value: "en")
        builder.addString(.uri, name: "job-uri", value: "ipp://localhost:631/jobs/\(jobID)")
        builder.addString(.keyword, name: "requested-attributes", value: "all")

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 2.0
        req.setValue("application/ipp", forHTTPHeaderField: "Content-Type")
        req.httpBody = builder.finish()

        do {
            let (data, response) = try await URLSession.shared.data(for: req)
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else { return nil }
            let parsed = try IPPParser.parse(data)
            return parsed.jobGroups.first
        } catch {
            return nil
        }
    }

    /// Pure parser for CUPS IPP `Get-Jobs` response (unit-testable offline!).
    public static func parseCUPSCompletedJobs(
        _ parsed: IPPResponse,
        queueName: String,
        printerKey: String
    ) -> [UsageJobRecord] {
        var records: [UsageJobRecord] = []
        for g in parsed.jobGroups {
            guard let jobID = g.firstInt("job-id") else { continue }
            let stateCode = g.firstInt("job-state") ?? 9
            let createdEpoch = g.firstInt("time-at-creation")
            let completedEpoch = g.firstInt("time-at-completed") ?? createdEpoch
            guard let endEpoch = completedEpoch, endEpoch > 0 else { continue }

            let startedAt = Date(timeIntervalSince1970: TimeInterval(createdEpoch ?? endEpoch))
            let completedAt = Date(timeIntervalSince1970: TimeInterval(endEpoch))

            let impressions = g.firstInt("job-impressions-completed")
                ?? g.firstInt("job-media-sheets-completed")
                ?? g.firstString("com.apple.print.totalPages..n.").flatMap(Int.init)
                ?? 1
            let copies = g.firstInt("copies") ?? 1
            let payloadKB = g.firstInt("job-k-octets") ?? 0
            let media = g.firstString("media") ?? "Letter"
            let appName = g.firstString("com.apple.print.JobInfo.PMApplicationName")
            let userName = g.firstString("job-originating-user-name") ?? ""
            let rawName = g.firstString("job-name")
                ?? g.firstString("com.apple.print.JobInfo.PMJobName")
                ?? (appName.map { "\($0) Print #\(jobID)" } ?? "Print Job #\(jobID)")

            let colorHint = g.firstString("ColorModel")
                ?? g.firstString("print-color-mode")
                ?? g.firstString("com.apple.print.preset.output-mode")
            let colorCategory = UsageColorCategory.classify(colorMode: colorHint)

            let stateText: String = switch stateCode {
            case 7: "Canceled"
            case 8: "Aborted"
            case 9: "Completed"
            default: "Done"
            }

            records.append(UsageJobRecord(
                id: "cups:\(queueName):\(jobID)",
                jobID: jobID,
                printerKey: printerKey,
                name: rawName,
                appName: appName,
                userName: userName,
                startedAt: startedAt,
                completedAt: completedAt,
                pages: max(1, impressions),
                copies: max(1, copies),
                colorCategory: colorCategory,
                mediaSize: media,
                payloadKB: payloadKB,
                source: .cupsMacOS,
                state: stateText
            ))
        }
        return records.sorted { $0.completedAt > $1.completedAt }
    }

    private static func runProcess(_ path: String, args: [String]) -> String {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: path)
        proc.arguments = args
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = pipe
        do {
            try proc.run()
            proc.waitUntilExit()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            return String(data: data, encoding: .utf8) ?? ""
        } catch {
            return "error: \(error.localizedDescription)"
        }
    }
}
