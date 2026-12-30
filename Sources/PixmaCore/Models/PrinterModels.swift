import Foundation
import CoreGraphics

// MARK: - Discovery & Endpoint Models

public struct DiscoveredPrinter: Identifiable, Hashable, Sendable, Codable {
    public var id: String { uuid.isEmpty ? "\(host):\(ipv4 ?? "")" : uuid }
    public var name: String
    public var model: String
    public var host: String              // e.g. "canon-mx490.local"
    public var ipv4: String?             // e.g. "192.168.1.50"
    public var ipv6: String?             // e.g. "fe80::a8bb:ccff:fe11:2233%en0"
    public var macAddress: String?
    public var uuid: String
    public var ippPort: Int
    public var ippsPort: Int
    public var httpPort: Int
    public var bjnpPrintPort: Int
    public var bjnpScanPort: Int
    public var ippResourcePath: String   // e.g. "ipp/print"
    public var adminURL: String?
    public var supportsColor: Bool
    public var supportsDuplex: Bool
    public var supportsScan: Bool
    public var isManualEntry: Bool
    public var wsdMetadataURL: String?
    public var wsdPrintURL: String?
    public var wsdScanURL: String?
    public var wsdFaxURL: String?
    public var servicesFound: Set<String>

    public init(
        name: String = "Canon MX490 series",
        model: String = "Canon MX490 series",
        host: String,
        ipv4: String? = nil,
        ipv6: String? = nil,
        macAddress: String? = nil,
        uuid: String = "",
        ippPort: Int = 631,
        ippsPort: Int = 443,
        httpPort: Int = 80,
        bjnpPrintPort: Int = 8611,
        bjnpScanPort: Int = 8612,
        ippResourcePath: String = "ipp/print",
        adminURL: String? = nil,
        supportsColor: Bool = true,
        supportsDuplex: Bool = false,
        supportsScan: Bool = true,
        isManualEntry: Bool = false,
        wsdMetadataURL: String? = nil,
        wsdPrintURL: String? = nil,
        wsdScanURL: String? = nil,
        wsdFaxURL: String? = nil,
        servicesFound: Set<String> = []
    ) {
        self.name = name
        self.model = model
        self.host = host
        self.ipv4 = ipv4
        self.ipv6 = ipv6
        self.macAddress = macAddress
        self.uuid = uuid
        self.ippPort = ippPort
        self.ippsPort = ippsPort
        self.httpPort = httpPort
        self.bjnpPrintPort = bjnpPrintPort
        self.bjnpScanPort = bjnpScanPort
        self.ippResourcePath = ippResourcePath
        self.adminURL = adminURL
        self.supportsColor = supportsColor
        self.supportsDuplex = supportsDuplex
        self.supportsScan = supportsScan
        self.isManualEntry = isManualEntry
        self.wsdMetadataURL = wsdMetadataURL
        self.wsdPrintURL = wsdPrintURL
        self.wsdScanURL = wsdScanURL
        self.wsdFaxURL = wsdFaxURL
        self.servicesFound = servicesFound
    }

    public var preferredAddress: String {
        if let ipv4, !ipv4.isEmpty { return ipv4 }
        return host
    }

    /// True only when we have an IPv4 address or a valid RFC-hostname (no whitespace).
    public var hasValidNetworkAddress: Bool {
        let addr = preferredAddress.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !addr.isEmpty else { return false }
        return !addr.contains(" ") && !addr.contains("\t")
    }

    private func makeURL(scheme: String, port: Int? = nil, path: String) -> URL {
        var comps = URLComponents()
        comps.scheme = scheme
        comps.host = preferredAddress.trimmingCharacters(in: .whitespacesAndNewlines)
        if let port { comps.port = port }
        comps.path = path.hasPrefix("/") ? path : "/\(path)"
        return comps.url ?? URL(string: "http://127.0.0.1")!
    }

    public func ippEndpointURL(useTLS: Bool) -> URL {
        let scheme = useTLS ? "https" : "http"
        let port = useTLS ? ippsPort : ippPort
        return makeURL(scheme: scheme, port: port, path: ippResourcePath)
    }

    public func ippRequestURI(useTLS: Bool) -> String {
        let scheme = useTLS ? "ipps" : "ipp"
        let port = useTLS ? ippsPort : ippPort
        let cleanPath = ippResourcePath.hasPrefix("/") ? ippResourcePath : "/\(ippResourcePath)"
        return "\(scheme)://\(preferredAddress):\(port)\(cleanPath)"
    }

    public var effectiveWSDScanURL: URL {
        if let wsdScanURL, let u = URL(string: wsdScanURL) { return u }
        return makeURL(scheme: "http", port: httpPort, path: "/wsd/scanservice.cgi")
    }

    public var effectiveWSDPrintURL: URL {
        if let wsdPrintURL, let u = URL(string: wsdPrintURL) { return u }
        return makeURL(scheme: "http", port: httpPort, path: "/wsd/printservice.cgi")
    }

    public var effectiveWSDFaxURL: URL {
        if let wsdFaxURL, let u = URL(string: wsdFaxURL) { return u }
        return makeURL(scheme: "http", port: httpPort, path: "/wsd/faxservice.cgi")
    }

    public var remoteUIURL: URL {
        makeURL(scheme: "https", path: "/rui/index.html")
    }

    public var iconLargeURL: URL {
        makeURL(scheme: "http", port: httpPort, path: "/icon/printer_icon_large.png")
    }

    public var iconSmallURL: URL {
        makeURL(scheme: "http", port: httpPort, path: "/icon/printer_icon.png")
    }
}

// MARK: - Ink, Telemetry & Job Models

public enum CartridgeHealth: String, Sendable, Codable {
    case ok = "SET"
    case low = "LOW"
    case veryLow = "LLOW"
    case empty = "EMPTY"
    case missing = "NO"
    case unknown = "UNKNOWN"

    public var displayLabel: String {
        switch self {
        case .ok: return "OK"
        case .low: return "Low"
        case .veryLow: return "Very Low"
        case .empty: return "Empty"
        case .missing: return "Missing"
        case .unknown: return "Unknown"
        }
    }

    public var isAttentionNeeded: Bool {
        switch self {
        case .ok, .unknown: return false
        case .low, .veryLow, .empty, .missing: return true
        }
    }
}

public struct InkCartridge: Identifiable, Hashable, Sendable, Codable {
    public var id: String { slotCode }
    public var slotCode: String          // "CL" or "BK"
    public var name: String              // "Color" or "Black"
    public var modelPartNumber: String?  // "CL-246" or "PG-245" (from BJNP BSCCe TNI!)
    public var levelPercent: Int         // 0...100
    public var lowThreshold: Int         // 15
    public var hexColors: [String]       // ["#39D2E7", "#D945DD", "#DFD31D"] or ["#101010"]
    public var health: CartridgeHealth
    public var authState: String?        // "AC"

    public init(
        slotCode: String,
        name: String,
        modelPartNumber: String? = nil,
        levelPercent: Int,
        lowThreshold: Int = 15,
        hexColors: [String],
        health: CartridgeHealth = .unknown,
        authState: String? = nil
    ) {
        self.slotCode = slotCode
        self.name = name
        self.modelPartNumber = modelPartNumber
        self.levelPercent = max(0, min(100, levelPercent))
        self.lowThreshold = lowThreshold
        self.hexColors = hexColors
        self.health = health
        self.authState = authState
    }

    public var isColor: Bool {
        slotCode.uppercased() == "CL" || name.lowercased().contains("color") || hexColors.count > 1
    }

    /// Reconciles raw Canon BJNP `CTK` status (`SET`, `LOW`, `LLOW`, `EMPTY`, `NO`) with the numeric
    /// `levelPercent` and IPP `lowThreshold` (15%). Canon MX490 keeps reporting `CTK:BK,SET` even after
    /// `CIR` drops to `10%` (below `marker-low-levels = 15`), so raw `health` alone would mislabel `10%` as "OK".
    public var effectiveHealth: CartridgeHealth {
        switch health {
        case .empty, .missing:
            return health
        case .veryLow:
            return .veryLow
        case .low:
            return levelPercent == 0 ? .veryLow : .low
        case .ok, .unknown:
            if levelPercent == 0 { return .veryLow }
            if levelPercent <= lowThreshold { return .low }
            return health
        }
    }

    public var isLow: Bool {
        levelPercent <= lowThreshold || effectiveHealth.isAttentionNeeded
    }

    public var isCriticallyLow: Bool {
        levelPercent == 0 || effectiveHealth == .veryLow || effectiveHealth == .empty || effectiveHealth == .missing
    }
}

public enum PrinterOperationalState: String, Sendable, Codable {
    case idle = "Idle"
    case processing = "Printing"
    case stopped = "Stopped"
    case offline = "Offline"
    case unknown = "Unknown"
}

public struct PrintJobRecord: Identifiable, Hashable, Sendable, Codable {
    public var id: Int
    public var uri: String
    public var uuid: String?
    public var name: String
    public var userName: String
    public var stateCode: Int            // 3=pending, 5=processing, 7=canceled, 8=aborted, 9=completed
    public var stateReasons: [String]
    public var impressions: Int
    public var impressionsCompleted: Int
    public var colorMode: String?
    public var quality: Int?
    public var timeAtCreation: Int?
    public var timeAtCompleted: Int?
    public var printerUpTimeSnapshot: Int?

    public init(
        id: Int,
        uri: String,
        uuid: String? = nil,
        name: String,
        userName: String,
        stateCode: Int,
        stateReasons: [String] = [],
        impressions: Int = 0,
        impressionsCompleted: Int = 0,
        colorMode: String? = nil,
        quality: Int? = nil,
        timeAtCreation: Int? = nil,
        timeAtCompleted: Int? = nil,
        printerUpTimeSnapshot: Int? = nil
    ) {
        self.id = id
        self.uri = uri
        self.uuid = uuid
        self.name = name
        self.userName = userName
        self.stateCode = stateCode
        self.stateReasons = stateReasons
        self.impressions = impressions
        self.impressionsCompleted = impressionsCompleted
        self.colorMode = colorMode
        self.quality = quality
        self.timeAtCreation = timeAtCreation
        self.timeAtCompleted = timeAtCompleted
        self.printerUpTimeSnapshot = printerUpTimeSnapshot
    }

    public var stateDisplayName: String {
        switch stateCode {
        case 3: return "Pending"
        case 4: return "Held"
        case 5: return "Printing"
        case 6: return "Paused"
        case 7: return "Canceled"
        case 8: return "Aborted"
        case 9: return "Completed"
        default: return "State \(stateCode)"
        }
    }

    public var isActive: Bool {
        stateCode == 3 || stateCode == 4 || stateCode == 5 || stateCode == 6
    }

    public var isCanceled: Bool {
        stateCode == 7
    }

    public var isAborted: Bool {
        stateCode == 8
    }

    public var isCompletedSuccessfully: Bool {
        stateCode == 9
    }

    public var failureReasonSummary: String? {
        let meaningful = stateReasons.filter {
            let lower = $0.lowercased()
            return lower != "none" && lower != "job-completed-successfully" && lower != "job-printing"
        }
        guard !meaningful.isEmpty else { return nil }
        return meaningful.joined(separator: ", ")
    }

    public var completedAgoSeconds: Int? {
        guard let up = printerUpTimeSnapshot, let done = timeAtCompleted, up >= done else { return nil }
        return up - done
    }
}

public struct BJNPStatusSnapshot: Sendable, Codable, Hashable {
    public var status: String
    public var statusDetail: String
    public var supportCode: String
    public var rawXML: String
    public var rawBSCCe: String
    public var bscceFields: [String: String]
    public var warningCode: String?      // DWS:1499
    public var operatorCallCode: String? // DOC:4,00,1003 -> "1003" (nil when NO)
    public var coverState: String?       // "Closed" or "Open" (true only for cover-open DOC codes 1200/1202/1203)
    public var isCoverOpen: Bool
    public var jobBusy: Bool             // DJS != NO || DBS != NO
    public var inputBin: String?
    public var cartridges: [InkCartridge]

    public init(
        status: String,
        statusDetail: String,
        supportCode: String,
        rawXML: String,
        rawBSCCe: String,
        bscceFields: [String: String],
        warningCode: String?,
        operatorCallCode: String? = nil,
        coverState: String?,
        isCoverOpen: Bool,
        jobBusy: Bool,
        inputBin: String?,
        cartridges: [InkCartridge]
    ) {
        self.status = status
        self.statusDetail = statusDetail
        self.supportCode = supportCode
        self.rawXML = rawXML
        self.rawBSCCe = rawBSCCe
        self.bscceFields = bscceFields
        self.warningCode = warningCode
        self.operatorCallCode = operatorCallCode
        self.coverState = coverState
        self.isCoverOpen = isCoverOpen
        self.jobBusy = jobBusy
        self.inputBin = inputBin
        self.cartridges = cartridges
    }

    /// Active Canon support code from `<ivec:current_support_code>` or `BSCCe` `DOC:` operator call.
    public var activeSupportCode: String? {
        let sc = supportCode.trimmingCharacters(in: .whitespacesAndNewlines)
        if !sc.isEmpty && sc.uppercased() != "NO" && sc != "00" {
            return sc
        }
        if let op = operatorCallCode?.trimmingCharacters(in: .whitespacesAndNewlines),
           !op.isEmpty && op.uppercased() != "NO" && op != "00" {
            return op
        }
        return nil
    }
}

/// Verified Canon PIXMA MX490 support code classification for BJNP `DOC:`, `DWS:`, and `<ivec:current_support_code>`.
public enum CanonSupportCodeCategory: String, Sendable, Hashable {
    case coverOpen
    case paperEmpty
    case paperJam
    case paperMismatch
    case outputTrayClosed
    case inkLow
    case inkEmpty
    case cartridgeError
    case hardwareError
    case other
}

public struct CanonSupportCodeInfo: Sendable, Hashable {
    public let code: String
    public let category: CanonSupportCodeCategory
    public let title: String
    public let explanation: String

    public static let coverOpenCodes: Set<String> = ["1200", "1202", "1203"]
    public static let paperEmptyCodes: Set<String> = ["1000", "1001", "1002", "1003"]
    public static let paperJamCodes: Set<String> = ["1300", "1303", "1304", "1310", "2801"]
    public static let inkLowCodes: Set<String> = ["1499", "1600", "1660"]
    public static let inkEmptyCodes: Set<String> = ["1684", "1686", "1688", "1689"]

    public static func isCoverOpenCode(_ code: String) -> Bool {
        coverOpenCodes.contains(code.trimmingCharacters(in: .whitespacesAndNewlines).uppercased())
    }

    public static func isInkWarningCode(_ code: String) -> Bool {
        let c = code.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        return inkLowCodes.contains(c) || inkEmptyCodes.contains(c)
    }

    public static func describe(_ rawCode: String) -> CanonSupportCodeInfo {
        let code = rawCode.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        switch code {
        case "1000", "1001", "1002", "1003":
            return CanonSupportCodeInfo(
                code: code,
                category: .paperEmpty,
                title: "Out of Paper / Cassette Feed Error (\(code))",
                explanation: "The MX490 front paper cassette is out of paper or failed to feed a sheet. Load plain Letter/A4 paper, seat the front tray firmly, and press OK on the printer."
            )
        case "1200", "1202", "1203":
            return CanonSupportCodeInfo(
                code: code,
                category: .coverOpen,
                title: "Printer Cover Is Open (\(code))",
                explanation: "Close the MX490 top cartridge access cover so printing and scanning can resume."
            )
        case "1250", "1251":
            return CanonSupportCodeInfo(
                code: code,
                category: .outputTrayClosed,
                title: "Paper Output Tray Closed (\(code))",
                explanation: "Open the front paper output tray extension on the MX490 and press OK to resume."
            )
        case "1300", "1303", "1304", "1310", "2801":
            return CanonSupportCodeInfo(
                code: code,
                category: .paperJam,
                title: "Paper Jam Detected (\(code))",
                explanation: "Clear any jammed sheet gently from the front cassette, rear transport, or top ADF feeder, then press OK. Run Roller Cleaning in Maintenance if misfeeds repeat."
            )
        case "1401", "1403", "1405", "1485", "1682":
            return CanonSupportCodeInfo(
                code: code,
                category: .cartridgeError,
                title: "FINE Cartridge Not Recognized (\(code))",
                explanation: "One of the FINE cartridges (PG-245 Black or CL-246 Color) is not seated properly or cannot be recognized. Open the cover and snap both cartridges firmly into place."
            )
        case "1499", "1600", "1660":
            return CanonSupportCodeInfo(
                code: code,
                category: .inkLow,
                title: "Ink Running Low (\(code))",
                explanation: "Canon firmware estimates an ink cartridge is running low. You can keep printing until output fades, then replace the cartridge."
            )
        case "1684", "1686", "1688", "1689":
            return CanonSupportCodeInfo(
                code: code,
                category: .inkEmpty,
                title: "Ink Has Run Out (\(code))",
                explanation: "Canon firmware reports an ink cartridge is empty. Replace the cartridge, or hold the Stop button on the MX490 for 5 seconds to disable ink-level detection."
            )
        case "2110", "2113", "2114":
            return CanonSupportCodeInfo(
                code: code,
                category: .paperMismatch,
                title: "Paper Size or Type Mismatch (\(code))",
                explanation: "The loaded paper size/type doesn't match the print job. Press OK on the MX490 or adjust Paper Setting Mismatch Detection in Maintenance → Custom Settings."
            )
        case "5100", "5200", "6000", "B200", "B203":
            return CanonSupportCodeInfo(
                code: code,
                category: .hardwareError,
                title: "Canon Hardware Service Error (\(code))",
                explanation: "The MX490 reported an internal mechanical or print-head error (\(code)). Check for obstructions, power-cycle the printer, and reconnect."
            )
        default:
            return CanonSupportCodeInfo(
                code: code,
                category: .other,
                title: "Canon Support Code \(code)",
                explanation: "The MX490 reported active operator code \(code). Check the printer LCD panel or try Error Recovery."
            )
        }
    }
}

public struct ScannerCapabilities: Sendable, Codable, Hashable {
    public var scannerName: String
    public var state: String
    public var stateReason: String
    public var formatsSupported: [String]
    public var contentTypesSupported: [String]
    public var platenResolutions: [Int]
    public var platenMinWidth: Int       // thousandths of inch
    public var platenMinHeight: Int
    public var platenMaxWidth: Int
    public var platenMaxHeight: Int
    public var adfSupported: Bool
    public var adfDuplex: Bool
    public var adfResolutions: [Int]
    public var adfMinWidth: Int
    public var adfMinHeight: Int
    public var adfMaxWidth: Int
    public var adfMaxHeight: Int
    public var colorEntries: [String]
    public var compressionQualityMin: Int
    public var compressionQualityMax: Int

    public static let mx490Default = ScannerCapabilities(
        scannerName: "Canon MX490 series Scanner WS",
        state: "Idle",
        stateReason: "None",
        formatsSupported: ["exif"],
        contentTypesSupported: ["Text", "Photo"],
        platenResolutions: [150, 300, 600],
        platenMinWidth: 20,
        platenMinHeight: 20,
        platenMaxWidth: 8500,
        platenMaxHeight: 11680,
        adfSupported: true,
        adfDuplex: false,
        adfResolutions: [150, 300, 600],
        adfMinWidth: 5800,
        adfMinHeight: 5800,
        adfMaxWidth: 8500,
        adfMaxHeight: 14000,
        colorEntries: ["RGB24"],
        compressionQualityMin: 50,
        compressionQualityMax: 50
    )
}

public struct PrinterTelemetry: Sendable, Codable, Hashable {
    public var updatedAt: Date
    public var operationalState: PrinterOperationalState
    public var stateReasons: [String]
    public var isAcceptingJobs: Bool
    public var queuedJobCount: Int
    public var uptimeSeconds: Int
    public var firmwareVersion: String
    public var deviceID: String
    public var cartridges: [InkCartridge]
    public var activeJobs: [PrintJobRecord]
    public var completedJobs: [PrintJobRecord]
    public var bjnpStatus: BJNPStatusSnapshot?
    public var scannerCapabilities: ScannerCapabilities?
    public var wsdFaxState: String?
    public var wsdPrintCapabilitiesXML: String?
    public var privetInfoJSON: String?
    public var privetCapabilitiesJSON: String?
    public var rawIPPAttributes: [String: String]
    public var pagesPerMinute: Int
    public var pagesPerMinuteColor: Int
    public var maxJPEGBytes: Int

    public init(
        updatedAt: Date = Date(),
        operationalState: PrinterOperationalState = .unknown,
        stateReasons: [String] = [],
        isAcceptingJobs: Bool = true,
        queuedJobCount: Int = 0,
        uptimeSeconds: Int = 0,
        firmwareVersion: String = "4.030",
        deviceID: String = "",
        cartridges: [InkCartridge] = [],
        activeJobs: [PrintJobRecord] = [],
        completedJobs: [PrintJobRecord] = [],
        bjnpStatus: BJNPStatusSnapshot? = nil,
        scannerCapabilities: ScannerCapabilities? = nil,
        wsdFaxState: String? = nil,
        wsdPrintCapabilitiesXML: String? = nil,
        privetInfoJSON: String? = nil,
        privetCapabilitiesJSON: String? = nil,
        rawIPPAttributes: [String: String] = [:],
        pagesPerMinute: Int = 6,
        pagesPerMinuteColor: Int = 2,
        maxJPEGBytes: Int = 12_582_912
    ) {
        self.updatedAt = updatedAt
        self.operationalState = operationalState
        self.stateReasons = stateReasons
        self.isAcceptingJobs = isAcceptingJobs
        self.queuedJobCount = queuedJobCount
        self.uptimeSeconds = uptimeSeconds
        self.firmwareVersion = firmwareVersion
        self.deviceID = deviceID
        self.cartridges = cartridges
        self.activeJobs = activeJobs
        self.completedJobs = completedJobs
        self.bjnpStatus = bjnpStatus
        self.scannerCapabilities = scannerCapabilities
        self.wsdFaxState = wsdFaxState
        self.wsdPrintCapabilitiesXML = wsdPrintCapabilitiesXML
        self.privetInfoJSON = privetInfoJSON
        self.privetCapabilitiesJSON = privetCapabilitiesJSON
        self.rawIPPAttributes = rawIPPAttributes
        self.pagesPerMinute = pagesPerMinute
        self.pagesPerMinuteColor = pagesPerMinuteColor
        self.maxJPEGBytes = maxJPEGBytes
    }

    public var colorCartridge: InkCartridge? {
        cartridges.first(where: { $0.isColor })
    }

    public var blackCartridge: InkCartridge? {
        cartridges.first(where: { !$0.isColor })
    }

    public var hasAttentionWarning: Bool {
        cartridges.contains(where: { $0.isLow }) ||
        stateReasons.contains(where: { $0 != "none" }) ||
        (bjnpStatus?.isCoverOpen == true) ||
        (bjnpStatus?.activeSupportCode != nil)
    }

    public var formattedUptime: String {
        guard uptimeSeconds > 0 else { return "—" }
        let days = uptimeSeconds / 86400
        let hours = (uptimeSeconds % 86400) / 3600
        let mins = (uptimeSeconds % 3600) / 60
        if days > 0 { return "\(days)d \(hours)h" }
        if hours > 0 { return "\(hours)h \(mins)m" }
        return "\(mins)m"
    }

    /// Returns `true` only when a user-visible or semantically meaningful telemetry field changed,
    /// ignoring `updatedAt` timestamps and sub-minute `uptimeSeconds` drift so idle polls don't
    /// trigger redundant SwiftUI `@Observable` view invalidations or menu bar redraws.
    public func hasMeaningfulChange(comparedTo other: PrinterTelemetry) -> Bool {
        if operationalState != other.operationalState { return true }
        if stateReasons != other.stateReasons { return true }
        if isAcceptingJobs != other.isAcceptingJobs { return true }
        if queuedJobCount != other.queuedJobCount { return true }
        if firmwareVersion != other.firmwareVersion { return true }
        if deviceID != other.deviceID { return true }
        if cartridges != other.cartridges { return true }
        if activeJobs != other.activeJobs { return true }
        if completedJobs != other.completedJobs { return true }
        if bjnpStatus != other.bjnpStatus { return true }
        if scannerCapabilities != other.scannerCapabilities { return true }
        if wsdFaxState != other.wsdFaxState { return true }
        if wsdPrintCapabilitiesXML != other.wsdPrintCapabilitiesXML { return true }
        if privetInfoJSON != other.privetInfoJSON { return true }
        if privetCapabilitiesJSON != other.privetCapabilitiesJSON { return true }
        if formattedUptime != other.formattedUptime { return true }
        if rawIPPAttributes.count != other.rawIPPAttributes.count { return true }
        return false
    }
}

// MARK: - Print Settings & Media Catalog (Verified Against MX490 media-col-database + PPD)

public enum MediaSizePreset: String, CaseIterable, Identifiable, Sendable, Codable {
    case letter = "na_letter_8.5x11in"
    case a4 = "iso_a4_210x297mm"
    case photo4x6 = "na_index-4x6_4x6in"
    case photo5x7 = "na_5x7_5x7in"
    case photo8x10 = "na_govt-letter_8x10in"
    case legal = "na_legal_8.5x14in"
    case a5 = "iso_a5_148x210mm"
    case jisB5 = "jis_b5_182x257mm"
    case env10 = "na_number-10_4.125x9.5in"
    case envDL = "iso_dl_110x220mm"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .letter: return "US Letter (8.5 × 11 in)"
        case .a4: return "A4 (210 × 297 mm)"
        case .photo4x6: return "4 × 6 in Photo"
        case .photo5x7: return "5 × 7 in Photo"
        case .photo8x10: return "8 × 10 in Photo"
        case .legal: return "US Legal (8.5 × 14 in)"
        case .a5: return "A5 (148 × 210 mm)"
        case .jisB5: return "JIS B5 (182 × 257 mm)"
        case .env10: return "Envelope #10"
        case .envDL: return "Envelope DL"
        }
    }

    public var shortName: String {
        switch self {
        case .letter: return "Letter"
        case .a4: return "A4"
        case .photo4x6: return "4×6"
        case .photo5x7: return "5×7"
        case .photo8x10: return "8×10"
        case .legal: return "Legal"
        case .a5: return "A5"
        case .jisB5: return "B5"
        case .env10: return "Env #10"
        case .envDL: return "Env DL"
        }
    }

    /// Dimensions in hundredths of a millimeter (IPP standard units).
    public var dimensionsHundredthsMM: (x: Int, y: Int) {
        switch self {
        case .letter: return (21590, 27940)
        case .a4: return (21000, 29700)
        case .photo4x6: return (10160, 15240)
        case .photo5x7: return (12700, 17780)
        case .photo8x10: return (20320, 25400)
        case .legal: return (21590, 35560)
        case .a5: return (14800, 21000)
        case .jisB5: return (18200, 25700)
        case .env10: return (10477, 24130)
        case .envDL: return (11000, 22000)
        }
    }

    /// Verified margins in hundredths of a millimeter from MX490 `media-col-database`.
    public var standardMarginsHundredthsMM: (left: Int, right: Int, top: Int, bottom: Int) {
        switch self {
        case .letter, .legal: return (640, 630, 500, 500)
        case .env10, .envDL: return (560, 560, 800, 2900)
        default: return (340, 340, 500, 500)
        }
    }

    public var supportsBorderless: Bool {
        switch self {
        case .letter, .a4, .photo4x6, .photo5x7, .photo8x10: return true
        case .legal, .a5, .jisB5, .env10, .envDL: return false
        }
    }

    /// Exact pixel dimensions at 600 DPI (matches Apple CUPS `cgpdftoraster` / `rastertourf`).
    public var pixelSize600DPI: (width: Int, height: Int) {
        let d = dimensionsHundredthsMM
        let w = Int((Double(d.x) / 2540.0 * 600.0).rounded())
        let h = Int((Double(d.y) / 2540.0 * 600.0).rounded())
        return (w, h)
    }

    /// Page size in PostScript points (72 pt/in).
    public var sizeInPoints: CGSize {
        let d = dimensionsHundredthsMM
        return CGSize(
            width: Double(d.x) / 2540.0 * 72.0,
            height: Double(d.y) / 2540.0 * 72.0
        )
    }
}

public enum PrintMediaType: String, CaseIterable, Identifiable, Sendable, Codable {
    case auto = "any"
    case plain = "stationery"
    case photographic = "photographic"
    case envelope = "envelope"

    public var id: String { rawValue }
    public var displayName: String {
        switch self {
        case .auto: return "Auto / Plain"
        case .plain: return "Plain Paper"
        case .photographic: return "Photo Paper"
        case .envelope: return "Envelope"
        }
    }
}

public enum PrintColorMode: String, CaseIterable, Identifiable, Sendable, Codable {
    case color = "color"
    case monochrome = "monochrome"
    case auto = "auto"
    case autoMonochrome = "auto-monochrome"

    public var id: String { rawValue }
    public var displayName: String {
        switch self {
        case .color: return "Color"
        case .monochrome: return "Black & White"
        case .auto: return "Auto"
        case .autoMonochrome: return "Auto B&W"
        }
    }

    public var rendersGrayscale: Bool {
        self == .monochrome || self == .autoMonochrome
    }
}

public enum PrintQuality: Int, CaseIterable, Identifiable, Sendable, Codable {
    case normal = 4
    case high = 5

    public var id: Int { rawValue }
    public var displayName: String {
        switch self {
        case .normal: return "Normal"
        case .high: return "High"
        }
    }
}

public enum PrintScalingMode: String, CaseIterable, Identifiable, Sendable, Codable {
    case fit = "fit"
    case fill = "fill"
    case auto = "auto"
    case none = "none"

    public var id: String { rawValue }
    public var displayName: String {
        switch self {
        case .fit: return "Fit to Page"
        case .fill: return "Fill Page"
        case .auto: return "Auto"
        case .none: return "Original Size (100%)"
        }
    }
}

public enum RasterTransportFormat: String, CaseIterable, Identifiable, Sendable, Codable {
    case auto = "auto"
    case appleRasterURF = "image/urf"
    case directJPEG = "image/jpeg"

    public var id: String { rawValue }
    public var displayName: String {
        switch self {
        case .auto: return "Auto (URF / JPEG)"
        case .appleRasterURF: return "Apple Raster (UNIRAST)"
        case .directJPEG: return "Direct JPEG"
        }
    }
}

public enum PrintPageSelectionMode: String, CaseIterable, Identifiable, Sendable, Codable {
    case all = "all"
    case odd = "odd"
    case even = "even"
    case custom = "custom"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .all: return "All"
        case .odd: return "Odd pages only"
        case .even: return "Even pages only"
        case .custom: return "Custom"
        }
    }
}

public enum PrintPageSelectionError: Error, LocalizedError, Sendable, Equatable {
    case emptyCustomInput
    case invalidSyntax(String)
    case emptySegment
    case outOfBounds(page: Int, maxPage: Int)
    case noMatchingPagesInMode(mode: PrintPageSelectionMode, totalPages: Int)
    case tooManySelectedPages(limit: Int)

    public var errorDescription: String? {
        switch self {
        case .emptyCustomInput:
            return "Enter pages to print (e.g. 1-5, 8, 11-13)."
        case .emptySegment:
            return "Remove extra commas or enter a page number (e.g. 1-5, 8, 11-13)."
        case .invalidSyntax(let token):
            return "Invalid page specification '\(token)'. Use numbers or ranges like 1-5, 8, 11-13."
        case .outOfBounds(let page, let maxPage):
            if maxPage <= 1 {
                return "Page \(page) is out of range. This document has 1 page."
            }
            return "Page \(page) is out of range. Enter values between 1 and \(maxPage)."
        case .noMatchingPagesInMode(let mode, let totalPages):
            if mode == .even && totalPages == 1 {
                return "This document has no even pages (1 page total)."
            }
            return "No pages match '\(mode.displayName)' for this \(totalPages)-page document."
        case .tooManySelectedPages(let limit):
            return "Too many pages selected (maximum \(limit) pages per job)."
        }
    }
}

public struct ResolvedPrintPages: Sendable, Equatable {
    /// 1-based page numbers in the exact user-specified order (before `reversePageOrder`).
    public let oneBasedPages: [Int]

    public init(oneBasedPages: [Int]) {
        self.oneBasedPages = oneBasedPages
    }

    /// 0-based page indices in the exact user-specified order (before `reversePageOrder`).
    public var zeroBasedIndices: [Int] {
        oneBasedPages.map { $0 - 1 }
    }

    public var count: Int {
        oneBasedPages.count
    }

    public var containsDuplicates: Bool {
        Set(oneBasedPages).count != oneBasedPages.count
    }

    /// 1-based page numbers in physical submission order (applying `reversePageOrder` when > 1 page).
    public func printOrderPages(reverse: Bool) -> [Int] {
        (reverse && oneBasedPages.count > 1) ? Array(oneBasedPages.reversed()) : oneBasedPages
    }

    /// 0-based page indices in physical submission order (applying `reversePageOrder` when > 1 page).
    public func printOrderIndices(reverse: Bool) -> [Int] {
        printOrderPages(reverse: reverse).map { $0 - 1 }
    }

    public var compactSummary: String {
        Self.formatCompact(oneBasedPages)
    }

    /// Collapses consecutive ascending or descending runs of 3+ pages into ranges (e.g. `1-5, 8, 11-13` or `5-3`).
    public static func formatCompact(_ pages: [Int], maxItems: Int? = nil) -> String {
        guard !pages.isEmpty else { return "—" }
        var parts: [String] = []
        var i = 0
        while i < pages.count {
            let start = pages[i]
            var end = start
            if i + 1 < pages.count {
                let step = pages[i + 1] - start
                if step == 1 || step == -1 {
                    while i + 1 < pages.count && pages[i + 1] - pages[i] == step {
                        i += 1
                        end = pages[i]
                    }
                }
            }
            if start == end {
                parts.append("\(start)")
            } else if abs(end - start) == 1 {
                parts.append("\(start), \(end)")
            } else {
                parts.append("\(start)-\(end)")
            }
            i += 1
        }
        if let maxItems, parts.count > maxItems {
            return parts.prefix(maxItems).joined(separator: ", ") + ", …"
        }
        return parts.joined(separator: ", ")
    }
}

public enum PrintPageSelectionParser {
    /// Safety cap for repeated custom page expansions (e.g. repeating "1-100" many times).
    public static let maxCustomExpansionCount = 500

    public static func parse(_ raw: String, totalPages: Int) throws -> ResolvedPrintPages {
        guard totalPages >= 1 else {
            throw PrintPageSelectionError.noMatchingPagesInMode(mode: .custom, totalPages: 0)
        }
        let trimmedInput = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedInput.isEmpty else {
            throw PrintPageSelectionError.emptyCustomInput
        }

        let maxAllowed = max(totalPages, maxCustomExpansionCount)
        let rawSegments = trimmedInput.split(separator: ",", omittingEmptySubsequences: false)
        var result: [Int] = []

        for rawSegment in rawSegments {
            let token = rawSegment.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !token.isEmpty else {
                throw PrintPageSelectionError.emptySegment
            }

            // Normalize typographic en-dash to ASCII hyphen for copy-pasted ranges.
            let normalized = token.replacingOccurrences(of: "\u{2013}", with: "-")
            let bounds = normalized.split(separator: "-", omittingEmptySubsequences: false)

            switch bounds.count {
            case 1:
                let page = try parsePositiveInt(String(bounds[0]), rawToken: token)
                guard (1...totalPages).contains(page) else {
                    throw PrintPageSelectionError.outOfBounds(page: page, maxPage: totalPages)
                }
                guard result.count < maxAllowed else {
                    throw PrintPageSelectionError.tooManySelectedPages(limit: maxAllowed)
                }
                result.append(page)

            case 2:
                let start = try parsePositiveInt(String(bounds[0]), rawToken: token)
                let end = try parsePositiveInt(String(bounds[1]), rawToken: token)
                guard (1...totalPages).contains(start) else {
                    throw PrintPageSelectionError.outOfBounds(page: start, maxPage: totalPages)
                }
                guard (1...totalPages).contains(end) else {
                    throw PrintPageSelectionError.outOfBounds(page: end, maxPage: totalPages)
                }
                let spanCount = abs(end - start) + 1
                guard result.count + spanCount <= maxAllowed else {
                    throw PrintPageSelectionError.tooManySelectedPages(limit: maxAllowed)
                }
                if start <= end {
                    result.append(contentsOf: start...end)
                } else {
                    result.append(contentsOf: stride(from: start, through: end, by: -1))
                }

            default:
                throw PrintPageSelectionError.invalidSyntax(token)
            }
        }

        guard !result.isEmpty else {
            throw PrintPageSelectionError.emptyCustomInput
        }
        return ResolvedPrintPages(oneBasedPages: result)
    }

    private static func parsePositiveInt(_ rawPart: String, rawToken: String) throws -> Int {
        let part = rawPart.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !part.isEmpty,
              part.allSatisfy({ $0.isASCII && $0.isNumber }),
              let value = Int(part) else {
            throw PrintPageSelectionError.invalidSyntax(rawToken)
        }
        return value
    }
}

public struct PrintJobSettings: Sendable, Codable, Hashable {
    public var mediaSize: MediaSizePreset = .letter
    public var borderless: Bool = false
    public var mediaType: PrintMediaType = .auto
    public var colorMode: PrintColorMode = .color
    public var quality: PrintQuality = .normal
    public var copies: Int = 1                    // Strictly clamped 1...99 (firmware hangs at >=100!)
    public var scaling: PrintScalingMode = .fit
    public var reversePageOrder: Bool = true      // Matches MX490 Face-Up DefaultOutputOrder: Reverse
    public var useIPPS: Bool = false              // Default plaintext :631; :443 also verified live
    public var rasterFormat: RasterTransportFormat = .auto
    public var pageSelectionMode: PrintPageSelectionMode = .all
    public var customPageRange: String = ""
    public var pageRangeStart: Int? = nil         // Legacy 1-based inclusive bounds (honored when mode == .all)
    public var pageRangeEnd: Int? = nil

    public init() {}

    public var clampedCopies: Int {
        max(1, min(99, copies))
    }

    public var effectiveBorderless: Bool {
        borderless && mediaSize.supportsBorderless
    }

    public func resolvedPages(totalPages: Int) throws -> ResolvedPrintPages {
        guard totalPages >= 1 else {
            throw PrintPageSelectionError.noMatchingPagesInMode(mode: pageSelectionMode, totalPages: 0)
        }
        switch pageSelectionMode {
        case .all:
            if pageRangeStart != nil || pageRangeEnd != nil {
                let rawStart = pageRangeStart ?? 1
                let rawEnd = pageRangeEnd ?? totalPages
                if rawStart < 1 || rawStart > totalPages {
                    throw PrintPageSelectionError.outOfBounds(page: rawStart, maxPage: totalPages)
                }
                if rawEnd < 1 || rawEnd > totalPages {
                    throw PrintPageSelectionError.outOfBounds(page: rawEnd, maxPage: totalPages)
                }
                guard rawStart <= rawEnd else {
                    throw PrintPageSelectionError.noMatchingPagesInMode(mode: .all, totalPages: totalPages)
                }
                return ResolvedPrintPages(oneBasedPages: Array(rawStart...rawEnd))
            }
            return ResolvedPrintPages(oneBasedPages: Array(1...totalPages))
        case .odd:
            let odd = Array(stride(from: 1, through: totalPages, by: 2))
            guard !odd.isEmpty else {
                throw PrintPageSelectionError.noMatchingPagesInMode(mode: .odd, totalPages: totalPages)
            }
            return ResolvedPrintPages(oneBasedPages: odd)
        case .even:
            let even = totalPages >= 2 ? Array(stride(from: 2, through: totalPages, by: 2)) : []
            guard !even.isEmpty else {
                throw PrintPageSelectionError.noMatchingPagesInMode(mode: .even, totalPages: totalPages)
            }
            return ResolvedPrintPages(oneBasedPages: even)
        case .custom:
            return try PrintPageSelectionParser.parse(customPageRange, totalPages: totalPages)
        }
    }

    public func pageSelectionError(totalPages: Int) -> PrintPageSelectionError? {
        do {
            _ = try resolvedPages(totalPages: totalPages)
            return nil
        } catch let error as PrintPageSelectionError {
            return error
        } catch {
            return .invalidSyntax(customPageRange)
        }
    }
}

public struct PrintPreflightResult: Sendable, Hashable {
    public var formatUsed: String
    public var pageCount: Int
    public var selectedPages: [Int]
    public var printOrderPages: [Int]
    public var pixelWidth: Int
    public var pixelHeight: Int
    public var payloadBytes: Int
    public var ippValidationStatus: UInt16
    public var ippValidationMessage: String
    public var warnings: [String]

    public init(
        formatUsed: String,
        pageCount: Int,
        selectedPages: [Int] = [],
        printOrderPages: [Int] = [],
        pixelWidth: Int,
        pixelHeight: Int,
        payloadBytes: Int,
        ippValidationStatus: UInt16,
        ippValidationMessage: String,
        warnings: [String]
    ) {
        self.formatUsed = formatUsed
        self.pageCount = pageCount
        self.selectedPages = selectedPages
        self.printOrderPages = printOrderPages
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.payloadBytes = payloadBytes
        self.ippValidationStatus = ippValidationStatus
        self.ippValidationMessage = ippValidationMessage
        self.warnings = warnings
    }
}

// MARK: - Scan Settings & Results (WSD Scan Verified Limits)

public enum ScanInputSource: String, CaseIterable, Identifiable, Sendable, Codable {
    case platen = "Platen"
    case adf = "ADF"

    public var id: String { rawValue }
    public var displayName: String {
        switch self {
        case .platen: return "Flatbed (Platen)"
        case .adf: return "Document Feeder (ADF)"
        }
    }
}

public enum ScanResolutionDPI: Int, CaseIterable, Identifiable, Sendable, Codable {
    case dpi150 = 150
    case dpi300 = 300
    case dpi600 = 600

    public var id: Int { rawValue }
    public var displayName: String {
        switch self {
        case .dpi150: return "150 DPI (Fast)"
        case .dpi300: return "300 DPI (Standard)"
        case .dpi600: return "600 DPI (Archival)"
        }
    }
}

public enum ScanContentType: String, CaseIterable, Identifiable, Sendable, Codable {
    case text = "Text"
    case photo = "Photo"

    public var id: String { rawValue }
    public var displayName: String {
        switch self {
        case .text: return "Document / Text"
        case .photo: return "Photo"
        }
    }
}

public enum ScanPostColorMode: String, CaseIterable, Identifiable, Sendable, Codable {
    case documentBW = "B/W"
    case documentColor = "Color"
    case grayscale = "Grayscale"
    case photo = "Photo"

    public var id: String { rawValue }

    public var shortLabel: String {
        switch self {
        case .documentBW: return "B/W"
        case .documentColor: return "Color"
        case .grayscale: return "Gray"
        case .photo: return "Photo"
        }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        switch raw {
        case "Document B&W", "B/W": self = .documentBW
        case "Color": self = .documentColor
        case "Grayscale", "Gray": self = .grayscale
        case "Photo": self = .photo
        default: self = .documentColor
        }
    }
}

/// Normalized crop rectangle in top-left origin coordinates (`0...1`), applied in the page's rotated space.
public struct ScanCropRect: Sendable, Codable, Hashable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public static let full = ScanCropRect(x: 0, y: 0, width: 1, height: 1)

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    public var isFullImage: Bool {
        x <= 0.002 && y <= 0.002 && width >= 0.996 && height >= 0.996
    }

    public func clamped(minSize: Double = 0.08) -> ScanCropRect {
        let clampedX = max(0, min(x, 1.0 - minSize))
        let clampedY = max(0, min(y, 1.0 - minSize))
        let clampedW = max(minSize, min(width, 1.0 - clampedX))
        let clampedH = max(minSize, min(height, 1.0 - clampedY))
        return ScanCropRect(x: clampedX, y: clampedY, width: clampedW, height: clampedH)
    }
}

public enum ScanRegionPreset: String, CaseIterable, Identifiable, Sendable, Codable {
    case fullPlaten = "Full Platen (8.5 × 11.68\")"
    case letter = "US Letter (8.5 × 11\")"
    case a4 = "A4 (8.27 × 11.68\")"
    case legal = "US Legal (8.5 × 14\" ADF)"
    case photo4x6 = "4 × 6 in Photo"
    case photo5x7 = "5 × 7 in Photo"
    case custom = "Custom Region"

    public var id: String { rawValue }

    /// Region in thousandths of an inch (WSD standard unit).
    public var rectThousandthsInch: (x: Int, y: Int, w: Int, h: Int) {
        switch self {
        case .fullPlaten: return (0, 0, 8500, 11680)
        case .letter: return (0, 0, 8500, 11000)
        case .a4: return (0, 0, 8268, 11680)
        case .legal: return (0, 0, 8500, 14000)
        case .photo4x6: return (0, 0, 4000, 6000)
        case .photo5x7: return (0, 0, 5000, 7000)
        case .custom: return (0, 0, 8500, 11000)
        }
    }
}

public struct ScanJobSettings: Sendable, Codable, Hashable {
    public var source: ScanInputSource = .platen
    public var dpi: ScanResolutionDPI = .dpi300
    public var contentType: ScanContentType = .text
    public var postColorMode: ScanPostColorMode = .documentColor
    public var filterIntensity: Int = 3          // 1 (Darkest/Bold) ... 5 (Lightest/Clean)
    public var autoCropOnScan: Bool = false
    public var regionPreset: ScanRegionPreset = .letter
    public var xOffsetThousandths: Int = 0
    public var yOffsetThousandths: Int = 0
    public var widthThousandths: Int = 8500
    public var heightThousandths: Int = 11000
    public var scanAllADFPages: Bool = true

    public init() {}

    /// Strictly clamps coordinates against live MX490 hardware bounds (firmware silently clamps otherwise).
    public func clampedRegion(using caps: ScannerCapabilities = .mx490Default) -> (x: Int, y: Int, w: Int, h: Int) {
        let raw = regionPreset == .custom
            ? (xOffsetThousandths, yOffsetThousandths, widthThousandths, heightThousandths)
            : regionPreset.rectThousandthsInch
        let minW = source == .adf ? caps.adfMinWidth : caps.platenMinWidth
        let minH = source == .adf ? caps.adfMinHeight : caps.platenMinHeight
        let maxW = source == .adf ? caps.adfMaxWidth : caps.platenMaxWidth
        let maxH = source == .adf ? caps.adfMaxHeight : caps.platenMaxHeight

        let x = max(0, min(raw.0, maxW - minW))
        let y = max(0, min(raw.1, maxH - minH))
        let w = max(minW, min(raw.2, maxW - x))
        let h = max(minH, min(raw.3, maxH - y))
        return (x, y, w, h)
    }

    public var estimatedPixels: (width: Int, height: Int) {
        let r = clampedRegion()
        return (
            Int((Double(r.w) / 1000.0 * Double(dpi.rawValue)).rounded()),
            Int((Double(r.h) / 1000.0 * Double(dpi.rawValue)).rounded())
        )
    }
}

/// Per-page live canvas zoom & pan state so every page remembers its framing across page/tab switches
/// and can be combined cleanly during multi-page export, stitching, and printing.
public struct ScanViewportState: Sendable, Codable, Hashable {
    public var zoomScale: Double
    public var panX: Double
    public var panY: Double
    public var fittedX: Double
    public var fittedY: Double
    public var fittedW: Double
    public var fittedH: Double
    public var availX: Double
    public var availY: Double
    public var availW: Double
    public var availH: Double
    public var boundsW: Double
    public var boundsH: Double

    public static let identity = ScanViewportState()

    public init(
        zoomScale: Double = 1.0,
        panX: Double = 0.0,
        panY: Double = 0.0,
        fittedRect: CGRect = .zero,
        availableRect: CGRect = .zero,
        canvasBounds: CGRect = .zero
    ) {
        self.zoomScale = zoomScale
        self.panX = panX
        self.panY = panY
        self.fittedX = Double(fittedRect.origin.x)
        self.fittedY = Double(fittedRect.origin.y)
        self.fittedW = Double(fittedRect.size.width)
        self.fittedH = Double(fittedRect.size.height)
        self.availX = Double(availableRect.origin.x)
        self.availY = Double(availableRect.origin.y)
        self.availW = Double(availableRect.size.width)
        self.availH = Double(availableRect.size.height)
        self.boundsW = Double(canvasBounds.size.width)
        self.boundsH = Double(canvasBounds.size.height)
    }

    public var isZoomed: Bool {
        abs(zoomScale - 1.0) > 0.02
    }

    public var zoomPercent: Int {
        Int((zoomScale * 100.0).rounded())
    }

    public var panOffset: CGSize {
        CGSize(width: panX, height: panY)
    }

    public var fittedRect: CGRect {
        CGRect(x: fittedX, y: fittedY, width: fittedW, height: fittedH)
    }

    public var availableRect: CGRect {
        CGRect(x: availX, y: availY, width: availW, height: availH)
    }

    public var canvasBounds: CGRect {
        CGRect(x: 0, y: 0, width: boundsW, height: boundsH)
    }
}

public struct ScannedPage: Identifiable, Sendable, Hashable {
    public let id: UUID
    public var pageNumber: Int
    public var rawJPEGData: Data
    public var dpi: Int
    public var rotationDegrees: Int      // 0, 90, 180, 270
    public var straightenDegrees: Double // -15.0 ... +15.0
    public var postColorMode: ScanPostColorMode
    public var filterIntensity: Int      // 1 (Darkest/Bold) ... 5 (Lightest/Clean)
    public var brightness: Double        // -0.35 ... 0.35
    public var contrast: Double          // 0.6 ... 1.8
    public var sharpness: Double         // 0.0 ... 1.5
    public var cropRect: ScanCropRect
    public var contentScale: Double      // 0.25 ... 1.0 (1.0 = full page, <1.0 = centered on white page with margins)
    public var viewportState: ScanViewportState
    public var includedInExport: Bool
    public var acquiredAt: Date

    public init(
        id: UUID = UUID(),
        pageNumber: Int,
        rawJPEGData: Data,
        dpi: Int,
        rotationDegrees: Int = 0,
        straightenDegrees: Double = 0.0,
        postColorMode: ScanPostColorMode = .documentColor,
        filterIntensity: Int = 3,
        brightness: Double = 0.0,
        contrast: Double = 1.0,
        sharpness: Double = 0.0,
        cropRect: ScanCropRect = .full,
        contentScale: Double = 1.0,
        viewportState: ScanViewportState = .identity,
        includedInExport: Bool = true,
        acquiredAt: Date = Date()
    ) {
        self.id = id
        self.pageNumber = pageNumber
        self.rawJPEGData = rawJPEGData
        self.dpi = dpi
        self.rotationDegrees = rotationDegrees
        self.straightenDegrees = straightenDegrees
        self.postColorMode = postColorMode
        self.filterIntensity = max(1, min(5, filterIntensity))
        self.brightness = brightness
        self.contrast = contrast
        self.sharpness = sharpness
        self.cropRect = cropRect.clamped()
        self.contentScale = max(0.25, min(1.0, contentScale))
        self.viewportState = viewportState
        self.includedInExport = includedInExport
        self.acquiredAt = acquiredAt
    }

    /// Returns a copy of this page with its live canvas zoom & pan baked into `cropRect` / `contentScale`
    /// (preserving rotation, straighten, filter, intensity, brightness, contrast, sharpness, and DPI).
    public func withLiveZoomApplied() -> ScannedPage {
        guard viewportState.isZoomed else { return self }
        let fitted = viewportState.fittedW > 1
            ? viewportState.fittedRect
            : CGRect(x: 0, y: 0, width: 400, height: 500)
        let available = viewportState.availW > 1 ? viewportState.availableRect : fitted
        let bounds = viewportState.boundsW > 1 ? viewportState.canvasBounds : available
        let framing = ScanCanvasZoom.appliedFraming(
            cropRect: cropRect,
            contentScale: contentScale,
            zoomScale: CGFloat(viewportState.zoomScale),
            panOffset: viewportState.panOffset,
            fittedRect: fitted,
            availableRect: available,
            canvasBounds: bounds
        )
        var copy = self
        copy.cropRect = framing.cropRect
        copy.contentScale = framing.contentScale
        copy.viewportState = .identity
        return copy
    }

    public mutating func resetEnhancements() {
        rotationDegrees = 0
        straightenDegrees = 0.0
        postColorMode = .photo
        filterIntensity = 3
        brightness = 0.0
        contrast = 1.0
        sharpness = 0.0
        cropRect = .full
        contentScale = 1.0
        viewportState = .identity
    }
}

/// Pure geometry helpers for interactive Scan Canvas zooming and panning.
public enum ScanCanvasZoom {
    public static let minScale: CGFloat = 0.25
    public static let maxScale: CGFloat = 6.0
    public static let stepFactor: CGFloat = 1.25

    public static func clampScale(_ scale: CGFloat) -> CGFloat {
        max(minScale, min(maxScale, scale))
    }

    public static func zoomIn(from current: CGFloat) -> CGFloat {
        clampScale(current * stepFactor)
    }

    public static func zoomOut(from current: CGFloat) -> CGFloat {
        clampScale(current / stepFactor)
    }

    /// Clamps pan offset so the zoomed image stays reachable and re-centers cleanly when it fits within the viewport.
    public static func clampPan(
        _ pan: CGSize,
        fittedSize: CGSize,
        scale: CGFloat,
        viewportSize: CGSize
    ) -> CGSize {
        let scaledW = fittedSize.width * scale
        let scaledH = fittedSize.height * scale
        let maxPanX = max(0, (scaledW - viewportSize.width) / 2 + 24)
        let maxPanY = max(0, (scaledH - viewportSize.height) / 2 + 24)
        return CGSize(
            width: scaledW <= viewportSize.width ? 0 : max(-maxPanX, min(maxPanX, pan.width)),
            height: scaledH <= viewportSize.height ? 0 : max(-maxPanY, min(maxPanY, pan.height))
        )
    }

    /// Computes a new `(scale, pan)` pair that keeps `anchor` (in canvas coordinates) visually stationary while zooming.
    public static func zoomed(
        currentScale: CGFloat,
        currentPan: CGSize,
        to targetScale: CGFloat,
        around anchor: CGPoint?,
        fittedRect: CGRect,
        viewportSize: CGSize
    ) -> (scale: CGFloat, pan: CGSize) {
        let newScale = clampScale(targetScale)
        guard currentScale > 0 else { return (newScale, .zero) }
        let ratio = newScale / currentScale
        let rawPan: CGSize
        if let anchor {
            rawPan = CGSize(
                width: (anchor.x - fittedRect.midX) * (1 - ratio) + currentPan.width * ratio,
                height: (anchor.y - fittedRect.midY) * (1 - ratio) + currentPan.height * ratio
            )
        } else {
            rawPan = CGSize(
                width: currentPan.width * ratio,
                height: currentPan.height * ratio
            )
        }
        let clamped = clampPan(rawPan, fittedSize: fittedRect.size, scale: newScale, viewportSize: viewportSize)
        return (newScale, clamped)
    }

    /// Converts the active canvas zoom & pan state into updated page framing (`cropRect` and `contentScale`):
    /// - Zoomed in (`zoomScale > 1.0`): crops to the exact region visible inside the canvas, losslessly composed with `cropRect`.
    /// - Zoomed out (`zoomScale < 1.0`): shrinks the scan inside a white page (`contentScale`) with margins around it.
    public static func appliedFraming(
        cropRect: ScanCropRect,
        contentScale: Double,
        zoomScale: CGFloat,
        panOffset: CGSize,
        fittedRect: CGRect,
        availableRect: CGRect,
        canvasBounds: CGRect
    ) -> (cropRect: ScanCropRect, contentScale: Double) {
        let clampedContentScale = max(0.25, min(1.0, contentScale))
        guard abs(zoomScale - 1.0) > 0.005 else {
            return (cropRect, clampedContentScale)
        }

        // Zoomed out (< 100%): shrink the scan on its white page canvas (adding clean white margins)
        if zoomScale < 1.0 {
            let newScale = max(0.25, min(1.0, clampedContentScale * Double(zoomScale)))
            return (cropRect, newScale)
        }

        // Zoomed in (> 100%): compute the exact visible sub-rectangle inside the displayed page
        let clampedPan = clampPan(
            panOffset,
            fittedSize: fittedRect.size,
            scale: zoomScale,
            viewportSize: availableRect.size
        )
        let scaledW = fittedRect.width * zoomScale
        let scaledH = fittedRect.height * zoomScale
        let displayRect = CGRect(
            x: fittedRect.midX - scaledW / 2 + clampedPan.width,
            y: fittedRect.midY - scaledH / 2 + clampedPan.height,
            width: scaledW,
            height: scaledH
        )

        var visible = displayRect.intersection(canvasBounds)
        // If a very slight zoom still sits inside the canvas outer padding, fall back to availableRect
        if visible.isNull || (visible.width >= displayRect.width * 0.995 && visible.height >= displayRect.height * 0.995) {
            visible = displayRect.intersection(availableRect)
        }
        guard !visible.isNull, visible.width > 1, visible.height > 1,
              displayRect.width > 1, displayRect.height > 1 else {
            return (cropRect, clampedContentScale)
        }

        let vx0 = max(0.0, min(1.0, Double((visible.minX - displayRect.minX) / displayRect.width)))
        let vy0 = max(0.0, min(1.0, Double((visible.minY - displayRect.minY) / displayRect.height)))
        let vx1 = max(0.0, min(1.0, Double((visible.maxX - displayRect.minX) / displayRect.width)))
        let vy1 = max(0.0, min(1.0, Double((visible.maxY - displayRect.minY) / displayRect.height)))
        let vw = vx1 - vx0
        let vh = vy1 - vy0
        guard vw > 0.01, vh > 0.01 else {
            return (cropRect, clampedContentScale)
        }

        // Standard full-canvas page (no white margins): compose directly into normalized cropRect
        if clampedContentScale >= 0.999 {
            let composed = ScanCropRect(
                x: cropRect.x + vx0 * cropRect.width,
                y: cropRect.y + vy0 * cropRect.height,
                width: vw * cropRect.width,
                height: vh * cropRect.height
            ).clamped(minSize: 0.05)
            return (composed, 1.0)
        }

        // Page already has centered white margins (`clampedContentScale < 1.0`):
        let margin = (1.0 - clampedContentScale) / 2.0
        let contentEnd = 1.0 - margin

        // If the zoomed viewport still encloses the full inner scan, just trim white margins by raising contentScale
        if vx0 <= margin + 0.002 && vx1 >= contentEnd - 0.002 &&
           vy0 <= margin + 0.002 && vy1 >= contentEnd - 0.002 {
            let raised = min(1.0, clampedContentScale / max(vw, vh))
            return (cropRect, raised)
        }

        // Otherwise map visible viewport into content-local normalized coordinates and crop into the scan
        let lx0 = max(0.0, min(1.0, (vx0 - margin) / clampedContentScale))
        let ly0 = max(0.0, min(1.0, (vy0 - margin) / clampedContentScale))
        let lx1 = max(0.0, min(1.0, (vx1 - margin) / clampedContentScale))
        let ly1 = max(0.0, min(1.0, (vy1 - margin) / clampedContentScale))
        guard (lx1 - lx0) >= 0.05, (ly1 - ly0) >= 0.05 else {
            return (cropRect, clampedContentScale)
        }
        let composed = ScanCropRect(
            x: cropRect.x + lx0 * cropRect.width,
            y: cropRect.y + ly0 * cropRect.height,
            width: (lx1 - lx0) * cropRect.width,
            height: (ly1 - ly0) * cropRect.height
        ).clamped(minSize: 0.05)
        return (composed, 1.0)
    }
}

// MARK: - Timed Series Scan (Configurable Auto-Interval Multi-Scan)

public enum TimedScanCountMode: String, CaseIterable, Identifiable, Sendable, Codable {
    case fixed = "Fixed Count"
    case untilStopped = "Until Stopped"

    public var id: String { rawValue }
}

public struct TimedScanSeriesConfig: Sendable, Codable, Hashable {
    public static let minIntervalSeconds: Int = 10
    public static let maxIntervalSeconds: Int = 60
    public static let presetIntervals: [Int] = [10, 15, 20, 30, 45, 60]

    public static let minTotalScans: Int = 2
    public static let maxTotalScans: Int = 99
    public static let presetTotalScans: [Int] = [2, 3, 5, 10, 15, 20]

    public var enabled: Bool
    public var intervalSeconds: Int
    public var countMode: TimedScanCountMode
    public var totalScans: Int
    public var delayBeforeFirstScan: Bool
    public var playSoundCues: Bool

    public init(
        enabled: Bool = false,
        intervalSeconds: Int = 15,
        countMode: TimedScanCountMode = .fixed,
        totalScans: Int = 5,
        delayBeforeFirstScan: Bool = false,
        playSoundCues: Bool = true
    ) {
        self.enabled = enabled
        self.intervalSeconds = Self.clampInterval(intervalSeconds)
        self.countMode = countMode
        self.totalScans = Self.clampTotalScans(totalScans)
        self.delayBeforeFirstScan = delayBeforeFirstScan
        self.playSoundCues = playSoundCues
    }

    public static func clampInterval(_ seconds: Int) -> Int {
        max(minIntervalSeconds, min(maxIntervalSeconds, seconds))
    }

    public static func clampTotalScans(_ count: Int) -> Int {
        max(minTotalScans, min(maxTotalScans, count))
    }

    public var clampedIntervalSeconds: Int {
        Self.clampInterval(intervalSeconds)
    }

    public var clampedTotalScans: Int {
        Self.clampTotalScans(totalScans)
    }

    /// Returns `nil` when running continuously until manually stopped, or the clamped scan count when fixed.
    public var effectiveTargetScans: Int? {
        countMode == .fixed ? clampedTotalScans : nil
    }

    public func shouldContinue(afterCompletedScans completed: Int) -> Bool {
        guard let target = effectiveTargetScans else { return true }
        return completed < target
    }

    public var shortActionTitle: String {
        if let target = effectiveTargetScans {
            return "Start \(target)× Series (\(clampedIntervalSeconds)s)"
        }
        return "Start Series (\(clampedIntervalSeconds)s)"
    }

    public var summaryDescription: String {
        let interval = "\(clampedIntervalSeconds)s"
        let firstPhrase = delayBeforeFirstScan ? "waits \(interval) before #1" : "scans #1 immediately"
        if let target = effectiveTargetScans {
            return "\(target) scans · \(interval) between each (\(firstPhrase))"
        }
        return "Until stopped · \(interval) between each (\(firstPhrase))"
    }
}

public enum TimedScanSeriesPhase: String, Sendable, Codable, Hashable {
    case idle
    case countingDown
    case scanning
    case paused
}

public struct TimedScanSeriesState: Sendable, Hashable {
    public var phase: TimedScanSeriesPhase
    public var config: TimedScanSeriesConfig
    public var completedScans: Int
    public var totalPagesAcquired: Int
    public var remainingSeconds: Int
    public var currentWaitTotalSeconds: Int
    public var lastError: String?

    public init(
        phase: TimedScanSeriesPhase = .idle,
        config: TimedScanSeriesConfig = TimedScanSeriesConfig(),
        completedScans: Int = 0,
        totalPagesAcquired: Int = 0,
        remainingSeconds: Int = 0,
        currentWaitTotalSeconds: Int = 15,
        lastError: String? = nil
    ) {
        self.phase = phase
        self.config = config
        self.completedScans = completedScans
        self.totalPagesAcquired = totalPagesAcquired
        self.remainingSeconds = remainingSeconds
        self.currentWaitTotalSeconds = currentWaitTotalSeconds
        self.lastError = lastError
    }

    public var isActive: Bool {
        phase != .idle
    }

    public var nextScanNumber: Int {
        completedScans + 1
    }

    /// Fraction elapsed (`0.0` at start of wait -> `1.0` when ready to scan) for progress indicators.
    public var countdownElapsedFraction: Double {
        guard currentWaitTotalSeconds > 0 else { return 1.0 }
        let clampedRem = max(0, min(currentWaitTotalSeconds, remainingSeconds))
        return 1.0 - (Double(clampedRem) / Double(currentWaitTotalSeconds))
    }

    public var formattedCountdown: String {
        let sec = max(0, remainingSeconds)
        if sec >= 60 {
            return String(format: "%d:%02d", sec / 60, sec % 60)
        }
        return "\(sec)s"
    }

    public var scanStepBadge: String {
        if let target = config.effectiveTargetScans {
            return "Scan \(min(nextScanNumber, target)) of \(target)"
        }
        return "Scan \(nextScanNumber)"
    }

    public var isOnFinalScan: Bool {
        guard let target = config.effectiveTargetScans else { return false }
        return nextScanNumber >= target
    }

    public var countdownHeadline: String {
        switch phase {
        case .idle:
            return "Ready"
        case .scanning:
            return "Scanning \(scanStepBadge)…"
        case .paused:
            if lastError != nil {
                return "Timed Series Paused — Scanner Error"
            }
            return "Timed Series Paused · Next: \(scanStepBadge)"
        case .countingDown:
            if completedScans == 0 {
                return "Place Page 1 — starts in \(formattedCountdown)"
            }
            return "Swap paper — \(scanStepBadge) in \(formattedCountdown)"
        }
    }

    public mutating func begin(config: TimedScanSeriesConfig) {
        self.config = config
        self.completedScans = 0
        self.totalPagesAcquired = 0
        self.lastError = nil
        let interval = config.clampedIntervalSeconds
        self.currentWaitTotalSeconds = interval
        if config.delayBeforeFirstScan {
            self.phase = .countingDown
            self.remainingSeconds = interval
        } else {
            self.phase = .scanning
            self.remainingSeconds = 0
        }
    }

    /// Updates live configuration mid-series (e.g. changing interval or total scan count while running).
    /// Returns `false` if the series is currently between scans and has already satisfied the newly lowered target count.
    @discardableResult
    public mutating func syncLiveConfig(_ updated: TimedScanSeriesConfig) -> Bool {
        config = updated
        guard isActive else { return false }
        if phase == .countingDown || phase == .paused {
            if !updated.shouldContinue(afterCompletedScans: completedScans) {
                phase = .idle
                remainingSeconds = 0
                return false
            }
        }
        return true
    }

    /// Advances the countdown by 1 second. Returns `true` when the timer reaches 0 and the next scan should fire.
    @discardableResult
    public mutating func tickSecond() -> Bool {
        guard phase == .countingDown else { return false }
        if remainingSeconds > 1 {
            remainingSeconds -= 1
            return false
        }
        remainingSeconds = 0
        return true
    }

    /// Adds extra wait seconds (e.g. `+10s`) while counting down or paused.
    public mutating func extendCountdown(by extraSeconds: Int = 10) {
        guard phase == .countingDown || phase == .paused, extraSeconds > 0 else { return }
        let updated = min(300, max(0, remainingSeconds) + extraSeconds)
        remainingSeconds = updated
        currentWaitTotalSeconds = max(currentWaitTotalSeconds, updated)
    }

    public mutating func markScanStarted() {
        guard isActive else { return }
        phase = .scanning
        remainingSeconds = 0
        lastError = nil
    }

    /// Records a successful scan and transitions to either `.countingDown` (returns `true`) or `.idle` (returns `false`, series done).
    @discardableResult
    public mutating func markScanSucceeded(pagesAcquired: Int) -> Bool {
        completedScans += 1
        totalPagesAcquired += max(0, pagesAcquired)
        lastError = nil
        if config.shouldContinue(afterCompletedScans: completedScans) {
            let interval = config.clampedIntervalSeconds
            currentWaitTotalSeconds = interval
            remainingSeconds = interval
            phase = .countingDown
            return true
        } else {
            phase = .idle
            remainingSeconds = 0
            return false
        }
    }

    /// Pauses the series on a recoverable error so the user can fix the paper/scanner and retry or stop without losing progress.
    public mutating func markScanFailed(message: String) {
        let interval = config.clampedIntervalSeconds
        phase = .paused
        lastError = message
        currentWaitTotalSeconds = interval
        remainingSeconds = interval
    }

    public mutating func pause() {
        guard phase == .countingDown else { return }
        phase = .paused
    }

    public mutating func resume() {
        guard phase == .paused else { return }
        lastError = nil
        let interval = config.clampedIntervalSeconds
        if remainingSeconds <= 0 {
            remainingSeconds = interval
            currentWaitTotalSeconds = interval
        }
        phase = .countingDown
    }

    public mutating func reset() {
        phase = .idle
        completedScans = 0
        totalPagesAcquired = 0
        remainingSeconds = 0
        currentWaitTotalSeconds = config.clampedIntervalSeconds
        lastError = nil
    }
}
