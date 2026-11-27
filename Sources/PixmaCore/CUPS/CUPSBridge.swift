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
