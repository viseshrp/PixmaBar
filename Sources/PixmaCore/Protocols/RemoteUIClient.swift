import Foundation

// MARK: - Remote UI Data Models

public enum QuietModeOption: String, CaseIterable, Identifiable, Sendable, Codable {
    case off = "OFF"
    case on = "ON"
    case scheduled = "RANGE"

    public var id: String { rawValue }
    public var displayName: String {
        switch self {
        case .off: return "Off"
        case .on: return "Always On"
        case .scheduled: return "Scheduled"
        }
    }
}

public enum AutoPowerOffMinutes: Int, CaseIterable, Identifiable, Sendable, Codable {
    case off = 0
    case min15 = 15
    case min30 = 30
    case min60 = 60
    case min120 = 120
    case min240 = 240

    public var id: Int { rawValue }
    public var displayName: String {
        switch self {
        case .off: return "Off"
        case .min15: return "15 minutes"
        case .min30: return "30 minutes"
        case .min60: return "1 hour"
        case .min120: return "2 hours"
        case .min240: return "4 hours"
        }
    }
}

public struct RUIPrinterStatus: Sendable, Codable, Hashable {
    public var bstState: Int = 0
    public var errDispState: String = "HTTP_ERR_DISP_IDLE"
    public var warningID: String = "NO_ERR"
    public var networkMode: String = "NORMAL"
    public var powerSource: String = "AC_ON"
    public var supportURL: String = ""
    public var inkInfoURL: String = ""

    public init() {}

    public var displayStatus: String {
        switch bstState {
        case 0: return "Ready to print"
        case 1: return "Executing another task"
        case 2: return "In operation"
        case 3: return "Printer error"
        case 4: return "Check the printer (LCD notice)"
        case 5: return "Cleaning in progress"
        case 6: return "Test printing in progress"
        case 7: return "Ink quality maintenance"
        default: return "State \(bstState)"
        }
    }

    public var requiresPanelAttention: Bool {
        bstState == 3 || bstState == 4
    }
}

public struct RUILANSettings: Sendable, Codable, Hashable {
    public var connectType: String = ""
    public var macAddress: String = ""
    public var ipv4Address: String = ""
    public var ipv4Mask: String = ""
    public var ipv4Gateway: String = ""
    public var ipv6Address: String = ""
    public var ipv6PrefixLength: String = ""
    public var ipv6Gateway: String = ""
    public var ipsec: String = ""
    public var communicationMode: String = ""
    public var ssid: String = ""
    public var security: String = ""
    public var signalStrength: Int = 0
    public var linkQuality: Int = 0
    public var linkSpeedMbps: Int = 0

    public init() {}
}

public struct RUIUtilitiesSettings: Sendable, Codable, Hashable {
    public var quietMode: QuietModeOption = .off
    public var quietStartHour: Int = 21
    public var quietStartMinute: Int = 0
    public var quietEndHour: Int = 7
    public var quietEndMinute: Int = 0
    public var autoPowerOn: Bool = false
    public var autoPowerOff: Bool = true
    public var autoPowerOffMinutes: AutoPowerOffMinutes = .min240
    public var inkDryingWaitLevel: Int = 3           // 1...5
    public var preventPaperAbrasion: Bool = false    // PAPER_GAP
    public var detectPaperWidth: Bool = true         // DETECT_PAPER_WIDTH
    public var detectMediaMismatch: Bool = false     // DETECT_MEDIAINFO_MISMATCH

    public init() {}
}

public struct RUIAirPrintSettings: Sendable, Codable, Hashable {
    public var bonjourName: String = "Canon MX490 series"
    public var locationNote: String = ""
    public var latNorth: Bool = false                // GEOLOC1_NS: 1=N, 0=S (MX490 default 0)
    public var latDegrees: Int = 0
    public var latMinutes: Int = 0
    public var latSeconds: Int = 0
    public var latFraction: Int = 0
    public var lonEast: Bool = false                 // GEOLOC2_EW: 1=E, 0=W (MX490 default 0)
    public var lonDegrees: Int = 0
    public var lonMinutes: Int = 0
    public var lonSeconds: Int = 0
    public var lonFraction: Int = 0
    public var altitude: Int = 0
    public var airPrintEnabled: Bool = true          // AAPBATCHSET
    public var detectPaperWidth: Bool = true

    public init() {}

    public func validate() throws {
        let ascii = CharacterSet(charactersIn: UnicodeScalar(0x20)...UnicodeScalar(0x7E))
        if bonjourName.isEmpty || bonjourName.count > 48 || bonjourName.hasPrefix(" ") ||
           bonjourName.unicodeScalars.contains(where: { !ascii.contains($0) }) {
            throw RemoteUIError.validationFailed("Bonjour service name must be 1–48 printable ASCII characters without a leading space.")
        }
        if locationNote.count > 15 || locationNote.unicodeScalars.contains(where: { !ascii.contains($0) }) {
            throw RemoteUIError.validationFailed("Printer location must be 0–15 printable ASCII characters.")
        }
        guard (0...90).contains(latDegrees), (0...59).contains(latMinutes), (0...59).contains(latSeconds),
              (0...180).contains(lonDegrees), (0...59).contains(lonMinutes), (0...59).contains(lonSeconds) else {
            throw RemoteUIError.validationFailed("Geographic coordinates are out of valid DMS range.")
        }
    }
}

public struct RUIFirmwareAndNetwork: Sendable, Codable, Hashable {
    public var currentVersion: String = "4.030"
    public var latestVersion: String = "4.030"
    public var updateAvailable: Bool = false
    public var dnsAuto: Bool = true
    public var dnsPrimary: String = ""
    public var dnsSecondary: String = ""
    public var proxyEnabled: Bool = false
    public var proxyAddress: String = ""
    public var proxyPort: String = ""
    public var proxyAuthEnabled: Bool = false
    public var proxyUsername: String = ""
    public var faxStatus: String = "READY"
    public var faxMemoryCount: Int = 0

    public init() {}
}

public struct RUITLSCertInfo: Sendable, Codable, Hashable {
    public var version: String = ""
    public var serialNumber: String = ""
    public var issuer: String = ""
    public var subject: String = ""
    public var startDate: String = ""
    public var endDate: String = ""
    public var keyBits: String = ""
    public var sha1Fingerprint: String = ""
    public var hasCustomCert: Bool = false
    public var hasCSR: Bool = false

    public init() {}
}

public struct RUITLSCertRequest: Sendable, Codable, Hashable {
    public var signatureAlgorithm: Int = 0           // 0 = SHA-256, 1 = SHA-384, 2 = SHA-512
    public var keyBits: Int = 2048                   // 2048 or 4096
    public var startYear: Int = 2026
    public var startMonth: Int = 1
    public var startDay: Int = 1
    public var endYear: Int = 2036
    public var endMonth: Int = 12
    public var endDay: Int = 31
    public var commonName: String = "Canon-MX490.local"
    public var country: String = ""
    public var prefecture: String = ""
    public var municipality: String = ""
    public var organization: String = ""
    public var orgUnit: String = ""

    public init() {}

    public func validate() throws {
        let validText = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-.")
        guard !commonName.isEmpty, commonName.count <= 32,
              commonName.unicodeScalars.allSatisfy({ validText.contains($0) }) else {
            throw RemoteUIError.validationFailed("Common Name must be 1–32 characters (letters, digits, '-', '.').")
        }
        if !country.isEmpty {
            let letters = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz")
            guard country.count <= 2, country.unicodeScalars.allSatisfy({ letters.contains($0) }) else {
                throw RemoteUIError.validationFailed("Country code must be 2 ASCII letters (e.g. US).")
            }
        }
        for (label, val) in [("State/Province", prefecture), ("City", municipality), ("Organization", organization), ("Org Unit", orgUnit)] {
            if !val.isEmpty {
                guard val.count <= 32, val.unicodeScalars.allSatisfy({ validText.contains($0) }) else {
                    throw RemoteUIError.validationFailed("\(label) must be ≤32 characters (letters, digits, '-', '.').")
                }
            }
        }
    }
}

public struct RUIOperationRestrictions: Sendable, Codable, Hashable {
    public var enabled: Bool = false                 // STATUS == SET
    public var copyMode: String = "CLEAR"            // CLEAR, SET_ALL, SET_COLOR
    public var restrictPrint: Bool = false
    public var restrictScanToMemory: Bool = false
    public var restrictScanToFolder: Bool = false
    public var restrictFaxSend: Bool = false
    public var restrictFaxReceive: Bool = false
    public var restrictAddressBook: Bool = false

    public init() {}
}

public struct RUISecurityInfo: Sendable, Codable, Hashable {
    public var adminPasswordSet: Bool = true
    public var scope: String = "RUI_NETTOOL"         // RUI_NETTOOL or RUI_NETTOOL_MACHINE
    public var restrictions: RUIOperationRestrictions = RUIOperationRestrictions()
    public var tlsCert: RUITLSCertInfo = RUITLSCertInfo()

    public init() {}
}

public struct RUICloudStatus: Sendable, Codable, Hashable {
    public var googleCloudPrintRegistered: Bool = false
    public var canonIJCloudRegistered: Bool = false

    public init() {}
}

public struct RUISnapshot: Sendable, Codable, Hashable {
    public var updatedAt: Date = Date()
    public var isLocked: Bool = false
    public var printerStatus: RUIPrinterStatus = RUIPrinterStatus()
    public var lan: RUILANSettings = RUILANSettings()
    public var utilities: RUIUtilitiesSettings = RUIUtilitiesSettings()
    public var airPrint: RUIAirPrintSettings = RUIAirPrintSettings()
    public var firmware: RUIFirmwareAndNetwork = RUIFirmwareAndNetwork()
    public var security: RUISecurityInfo = RUISecurityInfo()
    public var cloud: RUICloudStatus = RUICloudStatus()

    public init() {}
}

/// Verified MX490 maintenance CGIs from `table_common.js` & `model_table.js`.
public enum RUIMaintenanceAction: String, CaseIterable, Identifiable, Sendable {
    case nozzleCheck = "ut_nozzle_check.cgi"
    case cleaning = "ut_normal_cln.cgi"
    case deepCleaning = "ut_deep_cln.cgi"
    case headAlignmentPrint = "ut_frod_print.cgi"
    case headAlignmentScan = "ut_frod_scan.cgi"
    case printAlignmentValue = "ut_regi_print.cgi"
    case bottomPlateCleaning = "ut_platen_cln.cgi"
    case rollerCleaningUpper = "ut_roller_ca_upper_cln.cgi"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .nozzleCheck: return "Print Nozzle Check Pattern"
        case .cleaning: return "Print Head Cleaning"
        case .deepCleaning: return "Deep Print Head Cleaning"
        case .headAlignmentPrint: return "Head Alignment — Step 1: Print Sheet"
        case .headAlignmentScan: return "Head Alignment — Step 2: Scan Sheet"
        case .printAlignmentValue: return "Print Head Alignment Values"
        case .bottomPlateCleaning: return "Bottom Plate Cleaning"
        case .rollerCleaningUpper: return "Paper Feed Roller Cleaning"
        }
    }

    public var iconName: String {
        switch self {
        case .nozzleCheck: return "grid"
        case .cleaning: return "drop.triangle"
        case .deepCleaning: return "drop.triangle.fill"
        case .headAlignmentPrint: return "align.horizontal.center"
        case .headAlignmentScan: return "doc.viewfinder"
        case .printAlignmentValue: return "list.number"
        case .bottomPlateCleaning: return "rectangle.bottomhalf.inset.filled"
        case .rollerCleaningUpper: return "arrow.triangle.2.circlepath"
        }
    }

    public var impactWarning: String {
        switch self {
        case .nozzleCheck: return "Prints 1 plain Letter/A4 sheet showing black and color nozzle grid bars."
        case .cleaning: return "Flushes print head nozzles using a small amount of ink. Takes ~1 minute."
        case .deepCleaning: return "Uses a large amount of ink to clear stubborn clogs. Only run if regular cleaning did not help."
        case .headAlignmentPrint: return "Prints 1 Canon head alignment pattern sheet. After printing, place the sheet face-down on the scanner glass and run Step 2."
        case .headAlignmentScan: return "Scans the printed head alignment sheet on the platen glass and calibrates print head registration automatically."
        case .printAlignmentValue: return "Prints 1 sheet displaying current print head alignment calibration values."
        case .bottomPlateCleaning: return "Feeds a folded plain sheet through the printer to wipe smudges off the platen."
        case .rollerCleaningUpper: return "Rotates paper feed rollers to remove dust and improve sheet pickup."
        }
    }

    public var usesPaper: Bool {
        switch self {
        case .nozzleCheck, .headAlignmentPrint, .printAlignmentValue, .bottomPlateCleaning: return true
        case .cleaning, .deepCleaning, .headAlignmentScan, .rollerCleaningUpper: return false
        }
    }
}

public enum RUIJobPollState: String, Sendable {
    case inProgress = "1"
    case succeeded = "2"
    case failed = "3"
    case canceled = "4"
    case errorProgress = "5"
    case unknown = "0"
}

public struct RUIFirmwareVerifyResult: Sendable, Hashable {
    public var currentVersion: String
    public var latestVersion: String
    public var updateAvailable: Bool
    public var verifyCode: String

    public init(currentVersion: String, latestVersion: String, updateAvailable: Bool, verifyCode: String) {
        self.currentVersion = currentVersion
        self.latestVersion = latestVersion
        self.updateAvailable = updateAvailable
        self.verifyCode = verifyCode
    }
}

public enum RemoteUIError: Error, LocalizedError, Sendable, Equatable {
    case unauthorized
    case locked
    case printerBusy(detail: String)
    case printerAttentionRequired(warningID: String, errDispState: String)
    case rejected(result: String, detail: String)
    case httpError(Int, String)
    case validationFailed(String)
    case pollingTimedOut

    public var errorDescription: String? {
        switch self {
        case .unauthorized:
            return "Authentication failed (HTTP 401). Check your Canon ADMIN password."
        case .locked:
            return "Printer Remote UI is currently locked by another session."
        case .printerBusy(let detail):
            return "Printer is busy (\(detail)). Wait a moment and try again."
        case .printerAttentionRequired(let warn, let state):
            return "Printer requires attention on its LCD panel (\(state)\(warn.isEmpty ? "" : " / \(warn)")). Clear the LCD prompt or run Firmware Check / Error Recovery first."
        case .rejected(let r, let d):
            return "Printer rejected command (\(r)\(d.isEmpty ? "" : ": \(d)"))."
        case .httpError(let c, let m):
            return "Remote UI HTTP \(c): \(m)"
        case .validationFailed(let m):
            return m
        case .pollingTimedOut:
            return "Timed out waiting for the Canon MX490 to apply settings."
        }
    }
}

// MARK: - Complete Canon MX490 Remote UI (/rui/*.cgi) Client

public struct RemoteUIClient: Sendable {
    private let session: URLSession
    private let logger: ProtocolLogStore

    public init(session: URLSession = LocalPrinterSession.shared.session, logger: ProtocolLogStore = .shared) {
        self.session = session
        self.logger = logger
    }

    // MARK: - Authentication & Full Read-Only Snapshot

    public func verifyCredentials(printer: DiscoveredPrinter, password: String) async throws -> Bool {
        let xml = try await postCGI(printer: printer, endpoint: "isLocked.cgi", body: "", password: password)
        return xml.contains("<isLocked>")
    }

    public func fetchFullSnapshot(printer: DiscoveredPrinter, password: String) async throws -> RUISnapshot {
        // Canon MX490 embedded KS_HTTP/1.0 TLS server handles 1–2 concurrent sockets safely;
        // sequential CGI reads match Canon's own RUI JS and prevent NSURLErrorNetworkConnectionLost (-1005).
        let prnInfoXML = try? await postCGI(printer: printer, endpoint: "prninfo_data.cgi", body: "GETINFO=0", password: password)
        let lanXML = try await postCGI(printer: printer, endpoint: "ut_get_lan_setting_info.cgi", body: "GETINFO=0", password: password)
        let utXML = try await postCGI(printer: printer, endpoint: "ut_data.cgi", body: "GETINFO=0", password: password)
        let appXML = try await postCGI(printer: printer, endpoint: "app_data.cgi", body: "GETINFO=0", password: password)
        let firmXML = try await postCGI(printer: printer, endpoint: "firm_data.cgi", body: "GETINFO=0", password: password)
        let faxXML = try? await postCGI(printer: printer, endpoint: "exist_fax_memory.cgi", body: "", password: password)
        let secScopeXML = try await postCGI(printer: printer, endpoint: "se_setting_restriction.cgi", body: "GETINFO=0", password: password)
        let secRestrXML = try? await postCGI(printer: printer, endpoint: "se_restriction.cgi", body: "GETINFO=0", password: password)
        let tlsInfoXML = try await postCGI(printer: printer, endpoint: "tls_get_cert_info.cgi", body: "GETINFO=0", password: password)
        let tlsFoundXML = try? await postCGI(printer: printer, endpoint: "tls_is_found_cert.cgi", body: "GETINFO=0", password: password)
        let tlsCsrXML = try? await postCGI(printer: printer, endpoint: "tls_is_created_csr.cgi", body: "GETINFO=0", password: password)
        let gcpXML = try? await postCGI(printer: printer, endpoint: "gcp_is_gcp.cgi", body: "GETINFO=0", password: password)
        let ijcpcXML = try? await postCGI(printer: printer, endpoint: "ijcpc_is_already.cgi", body: "GETINFO=0", password: password)
        let lockXML = try? await postCGI(printer: printer, endpoint: "isLocked.cgi", body: "", password: password)

        var snap = RUISnapshot()
        snap.updatedAt = Date()
        if let prnInfoXML {
            snap.printerStatus = Self.parsePrinterStatus(prnInfoXML)
        }
        snap.lan = Self.parseLANSettings(lanXML)
        snap.utilities = Self.parseUtilitiesSettings(utXML)
        snap.airPrint = Self.parseAirPrintSettings(appXML)
        snap.firmware = Self.parseFirmwareAndNetwork(firmXML, faxXML: faxXML)
        snap.security = Self.parseSecurity(
            scopeXML: secScopeXML,
            restrictionsXML: secRestrXML ?? "",
            tlsInfoXML: tlsInfoXML,
            tlsFoundXML: tlsFoundXML,
            tlsCsrXML: tlsCsrXML
        )
        snap.cloud = Self.parseCloudStatus(gcpXML: gcpXML, ijcpcXML: ijcpcXML)
        snap.isLocked = (Self.tagValue("isLocked", in: lockXML ?? "") ?? "PASSED") != "PASSED"
        return snap
    }

    /// Lightweight single-CGI status read (`prninfo_data.cgi`) for fast live Maintenance status updates.
    public func fetchPrinterStatusOnly(printer: DiscoveredPrinter, password: String) async throws -> RUIPrinterStatus {
        let xml = try await postCGI(printer: printer, endpoint: "prninfo_data.cgi", body: "GETINFO=0", password: password, timeout: 10)
        return Self.parsePrinterStatus(xml)
    }

    /// Lightweight 3-CGI live refresh (`prninfo_data.cgi` + LAN Wi-Fi stats + Utilities) for active Maintenance tab streaming.
    public func fetchLiveMaintenancePulse(
        printer: DiscoveredPrinter,
        password: String
    ) async throws -> (status: RUIPrinterStatus, lan: RUILANSettings, utilities: RUIUtilitiesSettings) {
        let prnXML = try await postCGI(printer: printer, endpoint: "prninfo_data.cgi", body: "GETINFO=0", password: password, timeout: 10)
        let lanXML = try await postCGI(printer: printer, endpoint: "ut_get_lan_setting_info.cgi", body: "GETINFO=0", password: password, timeout: 10)
        let utXML = try await postCGI(printer: printer, endpoint: "ut_data.cgi", body: "GETINFO=0", password: password, timeout: 10)
        return (
            Self.parsePrinterStatus(prnXML),
            Self.parseLANSettings(lanXML),
            Self.parseUtilitiesSettings(utXML)
        )
    }

    // MARK: - Settings Writers (Exact MX490 CGI Payloads + RW_POLLING / NO_IDLE Handling)

    public func saveQuietMode(printer: DiscoveredPrinter, settings: RUIUtilitiesSettings, password: String) async throws {
        if settings.quietMode == .scheduled {
            let body = "SILENT_MODE=RANGE&ST_TIME_H=\(settings.quietStartHour)&ST_TIME_M=\(settings.quietStartMinute)&END_TIME_H=\(settings.quietEndHour)&END_TIME_M=\(settings.quietEndMinute)"
            try await submitSetting(printer: printer, endpoint: "ut_silent_range.cgi", body: body, password: password, acceptedResults: ["RW_OK", "WR_PAGE_UT", "RD_PAGE_UT"])
        } else {
            let body = "SILENT_MODE=\(settings.quietMode.rawValue)"
            try await submitSetting(printer: printer, endpoint: "ut_silent_mode.cgi", body: body, password: password, acceptedResults: ["RW_OK", "WR_PAGE_UT", "RD_PAGE_UT"])
        }
    }

    public func savePowerSave(printer: DiscoveredPrinter, settings: RUIUtilitiesSettings, password: String) async throws {
        let offFlag = settings.autoPowerOffMinutes == .off ? 0 : 1
        let onFlag = settings.autoPowerOn ? 1 : 0
        let body = "SETINFO=0&POWER_SAVE_OFF=\(offFlag)&POWER_SAVE_TIME=\(settings.autoPowerOffMinutes.rawValue)&POWER_SAVE_ON=\(onFlag)"
        try await submitSetting(printer: printer, endpoint: "ut_data.cgi", body: body, password: password, acceptedResults: ["RD_PAGE_UT", "WR_PAGE_UT", "RW_OK"])
    }

    public func saveCustomPrintSettings(printer: DiscoveredPrinter, settings: RUIUtilitiesSettings, password: String) async throws {
        let gap = settings.preventPaperAbrasion ? 1 : 0
        let mismatch = settings.detectMediaMismatch ? 1 : 0
        let dry = max(1, min(5, settings.inkDryingWaitLevel))
        let body = "SETINFO=0&PAPER_GAP=\(gap)&DETECT_MEDIAINFO_MISMATCH=\(mismatch)&DRY_LEVEL=\(dry)"
        try await submitSetting(printer: printer, endpoint: "ut_data.cgi", body: body, password: password, acceptedResults: ["RD_PAGE_UT", "WR_PAGE_UT", "RW_OK"])
    }

    public func saveAirPrintSettings(printer: DiscoveredPrinter, settings: RUIAirPrintSettings, password: String) async throws {
        try settings.validate()
        let encName = Self.formEncode(settings.bonjourName)
        let encNote = Self.formEncode(settings.locationNote)
        let body = [
            "SETINFO=0",
            "BONNAME=\(encName)",
            "BONNOTE=\(encNote)",
            "GEOLOC1_NS=\(settings.latNorth ? 1 : 0)",
            "GEOLOC1_TIME=\(settings.latDegrees)",
            "GEOLOC1_MIN=\(settings.latMinutes)",
            "GEOLOC1_SEC1=\(settings.latSeconds)",
            "GEOLOC1_SEC2=\(settings.latFraction)",
            "GEOLOC2_EW=\(settings.lonEast ? 1 : 0)",
            "GEOLOC2_TIME=\(settings.lonDegrees)",
            "GEOLOC2_MIN=\(settings.lonMinutes)",
            "GEOLOC2_SEC1=\(settings.lonSeconds)",
            "GEOLOC2_SEC2=\(settings.lonFraction)",
            "GEOALTI=\(settings.altitude)",
            "AAPBATCHSET=\(settings.airPrintEnabled ? 1 : 0)",
            "DETECT_PAPER_WIDTH=\(settings.detectPaperWidth ? 1 : 0)",
        ].joined(separator: "&")
        try await submitSetting(printer: printer, endpoint: "app_data.cgi", body: body, password: password, acceptedResults: ["WR_PAGE_APP", "RD_PAGE_APP", "RW_OK"])
    }

    public func saveDNSSettings(printer: DiscoveredPrinter, auto: Bool, primary: String, secondary: String, password: String) async throws {
        let body: String
        if auto {
            body = "SETINFO=0&DNS_AUTO=1"
        } else {
            let secVal = secondary.trimmingCharacters(in: .whitespaces).isEmpty ? "-1" : secondary
            body = "SETINFO=0&DNS_AUTO=0&DNS_PRIM=\(Self.formEncode(primary))&DNS_SCND=\(Self.formEncode(secVal))"
        }
        try await submitSetting(printer: printer, endpoint: "firm_data.cgi", body: body, password: password, acceptedResults: ["WR_PAGE_FIRM", "RD_PAGE_FIRM", "RW_OK"])
    }

    public func saveProxySettings(
        printer: DiscoveredPrinter,
        enabled: Bool,
        address: String,
        port: String,
        authEnabled: Bool,
        username: String,
        proxyPassword: String,
        adminPassword: String
    ) async throws {
        var parts = ["SETINFO=0", "PRX_USE=\(enabled ? 1 : 0)"]
        if enabled {
            parts.append("PRX_ADDR=\(Self.formEncode(address))")
            parts.append("PRX_PORT=\(Self.formEncode(port))")
            parts.append("PRX_USER_AUTHMODE=\(authEnabled ? 1 : 0)")
            if authEnabled {
                parts.append("PRX_USER_NAME=\(Self.formEncode(username))")
                parts.append("PRX_USER_PASS=\(Self.formEncode(proxyPassword))")
            }
        }
        try await submitSetting(printer: printer, endpoint: "firm_data.cgi", body: parts.joined(separator: "&"), password: adminPassword, acceptedResults: ["WR_PAGE_FIRM", "RD_PAGE_FIRM", "RW_OK"])
    }

    public func saveOperationRestrictions(printer: DiscoveredPrinter, restrictions: RUIOperationRestrictions, password: String) async throws {
        let parts: [String]
        if !restrictions.enabled {
            parts = ["SETINFO=0", "STATUS=CLEAR"]
        } else {
            parts = [
                "SETINFO=0",
                "STATUS=SET",
                "COPY=\(restrictions.copyMode)",
                "PRINT=\(restrictions.restrictPrint ? "SET" : "CLEAR")",
                "SCAN_TO_MEMORY=\(restrictions.restrictScanToMemory ? "SET" : "CLEAR")",
                "SCAN_TO_FOLDER=\(restrictions.restrictScanToFolder ? "SET" : "CLEAR")",
                "FAX_TRANSMISSION=\(restrictions.restrictFaxSend ? "SET" : "CLEAR")",
                "FAX_RECEIVE=\(restrictions.restrictFaxReceive ? "SET" : "CLEAR")",
                "ADD_BOOK=\(restrictions.restrictAddressBook ? "SET" : "CLEAR")",
            ]
        }
        try await submitSetting(printer: printer, endpoint: "se_restriction.cgi", body: parts.joined(separator: "&"), password: password, acceptedResults: ["ST_PAGE_SE", "WR_PAGE_SE", "RD_PAGE_SE", "RW_OK"])
    }

    public func setAdminPassword(printer: DiscoveredPrinter, newPassword: String, scope: String, currentPassword: String) async throws {
        let body = "SETINFO=0&ADMIN_PW=SET&SCOPE=\(Self.formEncode(scope))&PASSWORD=\(Self.formEncode(newPassword))"
        try await submitSetting(printer: printer, endpoint: "se_setting_restriction.cgi", body: body, password: currentPassword, acceptedResults: ["RW_OK", "WR_PAGE_SE", "RD_PAGE_SE"])
    }

    public func removeAdminPassword(printer: DiscoveredPrinter, currentPassword: String) async throws {
        let body = "SETINFO=0&ADMIN_PW=CLEAR"
        try await submitSetting(printer: printer, endpoint: "se_setting_restriction.cgi", body: body, password: currentPassword, acceptedResults: ["RW_OK", "WR_PAGE_SE", "RD_PAGE_SE"])
    }

    // MARK: - SSL/TLS Certificate & CSR Management

    public func createSelfSignedCertificate(printer: DiscoveredPrinter, request: RUITLSCertRequest, password: String) async throws {
        try request.validate()
        let body = [
            "SETINFO=0",
            "DSA=\(request.signatureAlgorithm)",
            "KEY_BIT=\(request.keyBits)",
            "START_DATE=0",
            "ST_YEAR=\(request.startYear)",
            "ST_MONTH=\(request.startMonth)",
            "ST_DAY=\(request.startDay)",
            "END_DATE=0",
            "END_YEAR=\(request.endYear)",
            "END_MONTH=\(request.endMonth)",
            "END_DAY=\(request.endDay)",
            "COMMON_NAME=\(Self.formEncode(request.commonName))",
            "COUNTRY=\(Self.formEncode(request.country))",
            "PREFECTURE=\(Self.formEncode(request.prefecture))",
            "MUNICIPALITY=\(Self.formEncode(request.municipality))",
            "ORGANIZATION=\(Self.formEncode(request.organization))",
            "ORG_UNIT=\(Self.formEncode(request.orgUnit))",
        ].joined(separator: "&")
        let xml = try await postCGI(printer: printer, endpoint: "tls_create_cert.cgi", body: body, password: password, timeout: 180)
        _ = try Self.checkWriteResult(xml, acceptedResults: ["RW_OK"])
    }

    public func createCSR(printer: DiscoveredPrinter, request: RUITLSCertRequest, password: String) async throws {
        try request.validate()
        let body = [
            "SETINFO=0",
            "DSA=\(request.signatureAlgorithm)",
            "KEY_BIT=\(request.keyBits)",
            "COMMON_NAME=\(Self.formEncode(request.commonName))",
            "COUNTRY=\(Self.formEncode(request.country))",
            "PREFECTURE=\(Self.formEncode(request.prefecture))",
            "MUNICIPALITY=\(Self.formEncode(request.municipality))",
            "ORGANIZATION=\(Self.formEncode(request.organization))",
            "ORG_UNIT=\(Self.formEncode(request.orgUnit))",
        ].joined(separator: "&")
        let xml = try await postCGI(printer: printer, endpoint: "tls_create_csr.cgi", body: body, password: password, timeout: 180)
        _ = try Self.checkWriteResult(xml, acceptedResults: ["RW_OK"])
    }

    public func downloadCSR(printer: DiscoveredPrinter, password: String) async throws -> Data {
        let preXML = try await postCGI(printer: printer, endpoint: "tls_pre_download_csr.cgi", body: "GETINFO=0", password: password)
        _ = try Self.checkWriteResult(preXML, acceptedResults: ["RW_OK"])
        let url = URL(string: "https://\(printer.preferredAddress):\(printer.ippsPort)/rui/tls_download_csr.bin")!
        let cred = Data("ADMIN:\(password)".utf8).base64EncodedString()
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.setValue("Basic \(cred)", forHTTPHeaderField: "Authorization")
        req.setValue("close", forHTTPHeaderField: "Connection")
        req.timeoutInterval = 20
        let (data, resp) = try await session.data(for: req)
        guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw RemoteUIError.httpError((resp as? HTTPURLResponse)?.statusCode ?? -1, "Failed to download CSR")
        }
        return data
    }

    public func deleteCustomCertificate(printer: DiscoveredPrinter, password: String) async throws {
        let xml = try await postCGI(printer: printer, endpoint: "tls_delete_cert.cgi", body: "", password: password, timeout: 60)
        _ = try Self.checkWriteResult(xml, acceptedResults: ["RW_OK"])
    }

    // MARK: - Firmware Update Check & Cloud Services

    /// Async `Jobkick_Closure` flow: kicks `firm_verify.cgi` and polls `get_job_status.cgi` until Canon's server responds.
    public func checkFirmwareUpdate(printer: DiscoveredPrinter, password: String) async throws -> RUIFirmwareVerifyResult {
        let verXML = try? await postCGI(printer: printer, endpoint: "firm_version.cgi", body: "", password: password)
        let currentVer = Self.tagValue("FIRM_CURRENT_VER", in: verXML ?? "") ?? "4.030"

        for attempt in 0..<4 {
            let kickXML = try await postCGI(printer: printer, endpoint: "firm_verify.cgi", body: "", password: password, timeout: 20)
            do {
                _ = try Self.checkWriteResult(kickXML, acceptedResults: ["RW_OK"])
                break
            } catch RemoteUIError.printerBusy where attempt < 3 {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                continue
            }
        }

        for _ in 0..<25 {
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            let pollXML = try await postCGI(printer: printer, endpoint: "get_job_status.cgi", body: "", password: password)
            let state = RUIJobPollState(rawValue: Self.tagValue("getJobState", in: pollXML) ?? "0") ?? .unknown
            if state == .succeeded {
                let verifyFlag = Self.tagValue("FIRM_VERIFY", in: pollXML) ?? "0"
                let latest = Self.tagValue("FIRM_LATEST_VER", in: pollXML) ?? currentVer
                return RUIFirmwareVerifyResult(
                    currentVersion: currentVer,
                    latestVersion: latest.isEmpty ? currentVer : latest,
                    updateAvailable: verifyFlag == "1" || (!latest.isEmpty && latest != currentVer),
                    verifyCode: verifyFlag == "1" ? "UPDATE_AVAILABLE" : "UP_TO_DATE"
                )
            } else if state == .failed || state == .canceled {
                let warn = Self.tagValue("WARNING_ID", in: pollXML) ?? "JOB_ERROR"
                throw RemoteUIError.rejected(result: "JOB_\(state.rawValue)", detail: warn)
            }
        }
        throw RemoteUIError.pollingTimedOut
    }

    /// Starts an over-the-air firmware update (`firm_update.cgi`). Strictly confirmation-gated in UI!
    public func startFirmwareUpdate(printer: DiscoveredPrinter, password: String) async throws {
        let xml = try await postCGI(printer: printer, endpoint: "firm_update.cgi", body: "", password: password, timeout: 30)
        _ = try Self.checkWriteResult(xml, acceptedResults: ["RW_OK"])
    }

    public func deleteGoogleCloudPrint(printer: DiscoveredPrinter, password: String) async throws {
        let xml = try await postCGI(printer: printer, endpoint: "gcp_del.cgi", body: "", password: password)
        _ = try Self.checkWriteResult(xml, acceptedResults: ["RW_OK"])
    }

    public func deleteIJCloudPrint(printer: DiscoveredPrinter, password: String) async throws {
        let xml = try await postCGI(printer: printer, endpoint: "ijcpc_del.cgi", body: "", password: password)
        _ = try Self.checkWriteResult(xml, acceptedResults: ["RW_OK"])
    }

    public func restartLAN(printer: DiscoveredPrinter, password: String) async throws {
        _ = try await postCGI(printer: printer, endpoint: "tls_exec_lan_restart.cgi", body: "", password: password)
    }

    public func recoverError(printer: DiscoveredPrinter, password: String) async throws {
        _ = try await postCGI(printer: printer, endpoint: "err_recover.cgi", body: "", password: password)
    }

    // MARK: - Physical Maintenance Jobs (Strictly Gated Behind User Confirmation!)

    public func startMaintenanceAction(printer: DiscoveredPrinter, action: RUIMaintenanceAction, password: String) async throws {
        let xml = try await postCGI(printer: printer, endpoint: action.rawValue, body: "", password: password, timeout: 20)
        _ = try Self.checkWriteResult(xml, acceptedResults: ["RW_OK"])
    }

    public func pollJobStatus(printer: DiscoveredPrinter, password: String) async throws -> (state: RUIJobPollState, warningID: String) {
        let xml = try await postCGI(printer: printer, endpoint: "get_job_status.cgi", body: "", password: password)
        let stateRaw = Self.tagValue("getJobState", in: xml) ?? "0"
        let warning = Self.tagValue("WARNING_ID", in: xml) ?? "NO_ERR"
        return (RUIJobPollState(rawValue: stateRaw) ?? .unknown, warning)
    }

    public func cancelMaintenanceJob(printer: DiscoveredPrinter, password: String) async throws {
        let xml = try await postCGI(printer: printer, endpoint: "job_cancel.cgi", body: "", password: password)
        _ = try Self.checkWriteResult(xml, acceptedResults: ["RW_OK"])
    }

    // MARK: - Setter Submission with RW_POLLING & Transient NVRAM / NO_IDLE Retry

    private func submitSetting(
        printer: DiscoveredPrinter,
        endpoint: String,
        body: String,
        password: String,
        acceptedResults: [String]
    ) async throws {
        var needsPolling = false
        for attempt in 0..<4 {
            let xml = try await postCGI(printer: printer, endpoint: endpoint, body: body, password: password)
            do {
                needsPolling = try Self.checkWriteResult(xml, acceptedResults: acceptedResults)
                break
            } catch RemoteUIError.printerBusy where attempt < 3 {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                continue
            } catch RemoteUIError.rejected(let res, let detail) where res == "RW_NG" && detail.isEmpty && attempt < 3 {
                // `ut_data.cgi` returns bare `<RESULT>RW_NG</RESULT>` (without BST_STATE) while MX490
                // NVRAM/EEPROM is still settling (~2-3s) after a prior settings write, OR if BST_STATE=4.
                if let prnXML = try? await postCGI(printer: printer, endpoint: "prninfo_data.cgi", body: "GETINFO=0", password: password) {
                    let st = Self.parsePrinterStatus(prnXML)
                    if st.requiresPanelAttention {
                        throw RemoteUIError.printerAttentionRequired(warningID: st.warningID, errDispState: st.errDispState)
                    }
                }
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                continue
            }
        }

        if needsPolling {
            try await waitForPollingCompletion(printer: printer, password: password)
        }
    }

    private func waitForPollingCompletion(printer: DiscoveredPrinter, password: String) async throws {
        for _ in 0..<30 {
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            let poll = try await pollJobStatus(printer: printer, password: password)
            switch poll.state {
            case .succeeded:
                return
            case .failed:
                throw RemoteUIError.rejected(result: "HTTP_JOB_ERROR", detail: poll.warningID)
            case .canceled:
                throw RemoteUIError.rejected(result: "HTTP_JOB_CANCEL", detail: poll.warningID)
            case .inProgress, .errorProgress, .unknown:
                continue
            }
        }
        throw RemoteUIError.pollingTimedOut
    }

    // MARK: - Core Authenticated HTTPS Transport

    public func postCGI(
        printer: DiscoveredPrinter,
        endpoint: String,
        body: String,
        password: String,
        timeout: TimeInterval = 15
    ) async throws -> String {
        let cleanEndpoint = endpoint.hasPrefix("/") ? String(endpoint.dropFirst()) : endpoint
        let url = URL(string: "https://\(printer.preferredAddress):\(printer.ippsPort)/rui/\(cleanEndpoint)")!
        let start = Date()

        let cred = Data("ADMIN:\(password)".utf8).base64EncodedString()
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("Basic \(cred)", forHTTPHeaderField: "Authorization")
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.setValue("close", forHTTPHeaderField: "Connection")
        req.httpBody = Data(body.utf8)
        req.timeoutInterval = timeout

        var lastError: Error?
        for attempt in 0..<2 {
            do {
                let (data, resp) = try await session.data(for: req)
                guard let http = resp as? HTTPURLResponse else {
                    throw RemoteUIError.httpError(-1, "Non-HTTP response")
                }
                if http.statusCode == 401 {
                    await logger.record(
                        kind: .http, operation: "RUI POST \(cleanEndpoint)", endpoint: url.absoluteString,
                        startTime: start, statusText: "HTTP 401 Unauthorized", isError: true
                    )
                    throw RemoteUIError.unauthorized
                }
                let text = String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
                await logger.record(
                    kind: .http,
                    operation: "RUI POST \(cleanEndpoint)",
                    endpoint: url.absoluteString,
                    startTime: start,
                    statusText: "HTTP \(http.statusCode)",
                    isError: !(200...299).contains(http.statusCode),
                    details: "\(data.count) B"
                )
                guard (200...299).contains(http.statusCode) else {
                    throw RemoteUIError.httpError(http.statusCode, HTTPURLResponse.localizedString(forStatusCode: http.statusCode))
                }
                return text
            } catch let nsErr as NSError where nsErr.domain == NSURLErrorDomain && nsErr.code == NSURLErrorNetworkConnectionLost && attempt == 0 {
                lastError = nsErr
                try? await Task.sleep(nanoseconds: 150_000_000)
                continue
            } catch {
                if !(error is RemoteUIError) {
                    await logger.record(
                        kind: .http, operation: "RUI POST \(cleanEndpoint)", endpoint: url.absoluteString,
                        startTime: start, statusText: "Error", isError: true, details: error.localizedDescription
                    )
                }
                throw error
            }
        }
        throw lastError ?? RemoteUIError.httpError(-1, "Connection lost")
    }

    // MARK: - Pure XML Parsers (Unit-Testable)

    public static func parsePrinterStatus(_ xml: String) -> RUIPrinterStatus {
        var s = RUIPrinterStatus()
        s.bstState = Int(tagValue("BST_STATE", in: xml) ?? "0") ?? 0
        s.errDispState = tagValue("ERR_DISP_STATE", in: xml) ?? "HTTP_ERR_DISP_IDLE"
        s.warningID = tagValue("WARNING_ID", in: xml) ?? "NO_ERR"
        s.networkMode = tagValue("MODE", in: xml) ?? "NORMAL"
        s.powerSource = tagValue("BATTERYREST", in: xml) ?? "AC_ON"
        s.supportURL = tagValue("SUP_URL", in: xml) ?? ""
        s.inkInfoURL = tagValue("INK_URL", in: xml) ?? ""
        return s
    }

    public static func parseLANSettings(_ xml: String) -> RUILANSettings {
        var s = RUILANSettings()
        s.connectType = tagValue("CONNECT_TYPE", in: xml) ?? ""
        s.macAddress = tagValue("MAC_ADD", in: xml) ?? ""
        s.ipv4Address = tagValue("IPV4_ADD", in: xml) ?? ""
        s.ipv4Mask = tagValue("IPV4_MASK", in: xml) ?? ""
        s.ipv4Gateway = tagValue("IPV4_GATEWAY", in: xml) ?? ""
        s.ipv6Address = tagValue("IPV6_ADD", in: xml) ?? ""
        s.ipv6PrefixLength = tagValue("IPV6_LENGTH", in: xml) ?? ""
        s.ipv6Gateway = tagValue("IPV6_GATEWAY", in: xml) ?? ""
        s.ipsec = tagValue("IPSEC", in: xml) ?? ""
        s.communicationMode = tagValue("COM_MODE", in: xml) ?? ""
        s.ssid = tagValue("SSID", in: xml) ?? ""
        s.security = tagValue("LAN_SECURITY", in: xml) ?? ""
        s.signalStrength = Int(tagValue("SIGNAL_STRENGTH", in: xml) ?? "0") ?? 0
        s.linkQuality = Int(tagValue("LINK_QUALITY", in: xml) ?? "0") ?? 0
        s.linkSpeedMbps = Int(tagValue("TRANSMISSION", in: xml) ?? "0") ?? 0
        return s
    }

    public static func parseUtilitiesSettings(_ xml: String) -> RUIUtilitiesSettings {
        var u = RUIUtilitiesSettings()
        if let sm = tagValue("SILENT_MODE", in: xml), let opt = QuietModeOption(rawValue: sm.uppercased()) {
            u.quietMode = opt
        }
        u.quietStartHour = Int(tagValue("ST_TIME_H", in: xml) ?? "21") ?? 21
        u.quietStartMinute = Int(tagValue("ST_TIME_M", in: xml) ?? "0") ?? 0
        u.quietEndHour = Int(tagValue("END_TIME_H", in: xml) ?? "7") ?? 7
        u.quietEndMinute = Int(tagValue("END_TIME_M", in: xml) ?? "0") ?? 0
        u.autoPowerOn = (tagValue("POWER_SAVE_ON", in: xml) == "1")
        u.autoPowerOff = (tagValue("POWER_SAVE_OFF", in: xml) == "1")
        let mins = Int(tagValue("POWER_SAVE_TIME", in: xml) ?? "240") ?? 240
        u.autoPowerOffMinutes = AutoPowerOffMinutes(rawValue: mins) ?? .min240
        u.inkDryingWaitLevel = max(1, min(5, Int(tagValue("DRY_LEVEL", in: xml) ?? "3") ?? 3))
        u.preventPaperAbrasion = (tagValue("PAPER_GAP", in: xml) == "1")
        u.detectPaperWidth = (tagValue("DETECT_PAPER_WIDTH", in: xml) == "1")
        u.detectMediaMismatch = (tagValue("DETECT_MEDIAINFO_MISMATCH", in: xml) == "1")
        return u
    }

    public static func parseAirPrintSettings(_ xml: String) -> RUIAirPrintSettings {
        var a = RUIAirPrintSettings()
        a.bonjourName = tagValue("BONNAME", in: xml) ?? "Canon MX490 series"
        a.locationNote = tagValue("BONNOTE", in: xml) ?? ""
        a.latNorth = (tagValue("GEOLOC1_NS", in: xml) ?? "0") == "1"
        a.latDegrees = Int(tagValue("GEOLOC1_TIME", in: xml) ?? "0") ?? 0
        a.latMinutes = Int(tagValue("GEOLOC1_MIN", in: xml) ?? "0") ?? 0
        a.latSeconds = Int(tagValue("GEOLOC1_SEC1", in: xml) ?? "0") ?? 0
        a.latFraction = Int(tagValue("GEOLOC1_SEC2", in: xml) ?? "0") ?? 0
        a.lonEast = (tagValue("GEOLOC2_EW", in: xml) ?? "0") == "1"
        a.lonDegrees = Int(tagValue("GEOLOC2_TIME", in: xml) ?? "0") ?? 0
        a.lonMinutes = Int(tagValue("GEOLOC2_MIN", in: xml) ?? "0") ?? 0
        a.lonSeconds = Int(tagValue("GEOLOC2_SEC1", in: xml) ?? "0") ?? 0
        a.lonFraction = Int(tagValue("GEOLOC2_SEC2", in: xml) ?? "0") ?? 0
        a.altitude = Int(tagValue("GEOALTI", in: xml) ?? "0") ?? 0
        a.airPrintEnabled = (tagValue("AAPBATCHSET", in: xml) ?? "1") == "1"
        a.detectPaperWidth = (tagValue("DETECT_PAPER_WIDTH", in: xml) ?? "1") == "1"
        return a
    }

    public static func parseFirmwareAndNetwork(_ xml: String, faxXML: String?) -> RUIFirmwareAndNetwork {
        var f = RUIFirmwareAndNetwork()
        f.currentVersion = tagValue("FIRM_CURRENT_VER", in: xml) ?? "4.030"
        f.latestVersion = tagValue("FIRM_LATEST_VER", in: xml) ?? f.currentVersion
        f.updateAvailable = !f.latestVersion.isEmpty && f.latestVersion != f.currentVersion
        f.dnsAuto = (tagValue("DNS_AUTO", in: xml) ?? "1") == "1"
        f.dnsPrimary = tagValue("DNS_PRIM", in: xml) ?? ""
        f.dnsSecondary = tagValue("DNS_SCND", in: xml) ?? ""
        f.proxyEnabled = (tagValue("PRX_USE", in: xml) ?? "0") == "1"
        f.proxyAddress = tagValue("PRX_ADDR", in: xml) ?? ""
        f.proxyPort = tagValue("PRX_PORT", in: xml) ?? ""
        f.proxyAuthEnabled = (tagValue("PRX_USER_AUTHMODE", in: xml) ?? "0") == "1"
        f.proxyUsername = tagValue("PRX_USER_NAME", in: xml) ?? ""
        if let faxXML {
            f.faxStatus = tagValue("STATUS", in: faxXML) ?? "READY"
            f.faxMemoryCount = Int(tagValue("EXST_MEM_NUM", in: faxXML) ?? "0") ?? 0
        }
        return f
    }

    public static func parseSecurity(
        scopeXML: String,
        restrictionsXML: String,
        tlsInfoXML: String,
        tlsFoundXML: String?,
        tlsCsrXML: String?
    ) -> RUISecurityInfo {
        var s = RUISecurityInfo()
        s.adminPasswordSet = (tagValue("ADMIN_PW", in: scopeXML) ?? "SET") == "SET"
        s.scope = tagValue("SCOPE", in: scopeXML) ?? "RUI_NETTOOL"

        var r = RUIOperationRestrictions()
        r.enabled = (tagValue("STATUS", in: restrictionsXML) ?? "CLEAR") == "SET"
        r.copyMode = tagValue("COPY", in: restrictionsXML) ?? "CLEAR"
        r.restrictPrint = (tagValue("PRINT", in: restrictionsXML) ?? "CLEAR") == "SET"
        r.restrictScanToMemory = (tagValue("SCAN_TO_MEMORY", in: restrictionsXML) ?? "CLEAR") == "SET"
        r.restrictScanToFolder = (tagValue("SCAN_TO_FOLDER", in: restrictionsXML) ?? "CLEAR") == "SET"
        r.restrictFaxSend = (tagValue("FAX_TRANSMISSION", in: restrictionsXML) ?? "CLEAR") == "SET"
        r.restrictFaxReceive = (tagValue("FAX_RECEIVE", in: restrictionsXML) ?? "CLEAR") == "SET"
        r.restrictAddressBook = (tagValue("ADD_BOOK", in: restrictionsXML) ?? "CLEAR") == "SET"
        s.restrictions = r

        var t = RUITLSCertInfo()
        t.version = tagValue("VERSION", in: tlsInfoXML) ?? ""
        t.serialNumber = (tagValue("NUMBER", in: tlsInfoXML) ?? "").trimmingCharacters(in: .whitespaces)
        t.issuer = tagValue("ISSUER", in: tlsInfoXML) ?? ""
        t.subject = tagValue("SUBJECT", in: tlsInfoXML) ?? ""
        t.startDate = tagValue("START_DATE", in: tlsInfoXML) ?? ""
        t.endDate = tagValue("END_DATE", in: tlsInfoXML) ?? ""
        t.keyBits = tagValue("KEY_BIT", in: tlsInfoXML) ?? ""
        t.sha1Fingerprint = (tagValue("HASH", in: tlsInfoXML) ?? "").trimmingCharacters(in: .whitespaces)
        t.hasCustomCert = (tagValue("CERT_FOUND", in: tlsFoundXML ?? "") ?? "0") == "1"
        t.hasCSR = (tagValue("CSR_CREATED", in: tlsCsrXML ?? "") ?? "0") == "1"
        s.tlsCert = t
        return s
    }

    public static func parseCloudStatus(gcpXML: String?, ijcpcXML: String?) -> RUICloudStatus {
        var c = RUICloudStatus()
        c.googleCloudPrintRegistered = (tagValue("GCP_REGISTERD", in: gcpXML ?? "") ?? "0") == "1"
        c.canonIJCloudRegistered = (tagValue("REGISTERD", in: ijcpcXML ?? "") ?? "0") == "1"
        return c
    }

    /// Returns `true` when the printer responded `RW_POLLING` and requires `get_job_status.cgi` polling.
    @discardableResult
    public static func checkWriteResult(_ xml: String, acceptedResults: [String]) throws -> Bool {
        let res = tagValue("RESULT", in: xml) ?? ""
        if res == "RW_POLLING" { return true }
        if res == "LOCKED" { throw RemoteUIError.locked }
        if res == "RW_NG" || res == "NG" {
            let bst = Int(tagValue("BST_STATE", in: xml) ?? "0") ?? 0
            let warn = tagValue("WARNING_ID", in: xml) ?? ""
            let errDisp = tagValue("ERR_DISP_STATE", in: xml) ?? ""
            let detail = tagValue("DETAIL", in: xml) ?? tagValue("NG_DETAIL", in: xml) ?? ""
            if warn == "NO_IDLE" || bst == 1 || bst == 2 {
                throw RemoteUIError.printerBusy(detail: warn.isEmpty ? "BST_STATE=\(bst)" : warn)
            }
            if bst == 3 || bst == 4 || errDisp == "HTTP_ERR_DISP_DWS_ETC" {
                throw RemoteUIError.printerAttentionRequired(warningID: warn, errDispState: errDisp.isEmpty ? "BST_STATE=\(bst)" : errDisp)
            }
            throw RemoteUIError.rejected(result: res, detail: detail)
        }
        if !res.isEmpty && !acceptedResults.contains(res) {
            throw RemoteUIError.rejected(result: res, detail: "")
        }
        return false
    }

    public static func tagValue(_ tag: String, in xml: String) -> String? {
        let open = "<\(tag)>"
        let close = "</\(tag)>"
        guard let s = xml.range(of: open), let e = xml.range(of: close, range: s.upperBound..<xml.endIndex) else {
            return nil
        }
        return String(xml[s.upperBound..<e.lowerBound])
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func formEncode(_ s: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return s.addingPercentEncoding(withAllowedCharacters: allowed) ?? s
    }
}
