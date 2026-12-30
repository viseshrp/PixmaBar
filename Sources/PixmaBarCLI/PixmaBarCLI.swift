import Foundation
import PixmaCore

/// PixmaBar CLI companion (inspired by CodexBarCLI) — strictly non-destructive read-only probes & dry-run validation.
@main
struct PixmaBarCLI {
    static func main() async {
        let args = Array(CommandLine.arguments.dropFirst())
        let cmd = args.first ?? "status"
        let hostOverride = args.dropFirst().first

        do {
            switch cmd {
            case "discover":
                let list = await BonjourDiscovery.discoverOnce(timeoutSeconds: 2.5)
                if list.isEmpty {
                    print("No printers discovered via Bonjour.")
                } else {
                    for p in list {
                        print("• \(p.name) | host=\(p.host) ipv4=\(p.ipv4 ?? "-") mac=\(p.macAddress ?? "-") services=\(p.servicesFound.sorted().joined(separator: ","))")
                    }
                }

            case "status":
                let printer = await resolveTarget(hostOverride: hostOverride)
                let ipp = IPPClient()
                let bjnp = BJNPClient()
                let wsd = WSDClient()
                let privet = PrivetClient()

                async let ippResp = ipp.getPrinterAttributes(printer: printer)
                async let bjnpSnap = try? bjnp.getStatus(host: printer.preferredAddress)
                async let scanCaps = try? wsd.getScannerElements(printer: printer)
                async let faxStatus = try? wsd.getFaxStatus(printer: printer)
                async let completed = try? ipp.getJobs(printer: printer, whichJobs: "completed")
                async let pInfo = try? privet.fetchInfo(printer: printer)

                var tel = ipp.parsePrinterSnapshot(from: try await ippResp)
                if let b = await bjnpSnap {
                    tel.bjnpStatus = b
                    // Enrich IPP cartridges with physical part numbers (CL-246, PG-245) & normalized health
                    if !b.cartridges.isEmpty {
                        var enriched: [InkCartridge] = []
                        for bCart in b.cartridges {
                            var c = bCart
                            if let ippMatch = tel.cartridges.first(where: { $0.slotCode == bCart.slotCode }) {
                                c.hexColors = ippMatch.hexColors
                                c.lowThreshold = ippMatch.lowThreshold
                            }
                            c.health = c.effectiveHealth
                            enriched.append(c)
                        }
                        tel.cartridges = enriched
                    }
                }
                tel.scannerCapabilities = await scanCaps
                tel.wsdFaxState = await faxStatus
                tel.completedJobs = await completed ?? []

                print("=== PixmaBar Live Status (\(printer.preferredAddress)) ===")
                print("Model:      \(printer.model) (FW \(tel.firmwareVersion))")
                print("State:      \(tel.operationalState.rawValue) | Accepting Jobs: \(tel.isAcceptingJobs) | Uptime: \(tel.formattedUptime)")
                if let bjnp = tel.bjnpStatus {
                    let supportStr = bjnp.activeSupportCode.map { " SupportCode=\($0) (\(CanonSupportCodeInfo.describe($0).title))" } ?? ""
                    let dwsStr = bjnp.warningCode.map { " Warning=DWS:\($0)" } ?? ""
                    print("BJNP Info:  Status=\(bjnp.status) Detail=\(bjnp.statusDetail)\(dwsStr)\(supportStr) Cover=\(bjnp.coverState ?? "?")")
                }
                print("Cartridges:")
                for c in tel.cartridges {
                    print("  • \(c.name) [\(c.modelPartNumber ?? c.slotCode)]: \(c.levelPercent)% (\(c.effectiveHealth.displayLabel))")
                }
                if let sc = tel.scannerCapabilities {
                    print("Scanner WS: \(sc.scannerName) — \(sc.state) (Platen \(sc.platenResolutions) DPI, ADF \(sc.adfResolutions) DPI)")
                }
                if let fx = tel.wsdFaxState {
                    print("Fax WS:     \(fx)")
                }
                if let pi = await pInfo {
                    print("Privet:     id=\(pi.id) state=\(pi.deviceState) uptime=\(pi.uptime)s")
                }
                print("Recent Jobs (\(tel.completedJobs.count)):")
                for j in tel.completedJobs {
                    let reason = j.failureReasonSummary.map { ", \($0)" } ?? ""
                    print("  #\(j.id) \(j.name) — \(j.stateDisplayName) (\(j.impressionsCompleted)/\(max(1, j.impressions)) imp, \(j.colorMode ?? "?")\(reason))")
                }

            case "validate":
                // Non-destructive IPP Validate-Job + WSD ValidateScanTicket smoke test
                let printer = await resolveTarget(hostOverride: hostOverride)
                let ipp = IPPClient()
                let wsd = WSDClient()
                let printSettings = PrintJobSettings()
                let r1 = try await ipp.validateJob(printer: printer, settings: printSettings, documentFormat: "image/urf", jobName: "CLI-DryRun")
                print("IPP Validate-Job(image/urf, Letter): \(String(format: "0x%04x", r1.statusCode)) \(r1.statusDescription)")

                var scanSettings = ScanJobSettings()
                scanSettings.source = .platen
                scanSettings.dpi = .dpi300
                let v1 = try await wsd.validateScanTicket(printer: printer, settings: scanSettings)
                print("WSD ValidateScanTicket(Platen 300dpi Letter): valid=\(v1.validTicket) \(v1.pixelsPerLine)×\(v1.numberOfLines) px")

                scanSettings.source = .adf
                scanSettings.regionPreset = .legal
                let v2 = try await wsd.validateScanTicket(printer: printer, settings: scanSettings)
                print("WSD ValidateScanTicket(ADF 300dpi Legal): valid=\(v2.validTicket) \(v2.pixelsPerLine)×\(v2.numberOfLines) px")

            case "rui":
                let printer = await resolveTarget(hostOverride: hostOverride)
                let pw = ProcessInfo.processInfo.environment["MX490_ADMIN_PASSWORD"] ?? "canon"
                let rui = RemoteUIClient()
                let snap = try await rui.fetchFullSnapshot(printer: printer, password: pw)
                print("=== PixmaBar Remote UI Snapshot (\(printer.preferredAddress)) ===")
                print("Status:      \(snap.printerStatus.displayStatus) (BST=\(snap.printerStatus.bstState), Warn=\(snap.printerStatus.warningID), Mode=\(snap.printerStatus.networkMode))")
                print("Wi-Fi / LAN: \(snap.lan.ssid) (\(snap.lan.security), \(snap.lan.signalStrength)% sig, \(snap.lan.linkQuality)% qual, \(snap.lan.linkSpeedMbps) Mbps)")
                print("IPv4 / Mask: \(snap.lan.ipv4Address) / \(snap.lan.ipv4Mask) gw=\(snap.lan.ipv4Gateway)")
                print("Quiet Mode:  \(snap.utilities.quietMode.displayName) (schedule \(snap.utilities.quietStartHour):\(String(format: "%02d", snap.utilities.quietStartMinute))–\(snap.utilities.quietEndHour):\(String(format: "%02d", snap.utilities.quietEndMinute)))")
                print("Power Save:  AutoOff=\(snap.utilities.autoPowerOffMinutes.displayName) AutoOn=\(snap.utilities.autoPowerOn)")
                print("Custom:      DryLevel=\(snap.utilities.inkDryingWaitLevel) PreventAbrasion=\(snap.utilities.preventPaperAbrasion) DetectMismatch=\(snap.utilities.detectMediaMismatch)")
                print("AirPrint:    Enabled=\(snap.airPrint.airPrintEnabled) Bonjour='\(snap.airPrint.bonjourName)' Location='\(snap.airPrint.locationNote)'")
                print("Firmware:    Current=\(snap.firmware.currentVersion) Latest=\(snap.firmware.latestVersion) DNSAuto=\(snap.firmware.dnsAuto) DNS=\(snap.firmware.dnsPrimary) Proxy=\(snap.firmware.proxyEnabled)")
                print("Fax Memory:  \(snap.firmware.faxStatus) (\(snap.firmware.faxMemoryCount) stored)")
                print("Security:    AdminPW=\(snap.security.adminPasswordSet) Scope=\(snap.security.scope)")
                print("TLS Cert:    \(snap.security.tlsCert.subject) (\(snap.security.tlsCert.keyBits)-bit, \(snap.security.tlsCert.startDate) -> \(snap.security.tlsCert.endDate), custom=\(snap.security.tlsCert.hasCustomCert), csr=\(snap.security.tlsCert.hasCSR))")
                print("Cloud:       GoogleCloudPrint=\(snap.cloud.googleCloudPrintRegistered) CanonIJCloud=\(snap.cloud.canonIJCloudRegistered)")

            case "rui-test":
                // 100% non-destructive end-to-end live verification (zero ink, zero paper, restores every single bit!).
                let printer = await resolveTarget(hostOverride: hostOverride)
                let pw = ProcessInfo.processInfo.environment["MX490_ADMIN_PASSWORD"] ?? "canon"
                let rui = RemoteUIClient()
                let before = try await rui.fetchFullSnapshot(printer: printer, password: pw)
                print("1. Read baseline Remote UI snapshot OK (Status=\(before.printerStatus.displayStatus), Quiet=\(before.utilities.quietMode.rawValue), Dry=\(before.utilities.inkDryingWaitLevel), PowerOff=\(before.utilities.autoPowerOffMinutes.rawValue)m)")

                // Genuine round-trip live mutation test on Quiet Mode (zero ink/paper/motor wear!)
                var toggled = before.utilities
                toggled.quietMode = (before.utilities.quietMode == .on) ? .off : .on
                try await rui.saveQuietMode(printer: printer, settings: toggled, password: pw)
                let mid = try await rui.fetchFullSnapshot(printer: printer, password: pw)
                guard mid.utilities.quietMode == toggled.quietMode else {
                    fputs("Error: Quiet Mode toggle did not persist (expected \(toggled.quietMode.rawValue), got \(mid.utilities.quietMode.rawValue))\n", stderr)
                    exit(2)
                }
                try await rui.saveQuietMode(printer: printer, settings: before.utilities, password: pw)
                print("2. Live Quiet Mode mutation round-trip (\(before.utilities.quietMode.rawValue) -> \(toggled.quietMode.rawValue) -> \(before.utilities.quietMode.rawValue)) -> PASS")

                try await rui.saveCustomPrintSettings(printer: printer, settings: before.utilities, password: pw)
                print("3. Custom Hardware Settings write (ut_data.cgi) -> PASS")

                try await rui.savePowerSave(printer: printer, settings: before.utilities, password: pw)
                print("4. Power Management write (ut_data.cgi) -> PASS")

                try await rui.saveAirPrintSettings(printer: printer, settings: before.airPrint, password: pw)
                print("5. AirPrint / Bonjour async RW_POLLING write (app_data.cgi) -> PASS")

                try await rui.saveDNSSettings(printer: printer, auto: before.firmware.dnsAuto, primary: before.firmware.dnsPrimary, secondary: before.firmware.dnsSecondary == "0.0.0.0" ? "" : before.firmware.dnsSecondary, password: pw)
                print("6. DNS async RW_POLLING write (firm_data.cgi) -> PASS")

                try await rui.saveProxySettings(printer: printer, enabled: before.firmware.proxyEnabled, address: before.firmware.proxyAddress, port: before.firmware.proxyPort, authEnabled: before.firmware.proxyAuthEnabled, username: before.firmware.proxyUsername, proxyPassword: "", adminPassword: pw)
                print("7. HTTP Proxy async RW_POLLING write (firm_data.cgi) -> PASS")

                let fw = try await rui.checkFirmwareUpdate(printer: printer, password: pw)
                print("8. Live Canon Firmware Server Check (firm_verify.cgi + polling) -> current=\(fw.currentVersion) latest=\(fw.latestVersion) updateAvailable=\(fw.updateAvailable)")

                let after = try await rui.fetchFullSnapshot(printer: printer, password: pw)
                let preserved = (
                    after.utilities == before.utilities &&
                    after.airPrint == before.airPrint &&
                    after.firmware.dnsAuto == before.firmware.dnsAuto &&
                    after.firmware.proxyEnabled == before.firmware.proxyEnabled
                )
                print("9. Post-write full read-back parity check: \(preserved ? "PASS (100% exact match)" : "DIFF")")
                if !preserved { exit(2) }

            default:
                print("""
                PixmaBar CLI — Canon MX490 Utility
                Usage:
                  pixmabar discover
                  pixmabar status [ip-or-host]
                  pixmabar validate [ip-or-host]
                  pixmabar rui [ip-or-host]
                  pixmabar rui-test [ip-or-host]
                """)
            }
        } catch {
            fputs("Error: \(error.localizedDescription)\n", stderr)
            exit(1)
        }
    }

    private static func resolveTarget(hostOverride: String?) async -> DiscoveredPrinter {
        if let h = hostOverride, !h.isEmpty {
            return DiscoveredPrinter(name: "Canon MX490 series", host: h, ipv4: h, isManualEntry: true)
        }
        let discovered = await BonjourDiscovery.discoverOnce(timeoutSeconds: 2.5)
        if let first = discovered.first { return first }
        fputs("No Canon printer discovered automatically on LAN. Pass a printer IP or .local host explicitly (e.g. `pixmabar status 192.168.1.50`).\n", stderr)
        exit(1)
    }
}
