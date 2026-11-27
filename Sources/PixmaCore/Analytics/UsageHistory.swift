import Foundation

// MARK: - Usage & Ink Analytics Models

public enum UsageColorCategory: String, Codable, Sendable, CaseIterable, Identifiable {
    case blackAndWhite = "Black & White"
    case color = "Color"

    public var id: String { rawValue }

    public var shortLabel: String {
        switch self {
        case .blackAndWhite: return "B&W"
        case .color: return "Color"
        }
    }

    public static func classify(colorMode: String?) -> UsageColorCategory {
        guard let raw = colorMode?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !raw.isEmpty else {
            return .color
        }
        if raw.contains("gray") || raw.contains("grey") || raw.contains("mono") || raw.contains("black") || raw == "bw" || raw == "b&w" || raw == "w8" {
            return .blackAndWhite
        }
        return .color
    }
}

public enum UsageTimeRange: String, CaseIterable, Identifiable, Sendable {
    case day24h = "24H"
    case days7 = "7D"
    case days30 = "30D"
    case allTime = "All"

    public var id: String { rawValue }

    public var fullLabel: String {
        switch self {
        case .day24h: return "Last 24 Hours"
        case .days7: return "Last 7 Days"
        case .days30: return "Last 30 Days"
        case .allTime: return "All Time"
        }
    }

    public func startDate(relativeTo now: Date) -> Date? {
        switch self {
        case .day24h: return now.addingTimeInterval(-86_400)
        case .days7: return now.addingTimeInterval(-7 * 86_400)
        case .days30: return now.addingTimeInterval(-30 * 86_400)
        case .allTime: return nil
        }
    }
}

public enum UsageColorFilter: String, CaseIterable, Identifiable, Sendable {
    case all = "Color & B&W"
    case blackAndWhite = "B&W"
    case color = "Color"

    public var id: String { rawValue }

    public func matches(_ category: UsageColorCategory) -> Bool {
        switch self {
        case .all: return true
        case .blackAndWhite: return category == .blackAndWhite
        case .color: return category == .color
        }
    }
}

public enum UsageJobSource: String, Codable, Sendable {
    case cupsMacOS = "macOS ⌘P"
    case pixmaBarDirect = "PixmaBar"
    case printerIPP = "Printer IPP"
}

public struct InkTelemetrySample: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var timestamp: Date
    public var printerKey: String
    public var blackPercent: Int
    public var colorPercent: Int
    public var blackHealth: String
    public var colorHealth: String
    public var wifiSignalPercent: Int?
    public var uptimeSeconds: Int
    public var bwOnlyMode: Bool

    public init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        printerKey: String,
        blackPercent: Int,
        colorPercent: Int,
        blackHealth: String = "SET",
        colorHealth: String = "SET",
        wifiSignalPercent: Int? = nil,
        uptimeSeconds: Int = 0,
        bwOnlyMode: Bool = false
    ) {
        self.id = id
        self.timestamp = timestamp
        self.printerKey = printerKey
        self.blackPercent = max(0, min(100, blackPercent))
        self.colorPercent = max(0, min(100, colorPercent))
        self.blackHealth = blackHealth
        self.colorHealth = colorHealth
        self.wifiSignalPercent = wifiSignalPercent
        self.uptimeSeconds = uptimeSeconds
        self.bwOnlyMode = bwOnlyMode
    }
}

public struct UsageJobRecord: Identifiable, Codable, Hashable, Sendable {
    public var id: String
    public var jobID: Int
    public var printerKey: String
    public var name: String
    public var appName: String?
    public var userName: String
    public var startedAt: Date
    public var completedAt: Date
    public var pages: Int
    public var copies: Int
    public var colorCategory: UsageColorCategory
    public var mediaSize: String
    public var payloadKB: Int
    public var source: UsageJobSource
    public var state: String

    public init(
        id: String,
        jobID: Int,
        printerKey: String,
        name: String,
        appName: String? = nil,
        userName: String = "",
        startedAt: Date,
        completedAt: Date,
        pages: Int,
        copies: Int = 1,
        colorCategory: UsageColorCategory,
        mediaSize: String = "Letter",
        payloadKB: Int = 0,
        source: UsageJobSource,
        state: String = "Completed"
    ) {
        self.id = id
        self.jobID = jobID
        self.printerKey = printerKey
        self.name = name
        self.appName = appName
        self.userName = userName
        self.startedAt = startedAt
        self.completedAt = completedAt
        self.pages = max(1, pages)
        self.copies = max(1, copies)
        self.colorCategory = colorCategory
        self.mediaSize = mediaSize
        self.payloadKB = max(0, payloadKB)
        self.source = source
        self.state = state
    }

    public var totalSheets: Int { max(1, pages) }

    public var durationSeconds: Int {
        max(0, Int(completedAt.timeIntervalSince(startedAt).rounded()))
    }

    /// Transparent heuristic ink consumption estimate (% of PG-245 / CL-246 ISO ~180-page cartridge)
    /// weighted modestly by payload size when raster density is known.
    public var estimatedBlackInkPercent: Double {
        let basePerPage = 100.0 / 180.0 // ~0.556% per ISO 5%-coverage page
        let densityFactor = payloadDensityMultiplier
        switch colorCategory {
        case .blackAndWhite:
            return Double(totalSheets) * basePerPage * densityFactor
        case .color:
            return Double(totalSheets) * basePerPage * 0.35 * densityFactor
        }
    }

    public var estimatedColorInkPercent: Double {
        guard colorCategory == .color else { return 0 }
        let basePerPage = 100.0 / 180.0
        return Double(totalSheets) * basePerPage * payloadDensityMultiplier
    }

    private var payloadDensityMultiplier: Double {
        guard payloadKB > 0 else { return 1.0 }
        let kbPerPage = Double(payloadKB) / Double(max(1, totalSheets))
        // Typical 600 DPI text page ~250-900 KB; dense graphics/photos ~1500-3500 KB
        return min(2.0, max(0.65, kbPerPage / 1100.0))
    }
}

public struct UsageScanRecord: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var timestamp: Date
    public var printerKey: String
    public var source: String         // "Platen" or "ADF"
    public var pageCount: Int
    public var dpi: Int
    public var colorMode: String      // "Color", "Grayscale", "Document B&W"

    public init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        printerKey: String,
        source: String,
        pageCount: Int,
        dpi: Int,
        colorMode: String
    ) {
        self.id = id
        self.timestamp = timestamp
        self.printerKey = printerKey
        self.source = source
        self.pageCount = max(1, pageCount)
        self.dpi = dpi
        self.colorMode = colorMode
    }
}

public struct UsageMaintenanceRecord: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var timestamp: Date
    public var printerKey: String
    public var actionID: String
    public var title: String
    public var usesPaper: Bool
    public var succeeded: Bool

    public init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        printerKey: String,
        actionID: String,
        title: String,
        usesPaper: Bool,
        succeeded: Bool = true
    ) {
        self.id = id
        self.timestamp = timestamp
        self.printerKey = printerKey
        self.actionID = actionID
        self.title = title
        self.usesPaper = usesPaper
        self.succeeded = succeeded
    }
}

public struct CartridgeReplacementEvent: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var timestamp: Date
    public var printerKey: String
    public var isColor: Bool
    public var cartridgeModel: String
    public var previousPercent: Int
    public var newPercent: Int

    public init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        printerKey: String,
        isColor: Bool,
        cartridgeModel: String,
        previousPercent: Int,
        newPercent: Int
    ) {
        self.id = id
        self.timestamp = timestamp
        self.printerKey = printerKey
        self.isColor = isColor
        self.cartridgeModel = cartridgeModel
        self.previousPercent = previousPercent
        self.newPercent = newPercent
    }
}

public struct UsageHistoryDatabase: Codable, Hashable, Sendable {
    public var schemaVersion: Int = 1
    public var inkSamples: [InkTelemetrySample] = []
    public var jobs: [UsageJobRecord] = []
    public var scans: [UsageScanRecord] = []
    public var maintenanceEvents: [UsageMaintenanceRecord] = []
    public var replacements: [CartridgeReplacementEvent] = []

    public init(
        schemaVersion: Int = 1,
        inkSamples: [InkTelemetrySample] = [],
        jobs: [UsageJobRecord] = [],
        scans: [UsageScanRecord] = [],
        maintenanceEvents: [UsageMaintenanceRecord] = [],
        replacements: [CartridgeReplacementEvent] = []
    ) {
        self.schemaVersion = schemaVersion
        self.inkSamples = inkSamples
        self.jobs = jobs
        self.scans = scans
        self.maintenanceEvents = maintenanceEvents
        self.replacements = replacements
    }
}

// MARK: - Persistent Atomic JSON Usage Store

public final class UsageHistoryStore: @unchecked Sendable {
    public static let maxInkSamples = 20_000
    public static let maxJobs = 5_000
    public static let periodicSampleIntervalSeconds: TimeInterval = 10 * 60 // 10 min

    public let fileURL: URL
    private let lock = NSLock()
    private var db: UsageHistoryDatabase

    public init(fileURL: URL? = nil) {
        if let fileURL {
            self.fileURL = fileURL
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
            self.fileURL = appSupport
                .appendingPathComponent("PixmaBar", isDirectory: true)
                .appendingPathComponent("usage-history.json")
        }
        self.db = Self.loadFromDisk(url: self.fileURL)
    }

    public func snapshot() -> UsageHistoryDatabase {
        lock.withLock { db }
    }

    /// Records a live ink telemetry sample whenever levels change, mode changes, or the periodic cadence elapses.
    /// Also detects cartridge refills/replacements (`>= +20%` upward jump).
    @discardableResult
    public func recordInkSample(
        printerKey: String,
        blackPercent: Int,
        colorPercent: Int,
        blackHealth: String,
        colorHealth: String,
        blackModel: String = "PG-245",
        colorModel: String = "CL-246",
        wifiSignalPercent: Int?,
        uptimeSeconds: Int,
        bwOnlyMode: Bool,
        at now: Date = Date(),
        force: Bool = false
    ) -> Bool {
        let changed: Bool = lock.withLock {
            let last = db.inkSamples.last(where: { $0.printerKey == printerKey }) ?? db.inkSamples.last
            if let last {
                let blackDiff = blackPercent - last.blackPercent
                let colorDiff = colorPercent - last.colorPercent

                // Detect physical cartridge replacement / refill (>= +20% jump)
                if blackDiff >= 20 {
                    db.replacements.append(CartridgeReplacementEvent(
                        timestamp: now,
                        printerKey: printerKey,
                        isColor: false,
                        cartridgeModel: blackModel,
                        previousPercent: last.blackPercent,
                        newPercent: blackPercent
                    ))
                }
                if colorDiff >= 20 {
                    db.replacements.append(CartridgeReplacementEvent(
                        timestamp: now,
                        printerKey: printerKey,
                        isColor: true,
                        cartridgeModel: colorModel,
                        previousPercent: last.colorPercent,
                        newPercent: colorPercent
                    ))
                }

                let levelsChanged = (blackPercent != last.blackPercent || colorPercent != last.colorPercent)
                let modeChanged = (bwOnlyMode != last.bwOnlyMode)
                let cadenceElapsed = now.timeIntervalSince(last.timestamp) >= Self.periodicSampleIntervalSeconds
                guard force || levelsChanged || modeChanged || cadenceElapsed else {
                    return false
                }
            }

            let sample = InkTelemetrySample(
                timestamp: now,
                printerKey: printerKey,
                blackPercent: blackPercent,
                colorPercent: colorPercent,
                blackHealth: blackHealth,
                colorHealth: colorHealth,
                wifiSignalPercent: wifiSignalPercent,
                uptimeSeconds: uptimeSeconds,
                bwOnlyMode: bwOnlyMode
            )
            db.inkSamples.append(sample)
            if db.inkSamples.count > Self.maxInkSamples {
                db.inkSamples.removeFirst(db.inkSamples.count - Self.maxInkSamples)
            }
            return true
        }
        if changed { saveToDisk() }
        return changed
    }

    /// Merges one or more print jobs with deduplication (updating richer metadata if a CUPS record supersedes a sparse IPP record).
    @discardableResult
    public func upsertJobs(_ incoming: [UsageJobRecord]) -> Bool {
        guard !incoming.isEmpty else { return false }
        let changed: Bool = lock.withLock {
            var didChange = false
            for job in incoming {
                if let idx = db.jobs.firstIndex(where: { $0.id == job.id }) {
                    let existing = db.jobs[idx]
                    // Update if incoming brings richer metadata (e.g. hydrated CUPS ColorModel, appName, payloadKB, pages, or better name)
                    let improved = (existing.payloadKB == 0 && job.payloadKB > 0)
                        || (existing.appName == nil && job.appName != nil)
                        || (existing.colorCategory != job.colorCategory && job.appName != nil)
                        || (existing.pages < job.pages)
                        || (existing.name.hasPrefix("Print Job #") && !job.name.hasPrefix("Print Job #"))
                    if improved {
                        db.jobs[idx] = job
                        didChange = true
                    }
                } else {
                    // Prevent cross-source duplicate if an IPP completed job matches a CUPS/direct job within ±90s with same page count
                    let nearDuplicate = db.jobs.firstIndex { existing in
                        existing.source != job.source
                            && abs(existing.completedAt.timeIntervalSince(job.completedAt)) <= 90
                            && existing.pages == job.pages
                    }
                    if let dupIdx = nearDuplicate {
                        // Prefer CUPS or PixmaBar Direct over sparse Printer IPP
                        if db.jobs[dupIdx].source == .printerIPP && job.source != .printerIPP {
                            db.jobs[dupIdx] = job
                            didChange = true
                        }
                    } else {
                        db.jobs.append(job)
                        didChange = true
                    }
                }
            }
            if didChange {
                db.jobs.sort { $0.completedAt > $1.completedAt }
                if db.jobs.count > Self.maxJobs {
                    db.jobs = Array(db.jobs.prefix(Self.maxJobs))
                }
            }
            return didChange
        }
        if changed { saveToDisk() }
        return changed
    }

    public func recordScan(_ scan: UsageScanRecord) {
        lock.withLock {
            db.scans.insert(scan, at: 0)
            if db.scans.count > Self.maxJobs {
                db.scans = Array(db.scans.prefix(Self.maxJobs))
            }
        }
        saveToDisk()
    }

    public func recordMaintenance(_ event: UsageMaintenanceRecord) {
        lock.withLock {
            db.maintenanceEvents.insert(event, at: 0)
            if db.maintenanceEvents.count > 1_000 {
                db.maintenanceEvents = Array(db.maintenanceEvents.prefix(1_000))
            }
        }
        saveToDisk()
    }

    public func clearAll() {
        lock.withLock {
            db = UsageHistoryDatabase()
        }
        saveToDisk()
    }

    public func exportJSON() throws -> Data {
        let snap = snapshot()
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        enc.dateEncodingStrategy = .iso8601
        return try enc.encode(snap)
    }

    public func exportCSV() -> String {
        let snap = snapshot()
        let iso = ISO8601DateFormatter()
        var lines: [String] = []
        lines.append("type,timestamp,title,color_mode,pages,media_size,payload_kb,duration_sec,source,black_pct,color_pct")
        for job in snap.jobs {
            let cleanName = job.name.replacingOccurrences(of: "\"", with: "\"\"")
            let src = (job.appName.map { "\($0) (\(job.source.rawValue))" } ?? job.source.rawValue)
                .replacingOccurrences(of: "\"", with: "\"\"")
            lines.append("print,\(iso.string(from: job.completedAt)),\"\(cleanName)\",\(job.colorCategory.rawValue),\(job.pages),\"\(job.mediaSize)\",\(job.payloadKB),\(job.durationSeconds),\"\(src)\",,")
        }
        for sc in snap.scans {
            lines.append("scan,\(iso.string(from: sc.timestamp)),\"WSD Scan (\(sc.source) \(sc.dpi) DPI)\",\"\(sc.colorMode)\",\(sc.pageCount),,,0,\"WSD\",,")
        }
        for m in snap.maintenanceEvents {
            let cleanTitle = m.title.replacingOccurrences(of: "\"", with: "\"\"")
            lines.append("maintenance,\(iso.string(from: m.timestamp)),\"\(cleanTitle)\",,\(m.usesPaper ? 1 : 0),,,0,\"Remote UI\",,")
        }
        for s in snap.inkSamples {
            lines.append("ink_sample,\(iso.string(from: s.timestamp)),\"Telemetry Snapshot\",\(s.bwOnlyMode ? "B&W Only" : "Standard"),,,,,\"BJNP/IPP\",\(s.blackPercent),\(s.colorPercent)")
        }
        return lines.joined(separator: "\n") + "\n"
    }

    private func saveToDisk() {
        let snap = lock.withLock { db }
        do {
            let dir = fileURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let enc = JSONEncoder()
            enc.dateEncodingStrategy = .iso8601
            let data = try enc.encode(snap)
            try data.write(to: fileURL, options: .atomic)
        } catch {
            // Best-effort persistence
        }
    }

    private static func loadFromDisk(url: URL) -> UsageHistoryDatabase {
        guard let data = try? Data(contentsOf: url) else { return UsageHistoryDatabase() }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        return (try? dec.decode(UsageHistoryDatabase.self, from: data)) ?? UsageHistoryDatabase()
    }
}

// MARK: - Pure Analytics & Chart Aggregation Engine

public struct InkTimelinePoint: Identifiable, Hashable, Sendable {
    public var id: String
    public var timestamp: Date
    public var series: String       // "Black (PG-245)" or "Color (CL-246)"
    public var isColor: Bool
    public var levelPercent: Int
}

public struct VolumeBucketPoint: Identifiable, Hashable, Sendable {
    public var id: String
    public var bucketDate: Date
    public var label: String
    public var colorCategory: UsageColorCategory
    public var pages: Int
    public var estimatedInkPercent: Double
    public var payloadMB: Double
}

public struct DayOfWeekPoint: Identifiable, Hashable, Sendable {
    public var id: String
    public var weekdayIndex: Int    // 1=Mon ... 7=Sun
    public var dayLabel: String
    public var colorCategory: UsageColorCategory
    public var pages: Int
}

public struct BreakdownItem: Identifiable, Hashable, Sendable {
    public var id: String { label }
    public var label: String
    public var count: Int
    public var share: Double
}

public struct WiFiSignalPoint: Identifiable, Hashable, Sendable {
    public var id: UUID
    public var timestamp: Date
    public var signalPercent: Int
}

public struct UsageAnalyticsSnapshot: Sendable {
    public var range: UsageTimeRange
    public var colorFilter: UsageColorFilter
    public var generatedAt: Date

    // Print totals (unfiltered by colorFilter for split comparisons, plus filtered)
    public var totalPagesAll: Int
    public var bwPages: Int
    public var colorPages: Int
    public var bwSharePercent: Double
    public var colorSharePercent: Double

    public var totalJobsAll: Int
    public var bwJobs: Int
    public var colorJobs: Int

    public var filteredPages: Int
    public var filteredJobs: [UsageJobRecord]
    public var averageJobDurationSeconds: Double
    public var totalPayloadMB: Double

    // Ink telemetry & burn-rate projections
    public var currentBlackPercent: Int
    public var currentColorPercent: Int
    public var blackDeltaInRange: Int
    public var colorDeltaInRange: Int
    public var estimatedBlackInkUsedInRange: Double
    public var estimatedColorInkUsedInRange: Double
    public var blackBurnRatePerWeek: Double?
    public var colorBurnRatePerWeek: Double?
    public var estimatedBlackDaysRemaining: Int?
    public var estimatedColorDaysRemaining: Int?
    public var estimatedBlackPagesRemaining: Int
    public var estimatedColorPagesRemaining: Int
    public var sampleCountInRange: Int
    public var isLiveBaselineOnly: Bool

    // Chart series
    public var inkTimeline: [InkTimelinePoint]
    public var inkSamplesInRange: [InkTelemetrySample]
    public var volumeBuckets: [VolumeBucketPoint]
    public var dayOfWeekSeries: [DayOfWeekPoint]
    public var appBreakdown: [BreakdownItem]
    public var mediaBreakdown: [BreakdownItem]
    public var wifiSeries: [WiFiSignalPoint]
    public var replacementsInRange: [CartridgeReplacementEvent]

    // Scans & Maintenance
    public var scansInRange: [UsageScanRecord]
    public var totalScannedPages: Int
    public var platenScannedPages: Int
    public var adfScannedPages: Int
    public var maintenanceInRange: [UsageMaintenanceRecord]
}

public enum UsageAnalyticsEngine {
    /// Computes all KPI metrics, temporal chart series, burn rates, and breakdowns cleanly and deterministically.
    public static func compute(
        database: UsageHistoryDatabase,
        range: UsageTimeRange,
        colorFilter: UsageColorFilter,
        liveBlackPercent: Int?,
        liveColorPercent: Int?,
        liveWiFiPercent: Int?,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> UsageAnalyticsSnapshot {
        let cutoff = range.startDate(relativeTo: now)

        let rangeJobsAll = database.jobs
            .filter { cutoff == nil || $0.completedAt >= cutoff! }
            .sorted { $0.completedAt > $1.completedAt }
        let filteredJobs = rangeJobsAll.filter { colorFilter.matches($0.colorCategory) }

        let bwJobList = rangeJobsAll.filter { $0.colorCategory == .blackAndWhite }
        let colorJobList = rangeJobsAll.filter { $0.colorCategory == .color }

        let bwPages = bwJobList.reduce(0) { $0 + $1.totalSheets }
        let colorPages = colorJobList.reduce(0) { $0 + $1.totalSheets }
        let totalPagesAll = bwPages + colorPages
        let bwShare = totalPagesAll > 0 ? (Double(bwPages) / Double(totalPagesAll)) * 100.0 : 0
        let colorShare = totalPagesAll > 0 ? (Double(colorPages) / Double(totalPagesAll)) * 100.0 : 0

        let filteredPages = filteredJobs.reduce(0) { $0 + $1.totalSheets }
        let avgDuration: Double = {
            let timed = filteredJobs.filter { $0.durationSeconds > 0 }
            guard !timed.isEmpty else { return 0 }
            return Double(timed.reduce(0) { $0 + $1.durationSeconds }) / Double(timed.count)
        }()
        let totalPayloadMB = Double(filteredJobs.reduce(0) { $0 + $1.payloadKB }) / 1024.0

        let estBlackUsed = rangeJobsAll.reduce(0.0) { $0 + $1.estimatedBlackInkPercent }
        let estColorUsed = rangeJobsAll.reduce(0.0) { $0 + $1.estimatedColorInkPercent }

        // Ink samples in range (sorted ascending chronologically)
        var samples = database.inkSamples
            .filter { cutoff == nil || $0.timestamp >= cutoff! }
            .sorted { $0.timestamp < $1.timestamp }

        let currentBlack = liveBlackPercent ?? samples.last?.blackPercent ?? database.inkSamples.last?.blackPercent ?? 0
        let currentColor = liveColorPercent ?? samples.last?.colorPercent ?? database.inkSamples.last?.colorPercent ?? 0

        // Ensure timeline always has at least a live baseline span so the temporal chart renders cleanly on Day 1
        var isLiveBaselineOnly = false
        if samples.isEmpty && (liveBlackPercent != nil || liveColorPercent != nil) {
            isLiveBaselineOnly = true
            let baselineStart = rangeJobsAll.last?.completedAt ?? now.addingTimeInterval(-3600)
            let clampedStart = min(baselineStart, now.addingTimeInterval(-600))
            samples = [
                InkTelemetrySample(timestamp: clampedStart, printerKey: "live", blackPercent: currentBlack, colorPercent: currentColor, wifiSignalPercent: liveWiFiPercent),
                InkTelemetrySample(timestamp: now, printerKey: "live", blackPercent: currentBlack, colorPercent: currentColor, wifiSignalPercent: liveWiFiPercent),
            ]
        } else if samples.count == 1 {
            isLiveBaselineOnly = true
            let only = samples[0]
            let anchorStart = min(only.timestamp.addingTimeInterval(-1800), now.addingTimeInterval(-600))
            if now.timeIntervalSince(only.timestamp) < 60 {
                samples.insert(
                    InkTelemetrySample(
                        timestamp: anchorStart,
                        printerKey: only.printerKey,
                        blackPercent: only.blackPercent,
                        colorPercent: only.colorPercent,
                        wifiSignalPercent: only.wifiSignalPercent
                    ),
                    at: 0
                )
            } else {
                samples.append(
                    InkTelemetrySample(
                        timestamp: now,
                        printerKey: only.printerKey,
                        blackPercent: currentBlack,
                        colorPercent: currentColor,
                        wifiSignalPercent: liveWiFiPercent ?? only.wifiSignalPercent
                    )
                )
            }
        }

        // Compute net observed ink change (accounting for cartridge replacements if any occurred!)
        let replacementsInRange = database.replacements
            .filter { cutoff == nil || $0.timestamp >= cutoff! }
            .sorted { $0.timestamp < $1.timestamp }

        let blackDelta = computeNetInkDrop(samples: samples, isColor: false)
        let colorDelta = computeNetInkDrop(samples: samples, isColor: true)

        let spanDays: Double = {
            guard let first = samples.first?.timestamp, let last = samples.last?.timestamp else { return 0 }
            return max(0, last.timeIntervalSince(first) / 86_400.0)
        }()

        let blackBurnPerWeek: Double? = (spanDays >= 0.25 && blackDelta > 0) ? (Double(blackDelta) / spanDays) * 7.0 : nil
        let colorBurnPerWeek: Double? = (spanDays >= 0.25 && colorDelta > 0) ? (Double(colorDelta) / spanDays) * 7.0 : nil

        let estBlackDaysLeft: Int? = {
            guard let rate = blackBurnPerWeek, rate > 0.1, currentBlack > 0 else { return nil }
            return max(1, Int((Double(currentBlack) / (rate / 7.0)).rounded()))
        }()
        let estColorDaysLeft: Int? = {
            guard let rate = colorBurnPerWeek, rate > 0.1, currentColor > 0 else { return nil }
            return max(1, Int((Double(currentColor) / (rate / 7.0)).rounded()))
        }()

        // Canon PG-245 / CL-246 standard yield ~180 pages (ISO/IEC 24711); calibrate if real drop + pages exist
        let estBlackPagesLeft: Int = {
            guard currentBlack > 0 else { return 0 }
            if blackDelta >= 5 && bwPages >= 5 {
                let pagesPerPercent = Double(bwPages) / Double(blackDelta)
                return max(1, Int((Double(currentBlack) * pagesPerPercent).rounded()))
            }
            return max(1, Int((Double(currentBlack) * 1.8).rounded()))
        }()
        let estColorPagesLeft: Int = {
            guard currentColor > 0 else { return 0 }
            if colorDelta >= 5 && colorPages >= 5 {
                let pagesPerPercent = Double(colorPages) / Double(colorDelta)
                return max(1, Int((Double(currentColor) * pagesPerPercent).rounded()))
            }
            return max(1, Int((Double(currentColor) * 1.8).rounded()))
        }()

        // Build Ink Timeline points respecting colorFilter
        var timeline: [InkTimelinePoint] = []
        let downsampled = downsample(samples, maxPoints: 180)
        for s in downsampled {
            if colorFilter == .all || colorFilter == .blackAndWhite {
                timeline.append(InkTimelinePoint(
                    id: "\(s.id.uuidString)-bk",
                    timestamp: s.timestamp,
                    series: "Black (PG-245)",
                    isColor: false,
                    levelPercent: s.blackPercent
                ))
            }
            if colorFilter == .all || colorFilter == .color {
                timeline.append(InkTimelinePoint(
                    id: "\(s.id.uuidString)-cl",
                    timestamp: s.timestamp,
                    series: "Color (CL-246)",
                    isColor: true,
                    levelPercent: s.colorPercent
                ))
            }
        }

        // Build temporal volume & estimated ink consumption buckets
        let volumeBuckets = buildVolumeBuckets(
            jobs: rangeJobsAll,
            range: range,
            colorFilter: colorFilter,
            now: now,
            calendar: calendar
        )

        // Build Day-of-Week profile (Mon=1 .. Sun=7)
        let dayOfWeekSeries = buildDayOfWeekProfile(jobs: rangeJobsAll, colorFilter: colorFilter, calendar: calendar)

        // App & Media breakdowns
        let appBreakdown = buildBreakdown(items: filteredJobs.map { $0.appName ?? $0.source.rawValue })
        let mediaBreakdown = buildBreakdown(items: filteredJobs.map { $0.mediaSize.isEmpty ? "Letter" : $0.mediaSize })

        // Wi-Fi signal history
        let wifiSeries: [WiFiSignalPoint] = downsampled.compactMap { s in
            guard let sig = s.wifiSignalPercent, sig > 0 else { return nil }
            return WiFiSignalPoint(id: s.id, timestamp: s.timestamp, signalPercent: sig)
        }

        // Scans & Maintenance
        let scansInRange = database.scans.filter { cutoff == nil || $0.timestamp >= cutoff! }
        let totalScanned = scansInRange.reduce(0) { $0 + $1.pageCount }
        let platenScanned = scansInRange.filter { $0.source.lowercased() != "adf" }.reduce(0) { $0 + $1.pageCount }
        let adfScanned = scansInRange.filter { $0.source.lowercased() == "adf" }.reduce(0) { $0 + $1.pageCount }
        let maintenanceInRange = database.maintenanceEvents.filter { cutoff == nil || $0.timestamp >= cutoff! }

        return UsageAnalyticsSnapshot(
            range: range,
            colorFilter: colorFilter,
            generatedAt: now,
            totalPagesAll: totalPagesAll,
            bwPages: bwPages,
            colorPages: colorPages,
            bwSharePercent: bwShare,
            colorSharePercent: colorShare,
            totalJobsAll: rangeJobsAll.count,
            bwJobs: bwJobList.count,
            colorJobs: colorJobList.count,
            filteredPages: filteredPages,
            filteredJobs: filteredJobs,
            averageJobDurationSeconds: avgDuration,
            totalPayloadMB: totalPayloadMB,
            currentBlackPercent: currentBlack,
            currentColorPercent: currentColor,
            blackDeltaInRange: blackDelta,
            colorDeltaInRange: colorDelta,
            estimatedBlackInkUsedInRange: estBlackUsed,
            estimatedColorInkUsedInRange: estColorUsed,
            blackBurnRatePerWeek: blackBurnPerWeek,
            colorBurnRatePerWeek: colorBurnPerWeek,
            estimatedBlackDaysRemaining: estBlackDaysLeft,
            estimatedColorDaysRemaining: estColorDaysLeft,
            estimatedBlackPagesRemaining: estBlackPagesLeft,
            estimatedColorPagesRemaining: estColorPagesLeft,
            sampleCountInRange: database.inkSamples.filter { cutoff == nil || $0.timestamp >= cutoff! }.count,
            isLiveBaselineOnly: isLiveBaselineOnly,
            inkTimeline: timeline,
            inkSamplesInRange: downsampled,
            volumeBuckets: volumeBuckets,
            dayOfWeekSeries: dayOfWeekSeries,
            appBreakdown: appBreakdown,
            mediaBreakdown: mediaBreakdown,
            wifiSeries: wifiSeries,
            replacementsInRange: replacementsInRange,
            scansInRange: scansInRange,
            totalScannedPages: totalScanned,
            platenScannedPages: platenScanned,
            adfScannedPages: adfScanned,
            maintenanceInRange: maintenanceInRange
        )
    }

    /// Sums only downward ink consumption steps (ignoring cartridge refill jumps!).
    private static func computeNetInkDrop(samples: [InkTelemetrySample], isColor: Bool) -> Int {
        guard samples.count >= 2 else { return 0 }
        var consumed = 0
        for i in 1..<samples.count {
            let prev = isColor ? samples[i - 1].colorPercent : samples[i - 1].blackPercent
            let curr = isColor ? samples[i].colorPercent : samples[i].blackPercent
            if curr < prev {
                consumed += (prev - curr)
            }
        }
        return consumed
    }

    private static func downsample(_ samples: [InkTelemetrySample], maxPoints: Int) -> [InkTelemetrySample] {
        guard samples.count > maxPoints, maxPoints >= 2 else { return samples }
        var result: [InkTelemetrySample] = [samples[0]]
        let step = Double(samples.count - 1) / Double(maxPoints - 1)
        for i in 1..<(maxPoints - 1) {
            let idx = Int((Double(i) * step).rounded())
            result.append(samples[min(samples.count - 1, idx)])
        }
        result.append(samples[samples.count - 1])
        return result
    }

    private static func buildVolumeBuckets(
        jobs: [UsageJobRecord],
        range: UsageTimeRange,
        colorFilter: UsageColorFilter,
        now: Date,
        calendar: Calendar
    ) -> [VolumeBucketPoint] {
        let bucketComponent: Calendar.Component
        let bucketStarts: [Date]
        let formatter = DateFormatter()

        switch range {
        case .day24h:
            bucketComponent = .hour
            formatter.dateFormat = "ha"
            let currentHour = calendar.dateInterval(of: .hour, for: now)?.start ?? now
            bucketStarts = (0..<24).reversed().compactMap { offset in
                calendar.date(byAdding: .hour, value: -offset, to: currentHour)
            }
        case .days7:
            bucketComponent = .day
            formatter.dateFormat = "EEE d"
            let today = calendar.startOfDay(for: now)
            bucketStarts = (0..<7).reversed().compactMap { offset in
                calendar.date(byAdding: .day, value: -offset, to: today)
            }
        case .days30:
            bucketComponent = .day
            formatter.dateFormat = "MMM d"
            let today = calendar.startOfDay(for: now)
            bucketStarts = (0..<30).reversed().compactMap { offset in
                calendar.date(byAdding: .day, value: -offset, to: today)
            }
        case .allTime:
            bucketComponent = .day
            formatter.dateFormat = "MMM d"
            let today = calendar.startOfDay(for: now)
            let earliest = jobs.map(\.completedAt).min().map { calendar.startOfDay(for: $0) }
                ?? calendar.date(byAdding: .day, value: -13, to: today)!
            let daysSpan = max(6, min(60, (calendar.dateComponents([.day], from: earliest, to: today).day ?? 13)))
            bucketStarts = (0...daysSpan).reversed().compactMap { offset in
                calendar.date(byAdding: .day, value: -offset, to: today)
            }
        }

        struct Acc {
            var pages: Int = 0
            var ink: Double = 0
            var kb: Int = 0
        }

        var bwMap: [Date: Acc] = [:]
        var colorMap: [Date: Acc] = [:]

        for job in jobs {
            let bStart: Date
            if bucketComponent == .hour {
                bStart = calendar.dateInterval(of: .hour, for: job.completedAt)?.start ?? job.completedAt
            } else {
                bStart = calendar.startOfDay(for: job.completedAt)
            }
            if job.colorCategory == .blackAndWhite {
                var a = bwMap[bStart] ?? Acc()
                a.pages += job.totalSheets
                a.ink += job.estimatedBlackInkPercent
                a.kb += job.payloadKB
                bwMap[bStart] = a
            } else {
                var a = colorMap[bStart] ?? Acc()
                a.pages += job.totalSheets
                a.ink += job.estimatedColorInkPercent + job.estimatedBlackInkPercent
                a.kb += job.payloadKB
                colorMap[bStart] = a
            }
        }

        var points: [VolumeBucketPoint] = []
        for start in bucketStarts {
            let label = formatter.string(from: start)
            if colorFilter == .all || colorFilter == .blackAndWhite {
                let a = bwMap[start] ?? Acc()
                points.append(VolumeBucketPoint(
                    id: "\(start.timeIntervalSince1970)-bw",
                    bucketDate: start,
                    label: label,
                    colorCategory: .blackAndWhite,
                    pages: a.pages,
                    estimatedInkPercent: a.ink,
                    payloadMB: Double(a.kb) / 1024.0
                ))
            }
            if colorFilter == .all || colorFilter == .color {
                let a = colorMap[start] ?? Acc()
                points.append(VolumeBucketPoint(
                    id: "\(start.timeIntervalSince1970)-color",
                    bucketDate: start,
                    label: label,
                    colorCategory: .color,
                    pages: a.pages,
                    estimatedInkPercent: a.ink,
                    payloadMB: Double(a.kb) / 1024.0
                ))
            }
        }
        return points
    }

    private static func buildDayOfWeekProfile(
        jobs: [UsageJobRecord],
        colorFilter: UsageColorFilter,
        calendar: Calendar
    ) -> [DayOfWeekPoint] {
        // Order Monday (1) through Sunday (7)
        let labels = [(1, "Mon"), (2, "Tue"), (3, "Wed"), (4, "Thu"), (5, "Fri"), (6, "Sat"), (7, "Sun")]
        var bwCounts: [Int: Int] = [:]
        var colorCounts: [Int: Int] = [:]

        for job in jobs {
            let sysWeekday = calendar.component(.weekday, from: job.completedAt) // 1=Sun, 2=Mon...7=Sat
            let monBased = sysWeekday == 1 ? 7 : (sysWeekday - 1)
            if job.colorCategory == .blackAndWhite {
                bwCounts[monBased, default: 0] += job.totalSheets
            } else {
                colorCounts[monBased, default: 0] += job.totalSheets
            }
        }

        var out: [DayOfWeekPoint] = []
        for (idx, lbl) in labels {
            if colorFilter == .all || colorFilter == .blackAndWhite {
                out.append(DayOfWeekPoint(id: "\(idx)-bw", weekdayIndex: idx, dayLabel: lbl, colorCategory: .blackAndWhite, pages: bwCounts[idx] ?? 0))
            }
            if colorFilter == .all || colorFilter == .color {
                out.append(DayOfWeekPoint(id: "\(idx)-cl", weekdayIndex: idx, dayLabel: lbl, colorCategory: .color, pages: colorCounts[idx] ?? 0))
            }
        }
        return out
    }

    private static func buildBreakdown(items: [String]) -> [BreakdownItem] {
        guard !items.isEmpty else { return [] }
        var counts: [String: Int] = [:]
        for item in items { counts[item, default: 0] += 1 }
        let total = Double(items.count)
        return counts
            .map { BreakdownItem(label: $0.key, count: $0.value, share: Double($0.value) / total) }
            .sorted { $0.count != $1.count ? $0.count > $1.count : $0.label < $1.label }
    }
}
