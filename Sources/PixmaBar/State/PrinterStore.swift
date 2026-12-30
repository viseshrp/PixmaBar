import Foundation
import SwiftUI
import AppKit
import PixmaCore

public enum StudioTab: String, CaseIterable, Identifiable {
    case overview = "Overview"
    case print = "Print"
    case scan = "Scan"
    case usage = "Usage"
    case maintenance = "Maintenance"
    case advanced = "Inspector"

    public var id: String { rawValue }
    public var iconName: String {
        switch self {
        case .overview: return "printer.filled.and.paper"
        case .print: return "doc.text.image"
        case .scan: return "scanner"
        case .usage: return "chart.xyaxis.line"
        case .maintenance: return "wrench.adjustable.fill"
        case .advanced: return "waveform.path.ecg.rectangle"
        }
    }
}

public enum MenuBarDisplayStyle: String, CaseIterable, Identifiable {
    case barsOnly = "Bars Only"
    case barsAndPercent = "Bars + Black %"
    case iconOnly = "Icon Only"

    public var id: String { rawValue }
}

public enum DiagnosticSeverity: Int, Comparable, Sendable {
    case ok = 0
    case info = 1
    case warning = 2
    case critical = 3

    public static func < (lhs: DiagnosticSeverity, rhs: DiagnosticSeverity) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

public enum MaintenanceSectionAnchor: String, Sendable {
    case wifi
    case quietPower
    case maintenanceActions
    case customSettings
    case airPrint
    case dnsProxy
    case security
    case firmwareCloud

    public var requiresAdvanced: Bool {
        switch self {
        case .wifi, .quietPower, .maintenanceActions, .customSettings: return false
        case .airPrint, .dnsProxy, .security, .firmwareCloud: return true
        }
    }
}

public enum DiagnosticAction: Sendable {
    case openPrintMonochrome
    case toggleBlackAndWhiteOnlyMode
    case openMaintenance(MaintenanceSectionAnchor)
    case openScan
    case openInspectorTraffic
    case openLocalNetworkSettings
    case checkFirmwareAndClearNotice
    case recoverError
    case rescanNetwork
    case cancelActiveJob(Int)
}

public struct PrinterDiagnostic: Identifiable, Sendable {
    public let id: String
    public let severity: DiagnosticSeverity
    public let iconName: String
    public let title: String
    public let code: String?
    public let explanation: String
    public let primaryActionTitle: String?
    public let primaryAction: DiagnosticAction?
    public let secondaryActionTitle: String?
    public let secondaryAction: DiagnosticAction?

    public init(
        id: String,
        severity: DiagnosticSeverity,
        iconName: String,
        title: String,
        code: String? = nil,
        explanation: String,
        primaryActionTitle: String? = nil,
        primaryAction: DiagnosticAction? = nil,
        secondaryActionTitle: String? = nil,
        secondaryAction: DiagnosticAction? = nil
    ) {
        self.id = id
        self.severity = severity
        self.iconName = iconName
        self.title = title
        self.code = code
        self.explanation = explanation
        self.primaryActionTitle = primaryActionTitle
        self.primaryAction = primaryAction
        self.secondaryActionTitle = secondaryActionTitle
        self.secondaryAction = secondaryAction
    }
}

@MainActor
@Observable
public final class PrinterStore {
    // MARK: - Discovery & Selection
    public var discoveredPrinters: [DiscoveredPrinter] = []
    public var selectedPrinter: DiscoveredPrinter?
    public var manualHostInput: String {
        didSet { UserDefaults.standard.set(manualHostInput, forKey: "pixmabar.manualHost") }
    }

    // MARK: - Live Telemetry & Hardware Push Streaming
    public var telemetry: PrinterTelemetry = PrinterTelemetry()
    public var printerIconImage: NSImage?
    public var isRefreshing: Bool = false
    public var lastErrorMessage: String?
    public var localNetworkBlocked: Bool = false
    public var isPushSubscribed: Bool = false {
        didSet {
            if isPushSubscribed != oldValue {
                rescheduleSyncLoopsIfNeeded()
            }
        }
    }
    public var pushEventCount: Int = 0
    public var lastPushEvent: WSDPushEvent?
    public var recentPushEvents: [WSDPushEvent] = []
    public var lastLivePulseAt: Date?
    public var cupsQueueInfo: CUPSQueueInfo?
    public var protocolLogs: [ProtocolLogEntry] = []

    // MARK: - Power, Visibility & Adaptive Battery Saver State
    public var isPopoverVisible: Bool = false {
        didSet {
            if isPopoverVisible != oldValue {
                handleVisibilityOrPowerChange(triggerImmediateRefresh: isPopoverVisible)
            }
        }
    }
    public var isStudioWindowVisible: Bool = false {
        didSet {
            if isStudioWindowVisible != oldValue {
                updateProtocolLogSubscription()
                handleVisibilityOrPowerChange(triggerImmediateRefresh: isStudioWindowVisible)
            }
        }
    }
    public var isOnBattery: Bool = false
    public var isLowPowerMode: Bool = false
    public var isSystemSleeping: Bool = false
    public var smartBatterySaverEnabled: Bool {
        didSet {
            UserDefaults.standard.set(smartBatterySaverEnabled, forKey: "pixmabar.smartBatterySaver")
            rescheduleSyncLoopsIfNeeded()
        }
    }

    public var isUIVisible: Bool {
        isStudioWindowVisible || isPopoverVisible
    }

    public var isActiveJobInFlight: Bool {
        telemetry.operationalState == .processing
            || !telemetry.activeJobs.isEmpty
            || isScanning
            || timedScanState.phase == .scanning
            || timedScanState.phase == .countingDown
            || isSubmittingPrint
            || activeMaintenanceAction != nil
    }

    public var effectiveSyncSchedule: EffectiveSyncSchedule {
        AdaptiveSyncPolicy.compute(for: SyncPowerState(
            onBattery: isOnBattery,
            isLowPowerMode: isLowPowerMode,
            isSystemSleeping: isSystemSleeping,
            isUIVisible: isUIVisible,
            isActiveJobInFlight: isActiveJobInFlight,
            isPushSubscribed: isPushSubscribed,
            smartBatterySaverEnabled: smartBatterySaverEnabled,
            userPollingIntervalSeconds: pollingIntervalSeconds
        ))
    }

    // MARK: - App Preferences & Advanced Mode Toggle (Hidden by Default!)
    public var showAdvancedFeatures: Bool {
        didSet {
            UserDefaults.standard.set(showAdvancedFeatures, forKey: "pixmabar.showAdvanced")
            if !showAdvancedFeatures && selectedTab == .advanced {
                selectedTab = .overview
            }
            updateProtocolLogSubscription()
        }
    }
    public var pollingIntervalSeconds: Int {
        didSet {
            UserDefaults.standard.set(pollingIntervalSeconds, forKey: "pixmabar.pollingInterval")
            rescheduleSyncLoopsIfNeeded()
        }
    }
    public var menuBarStyle: MenuBarDisplayStyle {
        didSet {
            UserDefaults.standard.set(menuBarStyle.rawValue, forKey: "pixmabar.menuBarStyle")
            onMenuBarNeedsRedraw?()
        }
    }
    /// Locks printing in PixmaBar + macOS CUPS (`⌘P`) to PG-245 Black-only monochrome,
    /// prevents Photo Paper / Borderless triggers, and suppresses empty CL-246 Color warnings.
    public var blackAndWhiteOnlyMode: Bool {
        didSet {
            UserDefaults.standard.set(blackAndWhiteOnlyMode, forKey: "pixmabar.bwOnlyMode")
            applyBlackAndWhiteConstraints()
            syncCUPSColorMode(monochrome: blackAndWhiteOnlyMode)
            onMenuBarNeedsRedraw?()
        }
    }
    public var cupsMonochromeSynced: Bool = false
    public var cupsColorSyncNote: String?

    // MARK: - Navigation & Deep-Link Highlighting
    public var selectedTab: StudioTab = .overview {
        didSet {
            updateProtocolLogSubscription()
            if selectedTab == .maintenance {
                Task { await self.refreshLiveMaintenancePulse(fullIfMissing: true) }
            } else if selectedTab == .usage {
                Task { await self.syncCUPSJobHistory() }
            } else if selectedTab == .advanced && showAdvancedFeatures {
                Task { await self.refreshAll(includeExtended: true) }
            }
        }
    }
    public var highlightedMaintenanceSection: MaintenanceSectionAnchor?
    private var highlightClearTask: Task<Void, Never>?

    // MARK: - Usage Statistics & Persistent History
    public var usageDatabase: UsageHistoryDatabase = UsageHistoryDatabase() {
        didSet {
            usageRevision &+= 1
        }
    }
    public var isSyncingUsageHistory: Bool = false
    private let usageStore = UsageHistoryStore()
    @ObservationIgnored private var usageRevision: Int = 0
    @ObservationIgnored private var analyticsCacheKey: UsageAnalyticsCacheKey?
    @ObservationIgnored private var analyticsCacheSnapshot: UsageAnalyticsSnapshot?

    private struct UsageAnalyticsCacheKey: Equatable {
        let usageRevision: Int
        let range: UsageTimeRange
        let colorFilter: UsageColorFilter
        let blackPercent: Int?
        let colorPercent: Int?
        let wifiPercent: Int?
    }

    // MARK: - Print Studio State
    public var printSource: PrintDocumentSource?
    public var printSettings: PrintJobSettings = PrintJobSettings()
    public var printPreviewPageIndex: Int = 0
    public var printPreviewSequenceIndex: Int = 0
    public var printTotalPages: Int = 0
    public var printPreviewImage: NSImage?
    public var isRenderingPreview: Bool = false
    public var isPreflightingPrint: Bool = false
    public var preflightResult: PrintPreflightResult?
    public var showPrintConfirmSheet: Bool = false
    public var isSubmittingPrint: Bool = false {
        didSet { if isSubmittingPrint != oldValue { rescheduleSyncLoopsIfNeeded() } }
    }
    public var printStatusBanner: String?
    public var lastSubmittedJobID: Int?

    public var resolvedPrintPagesResult: Result<ResolvedPrintPages, PrintPageSelectionError> {
        guard printSource != nil else {
            return .success(ResolvedPrintPages(oneBasedPages: []))
        }
        let total = max(1, printTotalPages)
        do {
            return .success(try effectivePrintSettings.resolvedPages(totalPages: total))
        } catch let error as PrintPageSelectionError {
            return .failure(error)
        } catch {
            return .failure(.invalidSyntax(effectivePrintSettings.customPageRange))
        }
    }

    public var selectedPrintPages: [Int] {
        guard printSource != nil, case .success(let resolved) = resolvedPrintPagesResult else { return [] }
        return resolved.oneBasedPages
    }

    public var selectedPrintOrderPages: [Int] {
        guard printSource != nil, case .success(let resolved) = resolvedPrintPagesResult else { return [] }
        return resolved.printOrderPages(reverse: effectivePrintSettings.reversePageOrder)
    }

    public var printSelectionError: PrintPageSelectionError? {
        guard printSource != nil, case .failure(let err) = resolvedPrintPagesResult else { return nil }
        return err
    }

    public var printSelectionErrorMessage: String? {
        printSelectionError?.localizedDescription
    }

    // MARK: - Scan Studio State
    public var scanSettings: ScanJobSettings = ScanJobSettings()
    public var scannedPages: [ScannedPage] = []
    public var selectedScannedPageID: UUID?
    public var isScanning: Bool = false {
        didSet { if isScanning != oldValue { rescheduleSyncLoopsIfNeeded() } }
    }
    public var activeScanJobID: Int?
    public var scanProgressMessage: String?
    public var scanProgressIsError: Bool = false
    public var scanValidationResult: WSDScanTicketValidation?
    public var timedScanConfig: TimedScanSeriesConfig {
        didSet {
            if let data = try? JSONEncoder().encode(timedScanConfig) {
                UserDefaults.standard.set(data, forKey: "pixmabar.timedScanConfig")
            }
            handleTimedScanConfigChanged()
        }
    }
    public var timedScanState: TimedScanSeriesState = TimedScanSeriesState() {
        didSet {
            if timedScanState.phase != oldValue.phase {
                rescheduleSyncLoopsIfNeeded()
            }
        }
    }

    // MARK: - Google Drive Direct Save State
    public var googleDriveClientConfigured: Bool = false
    public var googleDriveClientIDPreview: String?
    public var googleDriveSignedIn: Bool = false
    public var googleDriveHasFullDriveScope: Bool = false
    public var googleDriveHasLegacyKeychainItems: Bool = false
    public var googleDriveAccountEmail: String?
    public var googleDriveFolders: [GoogleDriveFolder] = [.myDriveRoot]
    public var selectedGoogleDriveFolderID: String {
        didSet { UserDefaults.standard.set(selectedGoogleDriveFolderID, forKey: "pixmabar.gdriveFolderID") }
    }
    public var selectedGoogleDriveFolderName: String {
        didSet { UserDefaults.standard.set(selectedGoogleDriveFolderName, forKey: "pixmabar.gdriveFolderName") }
    }
    public var isAuthenticatingGoogleDrive: Bool = false
    public var isLoadingGoogleDriveFolders: Bool = false
    public var isUploadingToGoogleDrive: Bool = false
    public var googleDriveStatusMessage: String?
    public var googleDriveStatusIsError: Bool = false
    public var lastGoogleDriveUploadLink: URL?

    // MARK: - Remote UI (Admin & Maintenance) State
    public var ruiSnapshot: RUISnapshot?
    public var ruiAuthenticated: Bool = true
    public var ruiNeedsCustomPassword: Bool = false
    public var ruiAuthError: String?
    public var isLoadingRUI: Bool = false
    public var isSavingRUI: Bool = false
    public var ruiStatusBanner: String?
    public var pendingMaintenanceAction: RUIMaintenanceAction?
    public var activeMaintenanceAction: RUIMaintenanceAction? {
        didSet { if activeMaintenanceAction != oldValue { rescheduleSyncLoopsIfNeeded() } }
    }
    private var ruiPassword: String = "canon"

    // MARK: - Callbacks
    public var onMenuBarNeedsRedraw: (() -> Void)?
    public var onOpenStudioWindow: ((StudioTab?) -> Void)?
    public var onOpenSettingsWindow: (() -> Void)?

    // MARK: - Private Services
    private let discovery = BonjourDiscovery()
    private let powerMonitor = SystemPowerMonitor()
    private let ipp = IPPClient()
    private let bjnp = BJNPClient()
    private let wsd = WSDClient()
    private let wsdEvents = WSDEventSubscriber()
    private let privet = PrivetClient()
    private let rui = RemoteUIClient()
    private let googleDrive = GoogleDriveClient()
    @ObservationIgnored private var pollTask: Task<Void, Never>?
    @ObservationIgnored private var fastPulseTask: Task<Void, Never>?
    @ObservationIgnored private var maintenanceLiveTask: Task<Void, Never>?
    @ObservationIgnored private var maintenancePollTask: Task<Void, Never>?
    @ObservationIgnored private var pushDebounceTask: Task<Void, Never>?
    @ObservationIgnored private var discoveryAutoStopTask: Task<Void, Never>?
    @ObservationIgnored private var wakeResumeTask: Task<Void, Never>?
    @ObservationIgnored private var activeSchedule: EffectiveSyncSchedule?
    @ObservationIgnored private var isRefreshInFlight: Bool = false
    @ObservationIgnored private var lastRefreshCompletedAt: Date = .distantPast
    @ObservationIgnored private var consecutiveOfflineCount: Int = 0
    @ObservationIgnored private var subscribedPrinterKey: String?
    @ObservationIgnored private var isStartingPush: Bool = false
    @ObservationIgnored private var logSubscriptionID: UUID?
    @ObservationIgnored private var hasFetchedIconForHost: String?
    @ObservationIgnored private var printPreviewTask: Task<Void, Never>?
    @ObservationIgnored private var currentPreviewMaxHeight: Int = 2400
    @ObservationIgnored private var lastRenderedPreviewKey: PrintPreviewRenderKey?
    @ObservationIgnored private var timedScanTask: Task<Void, Never>?
    @ObservationIgnored private var timedScanActivity: NSObjectProtocol?

    private struct PrintPreviewRenderKey: Equatable {
        let sourceName: String
        let pageIndex: Int
        let mediaSize: MediaSizePreset
        let effectiveBorderless: Bool
        let mediaType: PrintMediaType
        let colorMode: PrintColorMode
        let quality: PrintQuality
        let scaling: PrintScalingMode
        let maxPixelHeight: Int
    }

    public init() {
        self.showAdvancedFeatures = UserDefaults.standard.bool(forKey: "pixmabar.showAdvanced")
        if UserDefaults.standard.object(forKey: "pixmabar.pollingInterval") != nil {
            self.pollingIntervalSeconds = UserDefaults.standard.integer(forKey: "pixmabar.pollingInterval")
        } else {
            self.pollingIntervalSeconds = 10
        }
        self.smartBatterySaverEnabled = UserDefaults.standard.object(forKey: "pixmabar.smartBatterySaver") as? Bool ?? true
        let initialPower = SystemPowerMonitor.currentReading()
        self.isOnBattery = initialPower.onBattery
        self.isLowPowerMode = initialPower.isLowPowerMode
        self.manualHostInput = UserDefaults.standard.string(forKey: "pixmabar.manualHost") ?? ""
        let styleRaw = UserDefaults.standard.string(forKey: "pixmabar.menuBarStyle") ?? MenuBarDisplayStyle.barsOnly.rawValue
        self.menuBarStyle = MenuBarDisplayStyle(rawValue: styleRaw) ?? .barsOnly
        self.blackAndWhiteOnlyMode = UserDefaults.standard.bool(forKey: "pixmabar.bwOnlyMode")
        self.selectedGoogleDriveFolderID = UserDefaults.standard.string(forKey: "pixmabar.gdriveFolderID") ?? GoogleDriveFolder.myDriveRoot.id
        self.selectedGoogleDriveFolderName = UserDefaults.standard.string(forKey: "pixmabar.gdriveFolderName") ?? GoogleDriveFolder.myDriveRoot.name
        if let savedTimedData = UserDefaults.standard.data(forKey: "pixmabar.timedScanConfig"),
           let decoded = try? JSONDecoder().decode(TimedScanSeriesConfig.self, from: savedTimedData) {
            self.timedScanConfig = decoded
        } else {
            self.timedScanConfig = TimedScanSeriesConfig()
        }
        self.usageDatabase = usageStore.snapshot()

        reloadGoogleDriveKeychainState()
        applyBlackAndWhiteConstraints()
        startPowerMonitoring()
        rescheduleSyncLoopsIfNeeded()
        refreshCUPSColorState(applyIfBWOnly: blackAndWhiteOnlyMode)
        Task { await self.syncCUPSJobHistory() }
    }

    // MARK: - Power, Visibility & Sleep Lifecycle

    private func startPowerMonitoring() {
        powerMonitor.start { [weak self] reading in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let changed = (self.isOnBattery != reading.onBattery || self.isLowPowerMode != reading.isLowPowerMode)
                if changed {
                    self.isOnBattery = reading.onBattery
                    self.isLowPowerMode = reading.isLowPowerMode
                    self.rescheduleSyncLoopsIfNeeded()
                }
            }
        }
    }

    public func setSystemSleeping(_ sleeping: Bool) {
        guard isSystemSleeping != sleeping else { return }
        isSystemSleeping = sleeping
        wakeResumeTask?.cancel()
        if sleeping {
            if timedScanState.phase == .countingDown {
                pauseTimedScanSeries()
            }
            pollTask?.cancel()
            fastPulseTask?.cancel()
            maintenanceLiveTask?.cancel()
            pushDebounceTask?.cancel()
            discoveryAutoStopTask?.cancel()
            discovery.stop()
            activeSchedule = effectiveSyncSchedule
        } else {
            rescheduleSyncLoopsIfNeeded()
            wakeResumeTask = Task { [weak self] in
                // Give Wi-Fi 1.5s to reassociate after Mac wake before probing printer
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                guard !Task.isCancelled, let self, !self.isSystemSleeping else { return }
                if let p = self.selectedPrinter, p.hasValidNetworkAddress {
                    self.subscribedPrinterKey = nil
                    self.ensurePushSubscribed(for: p)
                }
                await self.refreshAll(includeExtended: false)
            }
        }
    }

    private func handleVisibilityOrPowerChange(triggerImmediateRefresh: Bool) {
        rescheduleSyncLoopsIfNeeded()
        guard triggerImmediateRefresh, !isSystemSleeping else { return }
        if Date().timeIntervalSince(lastRefreshCompletedAt) > 2.5 {
            Task { [weak self] in
                await self?.refreshAll(includeExtended: false)
            }
        }
    }

    // MARK: - Usage Statistics Recording & Analytics

    private var currentPrinterKey: String {
        selectedPrinter?.uuid.isEmpty == false
            ? selectedPrinter!.uuid
            : (selectedPrinter?.preferredAddress ?? "canon-mx490")
    }

    public func usageAnalytics(
        range: UsageTimeRange,
        colorFilter: UsageColorFilter
    ) -> UsageAnalyticsSnapshot {
        // Touch usageDatabase so SwiftUI Observation tracks database mutations cleanly
        let db = usageDatabase
        let liveBlack = telemetry.blackCartridge?.levelPercent
        let liveColor = telemetry.colorCartridge?.levelPercent
        let liveWiFi = ruiSnapshot?.lan.signalStrength

        let key = UsageAnalyticsCacheKey(
            usageRevision: usageRevision,
            range: range,
            colorFilter: colorFilter,
            blackPercent: liveBlack,
            colorPercent: liveColor,
            wifiPercent: liveWiFi
        )
        if let cached = analyticsCacheSnapshot, analyticsCacheKey == key {
            return cached
        }
        let computed = UsageAnalyticsEngine.compute(
            database: db,
            range: range,
            colorFilter: colorFilter,
            liveBlackPercent: liveBlack,
            liveColorPercent: liveColor,
            liveWiFiPercent: liveWiFi
        )
        analyticsCacheKey = key
        analyticsCacheSnapshot = computed
        return computed
    }

    public func recordCurrentTelemetrySample(force: Bool = false) {
        guard telemetry.operationalState != .offline,
              let bk = telemetry.blackCartridge,
              let cl = telemetry.colorCartridge else { return }
        let changed = usageStore.recordInkSample(
            printerKey: currentPrinterKey,
            blackPercent: bk.levelPercent,
            colorPercent: cl.levelPercent,
            blackHealth: bk.effectiveHealth.rawValue,
            colorHealth: cl.effectiveHealth.rawValue,
            blackModel: bk.modelPartNumber ?? "PG-245",
            colorModel: cl.modelPartNumber ?? "CL-246",
            wifiSignalPercent: ruiSnapshot?.lan.signalStrength,
            uptimeSeconds: telemetry.uptimeSeconds,
            bwOnlyMode: blackAndWhiteOnlyMode,
            force: force
        )
        if changed {
            usageDatabase = usageStore.snapshot()
        }
    }

    private func recordIPPCompletedJobs(_ jobs: [PrintJobRecord]) {
        guard !jobs.isEmpty else { return }
        let now = Date()
        let key = currentPrinterKey
        let mapped: [UsageJobRecord] = jobs.compactMap { j in
            guard !j.isActive else { return nil }
            let ago = TimeInterval(j.completedAgoSeconds ?? 0)
            let completedAt = now.addingTimeInterval(-ago)
            let dur: TimeInterval
            if let c = j.timeAtCreation, let d = j.timeAtCompleted, d >= c {
                dur = TimeInterval(d - c)
            } else {
                dur = 0
            }
            let startedAt = completedAt.addingTimeInterval(-dur)
            let bucketDay = Int(completedAt.timeIntervalSince1970 / 3600)
            return UsageJobRecord(
                id: "ipp:\(key):\(j.id):\(bucketDay)",
                jobID: j.id,
                printerKey: key,
                name: j.name.isEmpty ? "Print Job #\(j.id)" : j.name,
                appName: nil,
                userName: j.userName,
                startedAt: startedAt,
                completedAt: completedAt,
                pages: max(1, max(j.impressionsCompleted, j.impressions)),
                copies: 1,
                colorCategory: UsageColorCategory.classify(colorMode: j.colorMode),
                mediaSize: "Letter",
                payloadKB: 0,
                source: .printerIPP,
                state: j.stateDisplayName
            )
        }
        if usageStore.upsertJobs(mapped) {
            usageDatabase = usageStore.snapshot()
        }
    }

    public func syncCUPSJobHistory() async {
        guard !isSyncingUsageHistory else { return }
        isSyncingUsageHistory = true
        defer { isSyncingUsageHistory = false }

        let key = currentPrinterKey
        let queue = await Task.detached(priority: .utility) {
            CUPSBridge.inspectCanonQueue()
        }.value
        if let queue {
            cupsQueueInfo = queue
            let fetched = await CUPSBridge.fetchCompletedJobs(queueName: queue.queueName, printerKey: key)
            if usageStore.upsertJobs(fetched) {
                usageDatabase = usageStore.snapshot()
            }
        }
    }

    public func exportUsageCSVString() -> String {
        usageStore.exportCSV()
    }

    public func exportUsageJSONData() throws -> Data {
        try usageStore.exportJSON()
    }

    public func clearUsageHistory() {
        usageStore.clearAll()
        usageDatabase = usageStore.snapshot()
        recordCurrentTelemetrySample(force: true)
    }

    /// Ensures Print Studio settings respect Black & White Only constraints (no color, no photo paper, no borderless).
    public func applyBlackAndWhiteConstraints() {
        guard blackAndWhiteOnlyMode else { return }
        if printSettings.colorMode != .monochrome {
            printSettings.colorMode = .monochrome
        }
        if printSettings.borderless {
            printSettings.borderless = false
        }
        if printSettings.mediaType == .photographic {
            printSettings.mediaType = .plain
        }
        updatePrintPreview()
    }

    /// Print settings strictly sanitized by `blackAndWhiteOnlyMode` before rasterization or IPP submission.
    public var effectivePrintSettings: PrintJobSettings {
        var s = printSettings
        if blackAndWhiteOnlyMode {
            s.colorMode = .monochrome
            s.borderless = false
            if s.mediaType == .photographic {
                s.mediaType = .plain
            }
        }
        return s
    }

    public func syncCUPSColorMode(monochrome: Bool) {
        Task.detached(priority: .utility) {
            let queue = CUPSBridge.inspectCanonQueue()
            let qName = queue?.queueName ?? "Canon_MX490_series"
            let res = CUPSBridge.setDefaultColorMode(queueName: qName, monochrome: monochrome)
            let isMono = CUPSBridge.isDefaultMonochrome(queueName: qName)
            await MainActor.run { [weak self] in
                guard let self else { return }
                if let queue { self.cupsQueueInfo = queue }
                self.cupsMonochromeSynced = isMono
                self.cupsColorSyncNote = res.message
            }
        }
    }

    private func refreshCUPSColorState(applyIfBWOnly: Bool) {
        Task.detached(priority: .utility) {
            let queue = CUPSBridge.inspectCanonQueue()
            let qName = queue?.queueName ?? "Canon_MX490_series"
            var isMono = CUPSBridge.isDefaultMonochrome(queueName: qName)
            var note: String?
            if applyIfBWOnly && !isMono && queue != nil {
                let res = CUPSBridge.setDefaultColorMode(queueName: qName, monochrome: true)
                isMono = CUPSBridge.isDefaultMonochrome(queueName: qName)
                note = res.message
            }
            let finalMono = isMono
            let finalNote = note
            await MainActor.run { [weak self] in
                guard let self else { return }
                if let queue { self.cupsQueueInfo = queue }
                self.cupsMonochromeSynced = finalMono
                if let finalNote { self.cupsColorSyncNote = finalNote }
            }
        }
    }

    /// True when the printer needs real attention — suppresses color-only ink warnings when `blackAndWhiteOnlyMode` is active
    /// while still alerting immediately for Black ink low, cover open, paper jam, paper empty (`1003`), active support codes, or stopped errors.
    public var hasEffectiveAttentionWarning: Bool {
        guard telemetry.operationalState != .offline else { return false }
        if !blackAndWhiteOnlyMode {
            return telemetry.hasAttentionWarning
        }
        if telemetry.operationalState == .stopped { return true }
        if telemetry.bjnpStatus?.isCoverOpen == true { return true }
        if let code = telemetry.bjnpStatus?.activeSupportCode, !CanonSupportCodeInfo.isInkWarningCode(code) {
            return true
        }
        if let bk = telemetry.blackCartridge, bk.isLow { return true }
        let reasonsLower = telemetry.stateReasons.map { $0.lowercased() }
        if reasonsLower.contains(where: { r in
            r != "none"
                && !r.contains("marker-supply-low")
                && !r.contains("marker-supply-empty")
                && (r.contains("warning") || r.contains("error") || r.contains("jam") || r.contains("cover") || r.contains("media-empty") || r.contains("media-needed"))
        }) {
            return true
        }
        if let dws = telemetry.bjnpStatus?.warningCode?.trimmingCharacters(in: .whitespacesAndNewlines),
           !dws.isEmpty, !CanonSupportCodeInfo.isInkWarningCode(dws) {
            return true
        }
        return false
    }

    /// Only mirrors `ProtocolLogStore` onto `@MainActor` while the Protocol Inspector tab is actively visible.
    /// When closed, network calls remain zero-cost on the main thread with zero `@Observable` invalidations.
    private func updateProtocolLogSubscription() {
        let shouldObserve = isStudioWindowVisible && showAdvancedFeatures && selectedTab == .advanced
        if shouldObserve {
            guard logSubscriptionID == nil else { return }
            Task { [weak self] in
                let id = await ProtocolLogStore.shared.subscribe { [weak self] entries in
                    Task { @MainActor [weak self] in
                        guard let self, self.logSubscriptionID != nil else { return }
                        self.protocolLogs = entries
                    }
                }
                await MainActor.run { [weak self] in
                    guard let self else { return }
                    if self.isStudioWindowVisible && self.showAdvancedFeatures && self.selectedTab == .advanced {
                        self.logSubscriptionID = id
                    } else {
                        Task { await ProtocolLogStore.shared.unsubscribe(id) }
                    }
                }
            }
        } else if let existingID = logSubscriptionID {
            logSubscriptionID = nil
            Task { await ProtocolLogStore.shared.unsubscribe(existingID) }
        }
    }

    public func openLocalNetworkPrivacySettings() {
        // macOS Sequoia/Tahoe modern Privacy & Security extension URL
        if let url = URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_LocalNetwork") {
            NSWorkspace.shared.open(url)
        }
    }

    private func saveLastKnownPrinter(_ printer: DiscoveredPrinter) {
        if let data = try? JSONEncoder().encode(printer) {
            UserDefaults.standard.set(data, forKey: "pixmabar.lastPrinter")
        }
    }

    private func loadLastKnownPrinter() -> DiscoveredPrinter? {
        guard let data = UserDefaults.standard.data(forKey: "pixmabar.lastPrinter"),
              let p = try? JSONDecoder().decode(DiscoveredPrinter.self, from: data),
              p.hasValidNetworkAddress else {
            return nil
        }
        return p
    }

    public func startDiscovery() {
        discovery.start(
            onPolicyDenied: { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.localNetworkBlocked = true
                    self.lastErrorMessage = "macOS Local Network permission is disabled for PixmaBar. Enable PixmaBar in System Settings → Privacy & Security → Local Network."
                }
            },
            onChange: { [weak self] printers in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.localNetworkBlocked = false
                    self.discoveredPrinters = printers
                    if self.selectedPrinter == nil, let first = printers.first {
                        self.selectedPrinter = first
                        self.saveLastKnownPrinter(first)
                        Task { await self.refreshAll(includeExtended: true) }
                    } else if let current = self.selectedPrinter,
                              let updated = printers.first(where: { $0.id == current.id || $0.name == current.name || ($0.ipv4 != nil && $0.ipv4 == current.ipv4) }) {
                        let gainedNewIP = (current.ipv4 == nil && updated.ipv4 != nil)
                        let ipChanged = (updated.preferredAddress != current.preferredAddress)
                        var merged = updated
                        merged.wsdMetadataURL = ipChanged ? updated.wsdMetadataURL : (updated.wsdMetadataURL ?? current.wsdMetadataURL)
                        merged.wsdPrintURL = ipChanged ? updated.wsdPrintURL : (updated.wsdPrintURL ?? current.wsdPrintURL)
                        merged.wsdScanURL = ipChanged ? updated.wsdScanURL : (updated.wsdScanURL ?? current.wsdScanURL)
                        merged.wsdFaxURL = ipChanged ? updated.wsdFaxURL : (updated.wsdFaxURL ?? current.wsdFaxURL)
                        self.selectedPrinter = merged
                        self.saveLastKnownPrinter(merged)
                        if ipChanged {
                            self.subscribedPrinterKey = nil
                            self.hasFetchedIconForHost = nil
                        }
                        if gainedNewIP || ipChanged || self.telemetry.operationalState == .offline || self.telemetry.operationalState == .unknown {
                            Task { await self.refreshAll(includeExtended: true) }
                        }
                    } else if let current = self.selectedPrinter,
                              self.telemetry.operationalState == .offline,
                              let live = printers.first(where: { $0.preferredAddress != current.preferredAddress }) {
                        // Current printer (e.g. stale manual IP after DHCP lease change) is offline,
                        // while Bonjour found a live Canon printer on the LAN — auto-recover to it!
                        self.adoptDiscoveredPrinter(live, clearStaleManualHost: true)
                        Task { await self.refreshAll(includeExtended: true) }
                    }
                }
            }
        )

        // Automatically stop the 6 continuous Bonjour NWBrowsers after an 8s discovery settle window
        // once a reachable printer is found, avoiding constant mDNS wakeups in background idle.
        scheduleDiscoveryAutoStop(afterSeconds: 8.0)

        // Seed immediately from manual host override, persisted last printer, or ARP Canon OUI fallback
        if !manualHostInput.trimmingCharacters(in: .whitespaces).isEmpty {
            connectManualHost(manualHostInput)
        } else if let saved = loadLastKnownPrinter() {
            selectedPrinter = saved
            Task { await refreshAll(includeExtended: true) }
        } else {
            Task {
                // Give Bonjour 1.2s first; if Mesh Wi-Fi drops mDNS, discover via local ARP Canon OUI + CUPS!
                try? await Task.sleep(nanoseconds: 1_200_000_000)
                guard self.selectedPrinter == nil else { return }
                let fallback = await Task.detached { BonjourDiscovery.discoverFromARPAndCUPS() }.value
                if let first = fallback.first {
                    if self.discoveredPrinters.isEmpty {
                        self.discoveredPrinters = fallback
                    }
                    self.selectedPrinter = first
                    await self.refreshAll(includeExtended: true)
                }
            }
        }
    }

    /// Stops continuous Bonjour `NWBrowser` listeners once a valid printer is resolved so mDNS traffic
    /// from unrelated LAN devices doesn't wake PixmaBar while idle.
    private func scheduleDiscoveryAutoStop(afterSeconds seconds: Double) {
        discoveryAutoStopTask?.cancel()
        discoveryAutoStopTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            guard !Task.isCancelled, let self else { return }
            if let p = self.selectedPrinter, p.hasValidNetworkAddress, !self.localNetworkBlocked {
                self.discovery.stop()
            }
        }
    }

    private func adoptDiscoveredPrinter(_ printer: DiscoveredPrinter, clearStaleManualHost: Bool) {
        let hostChanged = selectedPrinter?.preferredAddress != printer.preferredAddress
        selectedPrinter = printer
        saveLastKnownPrinter(printer)
        if clearStaleManualHost {
            let trimmed = manualHostInput.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty && trimmed != printer.preferredAddress {
                manualHostInput = ""
            }
        }
        if hostChanged {
            subscribedPrinterKey = nil
            hasFetchedIconForHost = nil
        }
    }

    public func rescanNetwork() async {
        lastErrorMessage = nil
        localNetworkBlocked = false
        let found = await BonjourDiscovery.discoverOnce(timeoutSeconds: 2.5)
        if !found.isEmpty {
            discoveredPrinters = found
            if let first = found.first, selectedPrinter == nil || telemetry.operationalState == .offline {
                adoptDiscoveredPrinter(first, clearStaleManualHost: true)
            }
        }
        await refreshAll(includeExtended: true, userInitiated: true)
    }

    public func connectManualHost(_ rawHost: String) {
        let host = rawHost.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !host.isEmpty else { return }
        manualHostInput = host
        localNetworkBlocked = false
        let manual = DiscoveredPrinter(
            name: "Canon MX490 (\(host))",
            model: "Canon MX490 series",
            host: host,
            ipv4: host,
            isManualEntry: true
        )
        selectedPrinter = manual
        saveLastKnownPrinter(manual)
        Task { await refreshAll(includeExtended: true) }
    }

    /// Reconciles both background/foreground sync tasks against `AdaptiveSyncPolicy`.
    /// Only restarts timers when the computed schedule actually changes.
    public func rescheduleSyncLoopsIfNeeded() {
        let next = effectiveSyncSchedule
        guard next != activeSchedule else { return }
        activeSchedule = next
        restartPollingTimer(intervalSeconds: next.fullSyncSeconds)
        startFastLiveHeartbeat(intervalSeconds: next.bjnpHeartbeatSeconds)
    }

    public func restartPollingTimer() {
        activeSchedule = nil
        rescheduleSyncLoopsIfNeeded()
    }

    private func restartPollingTimer(intervalSeconds: Int?) {
        pollTask?.cancel()
        pollTask = nil
        guard let seconds = intervalSeconds, seconds > 0 else { return }
        let interval = UInt64(seconds) * 1_000_000_000
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: interval)
                guard !Task.isCancelled else { break }
                await self?.refreshAll(includeExtended: false, userInitiated: false)
            }
        }
    }

    /// Layer 2: Lightweight stateless UDP BJNP heartbeat paced adaptively by visibility, battery, and Low Power Mode.
    /// Only mutates `@Observable` telemetry or redraws the menu bar when hardware state actually changes.
    private func startFastLiveHeartbeat(intervalSeconds: Int?) {
        fastPulseTask?.cancel()
        fastPulseTask = nil
        guard let seconds = intervalSeconds, seconds > 0 else { return }
        let interval = UInt64(seconds) * 1_000_000_000
        fastPulseTask = Task { [weak self] in
            var tick = 0
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: interval)
                guard !Task.isCancelled, let self else { break }
                guard !self.isSystemSleeping,
                      let printer = self.selectedPrinter,
                      printer.hasValidNetworkAddress,
                      !self.localNetworkBlocked,
                      !self.isScanning,
                      !self.isSubmittingPrint else { continue }

                tick += 1
                if let snap = try? await self.bjnp.getStatus(host: printer.preferredAddress, port: UInt16(printer.bjnpPrintPort)) {
                    let prev = self.telemetry.bjnpStatus
                    let stateChanged = prev == nil
                        || prev?.status != snap.status
                        || prev?.statusDetail != snap.statusDetail
                        || prev?.warningCode != snap.warningCode
                        || prev?.supportCode != snap.supportCode
                        || prev?.operatorCallCode != snap.operatorCallCode
                        || prev?.coverState != snap.coverState
                        || prev?.cartridges.map(\.levelPercent) != snap.cartridges.map(\.levelPercent)

                    var updatedTel = self.telemetry
                    updatedTel.bjnpStatus = snap
                    if !snap.cartridges.isEmpty {
                        var enriched: [InkCartridge] = []
                        for bCart in snap.cartridges {
                            var c = bCart
                            if let match = updatedTel.cartridges.first(where: { $0.slotCode == bCart.slotCode }) {
                                c.hexColors = match.hexColors
                                c.lowThreshold = match.lowThreshold
                            }
                            c.health = c.effectiveHealth
                            enriched.append(c)
                        }
                        updatedTel.cartridges = enriched
                    }
                    let lowerSt = snap.status.lowercased()
                    if snap.activeSupportCode != nil && lowerSt != "idle" {
                        updatedTel.operationalState = .stopped
                    } else if lowerSt == "idle" {
                        updatedTel.operationalState = .idle
                    } else if lowerSt.contains("print") || lowerSt.contains("busy") || lowerSt == "notready" {
                        updatedTel.operationalState = .processing
                    }

                    let wasActiveJob = self.isActiveJobInFlight
                    if updatedTel.hasMeaningfulChange(comparedTo: self.telemetry) {
                        updatedTel.updatedAt = Date()
                        self.telemetry = updatedTel
                        self.onMenuBarNeedsRedraw?()
                    }
                    if self.isUIVisible || stateChanged {
                        self.lastLivePulseAt = Date()
                    }
                    if wasActiveJob != self.isActiveJobInFlight {
                        self.rescheduleSyncLoopsIfNeeded()
                    }

                    if stateChanged {
                        await self.refreshAll(includeExtended: false, userInitiated: false)
                    }
                }

                // Only pulse Remote UI HTTPS when Studio window is ACTUALLY VISIBLE on Maintenance tab!
                if self.isStudioWindowVisible && self.selectedTab == .maintenance && (tick % 3 == 0) && !self.isSavingRUI && !self.isLoadingRUI {
                    await self.refreshLiveMaintenancePulse(fullIfMissing: false)
                }
            }
        }
    }

    /// Layer 1: True hardware HTTP Push via Canon MX490 WS-Eventing (`DeliveryModes/Push`).
    private func ensurePushSubscribed(for printer: DiscoveredPrinter) {
        let key = printer.preferredAddress
        guard !isStartingPush else { return }
        guard subscribedPrinterKey != key || !isPushSubscribed else { return }
        subscribedPrinterKey = key
        isStartingPush = true
        Task { [weak self] in
            guard let self else { return }
            defer { self.isStartingPush = false }
            await self.wsdEvents.start(
                printer: printer,
                onSubscriptionStateChanged: { [weak self] active in
                    Task { @MainActor [weak self] in
                        self?.isPushSubscribed = active
                    }
                },
                onEvent: { [weak self] event in
                    Task { @MainActor [weak self] in
                        self?.handleIncomingPushEvent(event)
                    }
                }
            )
        }
    }

    private func handleIncomingPushEvent(_ event: WSDPushEvent) {
        pushEventCount += 1
        lastPushEvent = event
        lastLivePulseAt = event.receivedAt
        recentPushEvents.insert(event, at: 0)
        if recentPushEvents.count > 50 {
            recentPushEvents.removeLast(recentPushEvents.count - 50)
        }

        // Apply immediate optimistic state update from push payload
        if let st = event.state?.lowercased() {
            if event.source == "Print" {
                var t = telemetry
                if st == "idle" { t.operationalState = .idle }
                else if st == "processing" { t.operationalState = .processing }
                else if st == "stopped" { t.operationalState = .stopped }
                t.updatedAt = event.receivedAt
                telemetry = t
                onMenuBarNeedsRedraw?()
            } else if event.source == "Scan", var sc = telemetry.scannerCapabilities {
                sc.state = event.state ?? sc.state
                telemetry.scannerCapabilities = sc
            }
        }

        // Debounce rapid burst of hardware events (250ms), then sync IPP + RUI status immediately!
        pushDebounceTask?.cancel()
        pushDebounceTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard !Task.isCancelled, let self else { return }
            await self.refreshAll(includeExtended: false)
        }
    }

    public func stopLiveStreams() {
        pollTask?.cancel()
        fastPulseTask?.cancel()
        maintenanceLiveTask?.cancel()
        pushDebounceTask?.cancel()
        discoveryAutoStopTask?.cancel()
        wakeResumeTask?.cancel()
        discovery.stop()
        powerMonitor.stop()
        if let id = logSubscriptionID {
            logSubscriptionID = nil
            Task { await ProtocolLogStore.shared.unsubscribe(id) }
        }
        let sub = wsdEvents
        Task.detached {
            await sub.stop()
        }
    }

    // MARK: - Full Non-Destructive Telemetry Refresh

    public func refreshAll(includeExtended: Bool = false, userInitiated: Bool = false, allowFailover: Bool = true) async {
        guard !isSystemSleeping else { return }
        if isRefreshInFlight && !userInitiated && !includeExtended {
            return
        }

        guard var printer = selectedPrinter, printer.hasValidNetworkAddress else {
            // Fallback discovery check (Bonjour + ARP Canon OUI)
            let found = await BonjourDiscovery.discoverOnce(timeoutSeconds: 2.0)
            if let first = found.first {
                discoveredPrinters = found
                selectedPrinter = first
                await refreshAll(includeExtended: true, userInitiated: userInitiated)
            }
            return
        }

        isRefreshInFlight = true
        let shouldShowRefreshingUI = userInitiated || isUIVisible
        if shouldShowRefreshingUI && !isRefreshing {
            isRefreshing = true
        }
        if userInitiated {
            lastErrorMessage = nil
        }
        defer {
            isRefreshInFlight = false
            lastRefreshCompletedAt = Date()
            if isRefreshing {
                isRefreshing = false
            }
        }

        // Resolve WSD endpoints once if missing
        if printer.wsdScanURL == nil {
            if let resolved = try? await wsd.probeAndResolveEndpoints(host: printer.preferredAddress) {
                printer.wsdMetadataURL = resolved.metadataURL
                printer.wsdPrintURL = resolved.printServiceURL
                printer.wsdScanURL = resolved.scanServiceURL
                printer.wsdFaxURL = resolved.faxServiceURL
                selectedPrinter = printer
                saveLastKnownPrinter(printer)
            }
        }

        // Capture real IPP error (to detect macOS Local Network Privacy denial!) alongside parallel probes
        var ippError: Error?
        let ippResp: IPPResponse?
        do {
            ippResp = try await ipp.getPrinterAttributes(printer: printer, useTLS: printSettings.useIPPS)
        } catch {
            ippError = error
            ippResp = nil
        }

        let shouldQueryScanner = includeExtended
            || userInitiated
            || isPopoverVisible
            || (isStudioWindowVisible && (selectedTab == .scan || selectedTab == .overview || selectedTab == .advanced))

        async let activeJobsTask = try? ipp.getJobs(printer: printer, whichJobs: "not-completed", useTLS: printSettings.useIPPS)
        async let completedJobsTask = try? ipp.getJobs(printer: printer, whichJobs: "completed", useTLS: printSettings.useIPPS)
        async let bjnpTask = try? bjnp.getStatus(host: printer.preferredAddress, port: UInt16(printer.bjnpPrintPort))
        async let scanCapsTask: ScannerCapabilities? = shouldQueryScanner ? (try? await wsd.getScannerElements(printer: printer)) : nil

        let bjnpSnap = await bjnpTask
        let activeJobs = await activeJobsTask ?? []
        let completedJobs = await completedJobsTask ?? []
        let scanCaps = await scanCapsTask

        var merged = ippResp.map { ipp.parsePrinterSnapshot(from: $0) } ?? telemetry
        if ippResp == nil && bjnpSnap == nil {
            merged.operationalState = .offline
            consecutiveOfflineCount += 1
            if let ippError, BonjourDiscovery.isLocalNetworkBlockedError(ippError) {
                localNetworkBlocked = true
                lastErrorMessage = "macOS blocked PixmaBar from reaching \(printer.preferredAddress). Turn on PixmaBar in System Settings → Privacy & Security → Local Network, then click Retry."
            } else {
                let errDetail = ippError?.localizedDescription ?? "No response"
                lastErrorMessage = "Could not reach \(printer.preferredAddress) (\(errDetail))."
            }
        } else {
            consecutiveOfflineCount = 0
            if localNetworkBlocked { localNetworkBlocked = false }
            if lastErrorMessage != nil { lastErrorMessage = nil }
        }

        merged.activeJobs = activeJobs
        merged.completedJobs = completedJobs
        if let scanCaps { merged.scannerCapabilities = scanCaps }

        if let bjnpSnap {
            merged.bjnpStatus = bjnpSnap
            // Enrich IPP cartridges with BJNP physical cartridge part numbers (CL-246 / PG-245) & normalized health!
            if !bjnpSnap.cartridges.isEmpty {
                var enriched: [InkCartridge] = []
                for bCart in bjnpSnap.cartridges {
                    var c = bCart
                    if let ippMatch = merged.cartridges.first(where: { $0.slotCode == bCart.slotCode }) {
                        c.hexColors = ippMatch.hexColors
                        c.lowThreshold = ippMatch.lowThreshold
                    }
                    c.health = c.effectiveHealth
                    enriched.append(c)
                }
                merged.cartridges = enriched
            }
        }

        let isReachable = (ippResp != nil || bjnpSnap != nil)

        // Heavy Extended Inspector probes + CUPS subprocesses ONLY run on explicit Deep Refresh,
        // initial connect, or while the Protocol Inspector tab is visibly open (never on background ticks!).
        let shouldFetchExtended = includeExtended || (isStudioWindowVisible && showAdvancedFeatures && selectedTab == .advanced)
        if isReachable && shouldFetchExtended {
            async let pdcTask = try? wsd.getPrintDeviceCapabilitiesXML(printer: printer)
            async let faxTask = try? wsd.getFaxStatus(printer: printer)
            async let privetTask = try? privet.fetchInfo(printer: printer)
            async let cupsTask = Task.detached(priority: .utility) { CUPSBridge.inspectCanonQueue() }.value

            if let pdc = await pdcTask { merged.wsdPrintCapabilitiesXML = pdc }
            if let fax = await faxTask { merged.wsdFaxState = fax }
            if let pInfo = await privetTask {
                merged.privetInfoJSON = pInfo.rawJSON
                if !pInfo.xPrivetToken.isEmpty {
                    merged.privetCapabilitiesJSON = try? await privet.fetchCapabilitiesJSON(printer: printer, token: pInfo.xPrivetToken)
                }
            }
            if let queue = await cupsTask {
                cupsQueueInfo = queue
            }
        }

        let wasActiveJob = isActiveJobInFlight
        let telemetryChanged = telemetry.operationalState == .unknown || merged.hasMeaningfulChange(comparedTo: telemetry)
        if telemetryChanged {
            merged.updatedAt = Date()
            telemetry = merged
            onMenuBarNeedsRedraw?()
        }
        if isUIVisible || telemetryChanged {
            lastLivePulseAt = Date()
        }
        if wasActiveJob != isActiveJobInFlight {
            rescheduleSyncLoopsIfNeeded()
        }

        guard isReachable else {
            // If current host (e.g. stale manual IP after router DHCP lease change) is unreachable,
            // auto-failover once to any live Bonjour-discovered printer at a different address.
            let failedAddress = printer.preferredAddress
            if allowFailover,
               !localNetworkBlocked,
               let fallback = discoveredPrinters.first(where: { $0.hasValidNetworkAddress && $0.preferredAddress != failedAddress }) {
                adoptDiscoveredPrinter(fallback, clearStaleManualHost: true)
                isRefreshInFlight = false
                await refreshAll(includeExtended: true, userInitiated: userInitiated, allowFailover: false)
            }
            return
        }

        // Once confirmed reachable, stop the 6 background Bonjour browsers cleanly
        discoveryAutoStopTask?.cancel()
        discovery.stop()

        // Persist real-time ink level changes + printer completed jobs into Usage History
        recordCurrentTelemetrySample(force: usageDatabase.inkSamples.isEmpty)
        recordIPPCompletedJobs(merged.completedJobs)
        if includeExtended {
            Task { await self.syncCUPSJobHistory() }
        }

        // Start true hardware WS-Eventing push subscriptions (Print + Scan) once reachable!
        ensurePushSubscribed(for: printer)

        // Fetch real hardware icon once per host
        if hasFetchedIconForHost != printer.preferredAddress {
            if let iconData = try? await privet.fetchPrinterIcon(printer: printer, large: true),
               let img = NSImage(data: iconData) {
                printerIconImage = img
                hasFetchedIconForHost = printer.preferredAddress
            }
        }

        // Only open Remote UI HTTPS TLS connections on first connect/extended refresh,
        // while Maintenance is visibly open, or when hardware state meaningfully changed.
        let shouldSyncRUI = includeExtended
            || (ruiSnapshot == nil && (isUIVisible || userInitiated))
            || (isStudioWindowVisible && selectedTab == .maintenance)
        if !isSavingRUI && shouldSyncRUI {
            if ruiPassword.isEmpty {
                ruiPassword = KeychainStore.loadPassword(account: ruiKeychainAccount(for: printer)) ?? "canon"
            }
            if ruiSnapshot == nil || includeExtended {
                await refreshRemoteUI()
            } else {
                await refreshLiveMaintenanceStatusOnly()
            }
        }
    }

    // MARK: - Remote UI Settings & Maintenance

    private func ruiKeychainAccount(for printer: DiscoveredPrinter) -> String {
        printer.uuid.isEmpty ? printer.preferredAddress : printer.uuid
    }

    public func applyCustomPrinterPassword(_ password: String) async {
        guard let printer = selectedPrinter else { return }
        ruiPassword = password
        _ = KeychainStore.savePassword(password, account: ruiKeychainAccount(for: printer))
        await refreshRemoteUI()
    }

    /// Ultra-lightweight 1-CGI `prninfo_data.cgi` live status sync so Maintenance's status pill never goes stale.
    public func refreshLiveMaintenanceStatusOnly() async {
        guard let printer = selectedPrinter, !isSavingRUI else { return }
        if ruiPassword.isEmpty {
            ruiPassword = KeychainStore.loadPassword(account: ruiKeychainAccount(for: printer)) ?? "canon"
        }
        do {
            let status = try await rui.fetchPrinterStatusOnly(printer: printer, password: ruiPassword)
            if var snap = ruiSnapshot {
                snap.printerStatus = status
                snap.updatedAt = Date()
                ruiSnapshot = snap
            }
            ruiAuthenticated = true
            ruiNeedsCustomPassword = false
        } catch RemoteUIError.unauthorized {
            ruiAuthenticated = false
            ruiNeedsCustomPassword = true
        } catch {
            // Silent on background pulse
        }
    }

    /// 3-CGI live pulse (`prninfo_data` + Wi-Fi/LAN + Utilities) when actively viewing the Maintenance tab.
    public func refreshLiveMaintenancePulse(fullIfMissing: Bool = false) async {
        guard let printer = selectedPrinter, !isSavingRUI else { return }
        if fullIfMissing && ruiSnapshot == nil {
            await refreshRemoteUI()
            return
        }
        if ruiPassword.isEmpty {
            ruiPassword = KeychainStore.loadPassword(account: ruiKeychainAccount(for: printer)) ?? "canon"
        }
        do {
            let pulse = try await rui.fetchLiveMaintenancePulse(printer: printer, password: ruiPassword)
            var snap = ruiSnapshot ?? RUISnapshot()
            snap.printerStatus = pulse.status
            snap.lan = pulse.lan
            snap.utilities = pulse.utilities
            snap.updatedAt = Date()
            ruiSnapshot = snap
            ruiAuthenticated = true
            ruiNeedsCustomPassword = false
            lastLivePulseAt = Date()
        } catch RemoteUIError.unauthorized {
            ruiAuthenticated = false
            ruiNeedsCustomPassword = true
        } catch {
            // Transient background pulse error
        }
    }

    public func refreshRemoteUI() async {
        guard let printer = selectedPrinter else { return }
        if ruiPassword.isEmpty {
            ruiPassword = KeychainStore.loadPassword(account: ruiKeychainAccount(for: printer)) ?? "canon"
        }
        isLoadingRUI = true
        defer { isLoadingRUI = false }
        do {
            ruiSnapshot = try await rui.fetchFullSnapshot(printer: printer, password: ruiPassword)
            ruiAuthenticated = true
            ruiNeedsCustomPassword = false
            ruiAuthError = nil
        } catch RemoteUIError.unauthorized {
            ruiAuthenticated = false
            ruiNeedsCustomPassword = true
            ruiAuthError = "Printer rejected the default password — enter the custom password set on your MX490."
        } catch {
            ruiStatusBanner = "Sync error: \(error.localizedDescription)"
        }
    }

    public func saveQuietMode(_ draft: RUIUtilitiesSettings) async {
        guard let printer = selectedPrinter, ruiAuthenticated else { return }
        isSavingRUI = true; defer { isSavingRUI = false }
        do {
            try await rui.saveQuietMode(printer: printer, settings: draft, password: ruiPassword)
            ruiStatusBanner = "Saved Quiet Mode (\(draft.quietMode.displayName))."
            await refreshRemoteUI()
        } catch {
            ruiStatusBanner = "Quiet Mode error: \(error.localizedDescription)"
        }
    }

    public func savePowerSave(_ draft: RUIUtilitiesSettings) async {
        guard let printer = selectedPrinter, ruiAuthenticated else { return }
        isSavingRUI = true; defer { isSavingRUI = false }
        do {
            try await rui.savePowerSave(printer: printer, settings: draft, password: ruiPassword)
            ruiStatusBanner = "Saved Power Management settings."
            await refreshRemoteUI()
        } catch {
            ruiStatusBanner = "Power settings error: \(error.localizedDescription)"
        }
    }

    public func saveCustomPrintSettings(_ draft: RUIUtilitiesSettings) async {
        guard let printer = selectedPrinter, ruiAuthenticated else { return }
        isSavingRUI = true; defer { isSavingRUI = false }
        do {
            try await rui.saveCustomPrintSettings(printer: printer, settings: draft, password: ruiPassword)
            ruiStatusBanner = "Saved Custom Hardware settings."
            await refreshRemoteUI()
        } catch {
            ruiStatusBanner = "Custom settings error: \(error.localizedDescription)"
        }
    }

    public func saveAirPrintSettings(_ draft: RUIAirPrintSettings) async {
        guard let printer = selectedPrinter, ruiAuthenticated else { return }
        isSavingRUI = true; defer { isSavingRUI = false }
        do {
            try await rui.saveAirPrintSettings(printer: printer, settings: draft, password: ruiPassword)
            ruiStatusBanner = "Saved AirPrint settings."
            await refreshRemoteUI()
        } catch {
            ruiStatusBanner = "AirPrint settings error: \(error.localizedDescription)"
        }
    }

    public func saveDNSSettings(auto: Bool, primary: String, secondary: String) async {
        guard let printer = selectedPrinter, ruiAuthenticated else { return }
        isSavingRUI = true; defer { isSavingRUI = false }
        do {
            try await rui.saveDNSSettings(printer: printer, auto: auto, primary: primary, secondary: secondary, password: ruiPassword)
            ruiStatusBanner = "Saved DNS settings."
            await refreshRemoteUI()
        } catch {
            ruiStatusBanner = "DNS error: \(error.localizedDescription)"
        }
    }

    public func saveProxySettings(enabled: Bool, address: String, port: String, authEnabled: Bool, username: String, proxyPassword: String) async {
        guard let printer = selectedPrinter, ruiAuthenticated else { return }
        isSavingRUI = true; defer { isSavingRUI = false }
        do {
            try await rui.saveProxySettings(
                printer: printer, enabled: enabled, address: address, port: port,
                authEnabled: authEnabled, username: username, proxyPassword: proxyPassword,
                adminPassword: ruiPassword
            )
            ruiStatusBanner = "Saved HTTP Proxy settings."
            await refreshRemoteUI()
        } catch {
            ruiStatusBanner = "Proxy error: \(error.localizedDescription)"
        }
    }

    public func saveOperationRestrictions(_ restrictions: RUIOperationRestrictions) async {
        guard let printer = selectedPrinter, ruiAuthenticated else { return }
        do {
            try await rui.saveOperationRestrictions(printer: printer, restrictions: restrictions, password: ruiPassword)
            ruiStatusBanner = "Saved operation restrictions."
            await refreshRemoteUI()
        } catch {
            ruiStatusBanner = "Restrictions error: \(error.localizedDescription)"
        }
    }

    public func changeAdminPassword(newPassword: String, scope: String) async {
        guard let printer = selectedPrinter, ruiAuthenticated else { return }
        do {
            try await rui.setAdminPassword(printer: printer, newPassword: newPassword, scope: scope, currentPassword: ruiPassword)
            ruiPassword = newPassword
            _ = KeychainStore.savePassword(newPassword, account: ruiKeychainAccount(for: printer))
            ruiStatusBanner = "Updated ADMIN password and saved securely."
            await refreshRemoteUI()
        } catch {
            ruiStatusBanner = "Password update failed: \(error.localizedDescription)"
        }
    }

    public func removeAdminPassword() async {
        guard let printer = selectedPrinter, ruiAuthenticated else { return }
        do {
            try await rui.removeAdminPassword(printer: printer, currentPassword: ruiPassword)
            KeychainStore.deletePassword(account: ruiKeychainAccount(for: printer))
            ruiStatusBanner = "Removed administrator password restriction on printer."
            await refreshRemoteUI()
        } catch {
            ruiStatusBanner = "Password removal failed: \(error.localizedDescription)"
        }
    }

    public func createSelfSignedCertificate(_ request: RUITLSCertRequest) async {
        guard let printer = selectedPrinter, ruiAuthenticated else { return }
        ruiStatusBanner = "Generating self-signed RSA-\(request.keyBits) certificate on MX490 (may take up to 60s)…"
        do {
            try await rui.createSelfSignedCertificate(printer: printer, request: request, password: ruiPassword)
            ruiStatusBanner = "Created self-signed TLS certificate. Restart LAN to activate it."
            await refreshRemoteUI()
        } catch {
            ruiStatusBanner = "Certificate creation failed: \(error.localizedDescription)"
        }
    }

    public func createCSR(_ request: RUITLSCertRequest) async {
        guard let printer = selectedPrinter, ruiAuthenticated else { return }
        ruiStatusBanner = "Generating Certificate Signing Request on MX490…"
        do {
            try await rui.createCSR(printer: printer, request: request, password: ruiPassword)
            ruiStatusBanner = "Generated CSR on printer. You can now download it."
            await refreshRemoteUI()
        } catch {
            ruiStatusBanner = "CSR creation failed: \(error.localizedDescription)"
        }
    }

    public func downloadCSRData() async -> Data? {
        guard let printer = selectedPrinter, ruiAuthenticated else { return nil }
        do {
            let data = try await rui.downloadCSR(printer: printer, password: ruiPassword)
            ruiStatusBanner = "Downloaded CSR (\(data.count) bytes)."
            return data
        } catch {
            ruiStatusBanner = "CSR download failed: \(error.localizedDescription)"
            return nil
        }
    }

    public func deleteCustomCertificate() async {
        guard let printer = selectedPrinter, ruiAuthenticated else { return }
        do {
            try await rui.deleteCustomCertificate(printer: printer, password: ruiPassword)
            ruiStatusBanner = "Deleted custom TLS certificate. Restart LAN to apply."
            await refreshRemoteUI()
        } catch {
            ruiStatusBanner = "Certificate delete failed: \(error.localizedDescription)"
        }
    }

    public func checkFirmwareUpdate() async {
        guard let printer = selectedPrinter, ruiAuthenticated else { return }
        ruiStatusBanner = "Checking Canon update server…"
        do {
            let res = try await rui.checkFirmwareUpdate(printer: printer, password: ruiPassword)
            await refreshRemoteUI()
            if var snap = ruiSnapshot {
                snap.firmware.currentVersion = res.currentVersion
                snap.firmware.latestVersion = res.latestVersion
                snap.firmware.updateAvailable = res.updateAvailable
                ruiSnapshot = snap
            }
            if res.updateAvailable {
                ruiStatusBanner = "Firmware update available: \(res.currentVersion) → \(res.latestVersion) (from Canon server)."
            } else {
                ruiStatusBanner = "Firmware is up to date (\(res.currentVersion))."
            }
        } catch {
            ruiStatusBanner = "Firmware check error: \(error.localizedDescription)"
        }
    }

    public func startConfirmedFirmwareUpdate() async {
        guard let printer = selectedPrinter, ruiAuthenticated else { return }
        ruiStatusBanner = "Starting official Canon firmware update… Do NOT power off the printer."
        do {
            try await rui.startFirmwareUpdate(printer: printer, password: ruiPassword)
            ruiStatusBanner = "Firmware update started on MX490. Monitor the printer LCD until it reboots."
        } catch {
            ruiStatusBanner = "Firmware update failed to start: \(error.localizedDescription)"
        }
    }

    public func unregisterGoogleCloudPrint() async {
        guard let printer = selectedPrinter, ruiAuthenticated else { return }
        do {
            try await rui.deleteGoogleCloudPrint(printer: printer, password: ruiPassword)
            ruiStatusBanner = "Removed legacy Google Cloud Print registration."
            await refreshRemoteUI()
        } catch {
            ruiStatusBanner = "GCP unregister error: \(error.localizedDescription)"
        }
    }

    public func unregisterIJCloudPrint() async {
        guard let printer = selectedPrinter, ruiAuthenticated else { return }
        do {
            try await rui.deleteIJCloudPrint(printer: printer, password: ruiPassword)
            ruiStatusBanner = "Removed Canon IJ Cloud Printing Center registration."
            await refreshRemoteUI()
        } catch {
            ruiStatusBanner = "IJ Cloud unregister error: \(error.localizedDescription)"
        }
    }

    public func restartPrinterLAN() async {
        guard let printer = selectedPrinter, ruiAuthenticated else { return }
        do {
            try await rui.restartLAN(printer: printer, password: ruiPassword)
            ruiStatusBanner = "Printer LAN restart initiated (~15 seconds)."
        } catch {
            ruiStatusBanner = "LAN restart error: \(error.localizedDescription)"
        }
    }

    public func recoverRemoteUIError() async {
        guard let printer = selectedPrinter, ruiAuthenticated else { return }
        do {
            try await rui.recoverError(printer: printer, password: ruiPassword)
            ruiStatusBanner = "Sent error recovery signal."
            await refreshAll(includeExtended: true)
        } catch {
            ruiStatusBanner = "Recovery error: \(error.localizedDescription)"
        }
    }

    public func executeConfirmedMaintenance(_ action: RUIMaintenanceAction) async {
        guard let printer = selectedPrinter, ruiAuthenticated else { return }
        activeMaintenanceAction = action
        ruiStatusBanner = "Starting \(action.title)…"
        do {
            try await rui.startMaintenanceAction(printer: printer, action: action, password: ruiPassword)
            maintenancePollTask?.cancel()
            maintenancePollTask = Task { [weak self] in
                guard let self else { return }
                for _ in 0..<90 {
                    try? await Task.sleep(nanoseconds: 2_000_000_000)
                    guard !Task.isCancelled else { break }
                    do {
                        let st = try await self.rui.pollJobStatus(printer: printer, password: self.ruiPassword)
                        if st.state == .succeeded {
                            self.activeMaintenanceAction = nil
                            self.ruiStatusBanner = "\(action.title) completed successfully."
                            self.usageStore.recordMaintenance(UsageMaintenanceRecord(
                                printerKey: self.currentPrinterKey,
                                actionID: action.rawValue,
                                title: action.title,
                                usesPaper: action.usesPaper,
                                succeeded: true
                            ))
                            self.usageDatabase = self.usageStore.snapshot()
                            await self.refreshAll(includeExtended: true)
                            self.recordCurrentTelemetrySample(force: true)
                            return
                        } else if st.state == .failed {
                            self.activeMaintenanceAction = nil
                            self.ruiStatusBanner = "\(action.title) failed (\(st.warningID))."
                            self.usageStore.recordMaintenance(UsageMaintenanceRecord(
                                printerKey: self.currentPrinterKey,
                                actionID: action.rawValue,
                                title: action.title,
                                usesPaper: action.usesPaper,
                                succeeded: false
                            ))
                            self.usageDatabase = self.usageStore.snapshot()
                            return
                        }
                    } catch {
                        // Continue polling transiently
                    }
                }
                self.activeMaintenanceAction = nil
            }
        } catch {
            activeMaintenanceAction = nil
            ruiStatusBanner = "\(action.title) failed: \(error.localizedDescription)"
        }
    }

    public func cancelActiveMaintenanceJob() async {
        guard let printer = selectedPrinter, ruiAuthenticated else { return }
        maintenancePollTask?.cancel()
        do {
            try await rui.cancelMaintenanceJob(printer: printer, password: ruiPassword)
            ruiStatusBanner = "Canceled active maintenance job."
        } catch {
            ruiStatusBanner = "Cancel failed: \(error.localizedDescription)"
        }
        activeMaintenanceAction = nil
    }

    // MARK: - Print Studio Actions (Zero Printing Without Explicit Confirmation!)

    public func loadPrintDocument(url: URL) {
        let src = PrintDocumentSource.from(url: url)
        printSource = src
        printPreviewPageIndex = 0
        printPreviewSequenceIndex = 0
        printTotalPages = max(1, DocumentRasterizer.pageCount(for: src))
        printSettings.pageSelectionMode = .all
        printSettings.customPageRange = ""
        printSettings.pageRangeStart = nil
        printSettings.pageRangeEnd = nil
        lastRenderedPreviewKey = nil
        preflightResult = nil
        printStatusBanner = nil
        updatePrintPreview()
    }

    public func sendScannedPageToPrintStudio(_ page: ScannedPage) {
        let resolved = page.withLiveZoomApplied()
        guard let cg = ScanImageProcessor.renderProcessedCGImage(for: resolved) else { return }
        let rep = NSBitmapImageRep(cgImage: cg)
        guard let jpegData = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.92]) else { return }
        let src = PrintDocumentSource.rawImageData(jpegData, suggestedName: "Scanned Page \(page.pageNumber).jpg")
        printSource = src
        printPreviewPageIndex = 0
        printPreviewSequenceIndex = 0
        printTotalPages = 1
        printSettings.pageSelectionMode = .all
        printSettings.customPageRange = ""
        printSettings.pageRangeStart = nil
        printSettings.pageRangeEnd = nil
        lastRenderedPreviewKey = nil
        preflightResult = nil
        printStatusBanner = "Loaded Scanned Page \(page.pageNumber) into Print Studio."
        selectedTab = .print
        updatePrintPreview()
    }

    public func sendScannedPagesToPrintStudio(_ pages: [ScannedPage], applyLiveZoom: Bool = true) {
        guard !pages.isEmpty else { return }
        if pages.count == 1 {
            sendScannedPageToPrintStudio(pages[0])
            return
        }
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("PixmaBar_Stitched_Scan_\(pages.count)p.pdf")
        do {
            try ScanImageProcessor.exportPages(
                pages,
                format: .pdf,
                stitchAsSingleDocument: true,
                applyLiveZoom: applyLiveZoom,
                to: tempURL
            )
            loadPrintDocument(url: tempURL)
            printStatusBanner = "Loaded \(pages.count) combined scanned pages (all edits & zooms applied) into Print Studio."
            selectedTab = .print
        } catch {
            scanProgressIsError = true
            scanProgressMessage = "Could not prepare combined scan for printing: \(error.localizedDescription)"
        }
    }

    public func stepPrintPreviewSequence(by delta: Int) {
        let pages = selectedPrintPages
        guard !pages.isEmpty else { return }
        let clampedSeq = max(0, min(printPreviewSequenceIndex + delta, pages.count - 1))
        printPreviewSequenceIndex = clampedSeq
        printPreviewPageIndex = max(0, min(pages[clampedSeq] - 1, max(0, printTotalPages - 1)))
        updatePrintPreview()
    }

    public func handlePrintSettingsChanged(from oldSettings: PrintJobSettings, to newSettings: PrintJobSettings) {
        preflightResult = nil

        let selectionChanged =
            oldSettings.pageSelectionMode != newSettings.pageSelectionMode ||
            oldSettings.customPageRange != newSettings.customPageRange ||
            oldSettings.pageRangeStart != newSettings.pageRangeStart ||
            oldSettings.pageRangeEnd != newSettings.pageRangeEnd

        let appearanceChanged =
            oldSettings.mediaSize != newSettings.mediaSize ||
            oldSettings.effectiveBorderless != newSettings.effectiveBorderless ||
            oldSettings.mediaType != newSettings.mediaType ||
            oldSettings.colorMode != newSettings.colorMode ||
            oldSettings.quality != newSettings.quality ||
            oldSettings.scaling != newSettings.scaling

        if selectionChanged {
            if case .success(let resolved) = resolvedPrintPagesResult,
               let firstPage = resolved.oneBasedPages.first {
                printPreviewSequenceIndex = 0
                printPreviewPageIndex = max(0, min(firstPage - 1, max(0, printTotalPages - 1)))
                updatePrintPreview()
            } else if appearanceChanged {
                updatePrintPreview()
            }
        } else if appearanceChanged {
            updatePrintPreview()
        }
    }

    public func updatePrintPreview(maxPixelHeight: Int = 2400) {
        guard let source = printSource else {
            printPreviewTask?.cancel()
            lastRenderedPreviewKey = nil
            printPreviewImage = nil
            isRenderingPreview = false
            return
        }
        let pageIdx = max(0, min(printPreviewPageIndex, max(0, printTotalPages - 1)))
        let settingsSnapshot = effectivePrintSettings
        let renderKey = PrintPreviewRenderKey(
            sourceName: source.displayName,
            pageIndex: pageIdx,
            mediaSize: settingsSnapshot.mediaSize,
            effectiveBorderless: settingsSnapshot.effectiveBorderless,
            mediaType: settingsSnapshot.mediaType,
            colorMode: settingsSnapshot.colorMode,
            quality: settingsSnapshot.quality,
            scaling: settingsSnapshot.scaling,
            maxPixelHeight: maxPixelHeight
        )
        if lastRenderedPreviewKey == renderKey && printPreviewImage != nil {
            return
        }

        printPreviewTask?.cancel()
        currentPreviewMaxHeight = maxPixelHeight
        isRenderingPreview = true

        printPreviewTask = Task.detached(priority: .userInitiated) {
            let rendered = try? DocumentRasterizer.renderPreviewImage(
                source: source,
                pageIndex: pageIdx,
                settings: settingsSnapshot,
                previewMaxPixelHeight: maxPixelHeight
            )
            guard !Task.isCancelled else { return }
            await MainActor.run { [weak self] in
                guard let self, !Task.isCancelled else { return }
                self.isRenderingPreview = false
                if let cg = rendered {
                    self.lastRenderedPreviewKey = renderKey
                    self.printPreviewImage = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
                }
            }
        }
    }

    /// Upgrades print preview resolution cleanly when the user zooms in closely on small text.
    public func ensurePrintPreviewResolution(forZoomScale zoomScale: CGFloat) {
        let desiredHeight = zoomScale > 1.6 ? 3600 : 2400
        guard desiredHeight > currentPreviewMaxHeight, printSource != nil else { return }
        updatePrintPreview(maxPixelHeight: desiredHeight)
    }

    /// 100% NON-DESTRUCTIVE dry-run: rasterizes locally + calls IPP `Validate-Job` without printing!
    public func runPrintPreflight() async {
        guard let printer = selectedPrinter, let source = printSource else { return }
        let settings = effectivePrintSettings
        let total = max(1, printTotalPages)
        do {
            _ = try settings.resolvedPages(totalPages: total)
        } catch {
            preflightResult = nil
            printStatusBanner = "Preflight error: \(error.localizedDescription)"
            return
        }

        isPreflightingPrint = true
        printStatusBanner = nil
        defer { isPreflightingPrint = false }

        do {
            let payload = try await Task.detached(priority: .userInitiated) {
                try DocumentRasterizer.buildPrintPayload(source: source, settings: settings)
            }.value

            let resp = try await ipp.validateJob(
                printer: printer,
                settings: settings,
                documentFormat: payload.mimeType,
                jobName: source.displayName
            )

            var warnings: [String] = []
            if !settings.colorMode.rendersGrayscale, let colorInk = telemetry.colorCartridge, colorInk.isLow {
                warnings.append("Color cartridge (\(colorInk.modelPartNumber ?? "CL-246")) is at \(colorInk.levelPercent)% (\(colorInk.effectiveHealth.displayLabel)).")
            }
            if settings.borderless && !settings.mediaSize.supportsBorderless {
                warnings.append("\(settings.mediaSize.shortName) does not support borderless — standard margins applied.")
            }
            if resp.statusCode == 0x0001 {
                warnings.append("Printer accepted job with attribute substitution (IPP 0x0001 — normal for MX490 photo/media presets).")
            }

            preflightResult = PrintPreflightResult(
                formatUsed: payload.mimeType,
                pageCount: payload.pageCount,
                selectedPages: payload.selectedPages,
                printOrderPages: payload.printOrderPages,
                pixelWidth: payload.pixelWidth,
                pixelHeight: payload.pixelHeight,
                payloadBytes: payload.data.count,
                ippValidationStatus: resp.statusCode,
                ippValidationMessage: resp.statusDescription,
                warnings: warnings
            )
            let byteSummary = ByteCountFormatter.string(fromByteCount: Int64(payload.data.count), countStyle: .file)
            if settings.pageSelectionMode == .all && payload.selectedPages.count == total {
                printStatusBanner = "Preflight passed (\(payload.mimeType), \(payload.pageCount)p, \(byteSummary))."
            } else {
                let seq = ResolvedPrintPages.formatCompact(payload.selectedPages, maxItems: 8)
                printStatusBanner = "Preflight passed (\(payload.mimeType), \(payload.pageCount)p [\(seq)], \(byteSummary))."
            }
        } catch {
            printStatusBanner = "Preflight error: \(error.localizedDescription)"
        }
    }

    /// Executes physical print ONLY after user clicks explicit "Confirm & Print" inside the modal sheet.
    public func executeConfirmedPrint() async {
        guard let printer = selectedPrinter, let source = printSource else { return }
        let settings = effectivePrintSettings
        do {
            _ = try settings.resolvedPages(totalPages: max(1, printTotalPages))
        } catch {
            showPrintConfirmSheet = false
            printStatusBanner = "Print failed: \(error.localizedDescription)"
            return
        }

        showPrintConfirmSheet = false
        isSubmittingPrint = true
        printStatusBanner = "Rasterizing \(source.displayName) at 600 DPI…"
        defer { isSubmittingPrint = false }

        do {
            let payload = try await Task.detached(priority: .userInitiated) {
                try DocumentRasterizer.buildPrintPayload(source: source, settings: settings)
            }.value

            printStatusBanner = "Creating IPP job…"
            let created = try await ipp.createJob(
                printer: printer,
                settings: settings,
                jobName: source.displayName
            )
            lastSubmittedJobID = created.jobID

            printStatusBanner = "Streaming \(ByteCountFormatter.string(fromByteCount: Int64(payload.data.count), countStyle: .file)) (\(payload.mimeType))…"
            let sendResp = try await ipp.sendDocument(
                printer: printer,
                jobID: created.jobID,
                documentFormat: payload.mimeType,
                documentData: payload.data,
                documentName: source.displayName,
                useTLS: settings.useIPPS
            )
            if sendResp.isSuccess {
                let pageLabel = "\(payload.pageCount) page\(payload.pageCount == 1 ? "" : "s")"
                if settings.pageSelectionMode == .all {
                    printStatusBanner = "Sent Job #\(created.jobID) (\(pageLabel))."
                } else {
                    let seq = ResolvedPrintPages.formatCompact(payload.selectedPages, maxItems: 8)
                    printStatusBanner = "Sent Job #\(created.jobID) (\(pageLabel): \(seq))."
                }
                let now = Date()
                let rec = UsageJobRecord(
                    id: "direct:\(currentPrinterKey):\(created.jobID):\(Int(now.timeIntervalSince1970))",
                    jobID: created.jobID,
                    printerKey: currentPrinterKey,
                    name: source.displayName,
                    appName: "PixmaBar",
                    userName: NSUserName(),
                    startedAt: now,
                    completedAt: now,
                    pages: max(1, payload.pageCount * settings.clampedCopies),
                    copies: settings.clampedCopies,
                    colorCategory: settings.colorMode.rendersGrayscale ? .blackAndWhite : .color,
                    mediaSize: settings.mediaSize.shortName,
                    payloadKB: max(1, payload.data.count / 1024),
                    source: .pixmaBarDirect,
                    state: "Sent"
                )
                if usageStore.upsertJobs([rec]) {
                    usageDatabase = usageStore.snapshot()
                }
            } else {
                printStatusBanner = "Printer returned \(sendResp.statusDescription) for Job #\(created.jobID)."
            }
            await refreshAll(includeExtended: false)
        } catch {
            printStatusBanner = "Print failed: \(error.localizedDescription)"
        }
    }

    public func cancelPrintJob(jobID: Int) async {
        guard let printer = selectedPrinter else { return }
        do {
            _ = try await ipp.cancelJob(printer: printer, jobID: jobID, useTLS: printSettings.useIPPS)
            printStatusBanner = "Canceled Job #\(jobID)."
            await refreshAll(includeExtended: false)
        } catch {
            printStatusBanner = "Cancel failed: \(error.localizedDescription)"
        }
    }

    // MARK: - Scan Studio Actions (Zero-Driver WSD Scan)

    public func validateCurrentScanTicket() async {
        guard let printer = selectedPrinter else { return }
        do {
            let caps = telemetry.scannerCapabilities ?? .mx490Default
            let res = try await wsd.validateScanTicket(printer: printer, settings: scanSettings, capabilities: caps)
            scanValidationResult = res
            scanProgressIsError = false
            scanProgressMessage = "Validated: \(res.pixelsPerLine) × \(res.numberOfLines) px"
        } catch {
            scanProgressIsError = true
            scanProgressMessage = "Validation error: \(error.localizedDescription)"
        }
    }

    private enum SingleScanOutcome {
        case succeeded(pagesAcquired: Int)
        case canceled
        case failed(String)
    }

    private enum TimedScanAudioCue {
        case pageComplete
        case countdownTick
        case scanStarting
        case seriesComplete
        case error
    }

    public func startScan() async {
        _ = await performSingleScan(seriesPrefix: nil)
    }

    private func performSingleScan(seriesPrefix: String?) async -> SingleScanOutcome {
        guard let printer = selectedPrinter, !isScanning else {
            return .failed("Scanner is busy or no printer is selected.")
        }
        isScanning = true
        scanProgressIsError = false
        let prefix = seriesPrefix.map { "\($0) — " } ?? ""
        scanProgressMessage = "\(prefix)Initializing WSD Scan (\(scanSettings.source.rawValue), \(scanSettings.dpi.rawValue) DPI)…"
        var createdJobID: Int?
        var completedNormally = false
        var outcome: SingleScanOutcome = .failed("No pages returned.")

        defer {
            isScanning = false
            activeScanJobID = nil
        }

        let caps = telemetry.scannerCapabilities ?? .mx490Default
        do {
            let handle = try await wsd.createScanJob(printer: printer, settings: scanSettings, capabilities: caps)
            createdJobID = handle.jobID
            activeScanJobID = handle.jobID

            let maxPages = (scanSettings.source == .adf && scanSettings.scanAllADFPages) ? 50 : 1
            var acquiredInBatch = 0

            for pageIdx in 1...maxPages {
                try Task.checkCancellation()
                scanProgressMessage = scanSettings.source == .adf
                    ? "\(prefix)Scanning ADF sheet \(pageIdx)…"
                    : "\(prefix)Scanning flatbed at \(scanSettings.dpi.rawValue) DPI…"
                do {
                    let jpegData = try await wsd.retrieveImage(
                        printer: printer,
                        jobID: handle.jobID,
                        jobToken: handle.jobToken,
                        documentName: "scan_\(pageIdx).jpg"
                    )
                    var page = ScannedPage(
                        pageNumber: scannedPages.count + 1,
                        rawJPEGData: jpegData,
                        dpi: scanSettings.dpi.rawValue,
                        postColorMode: scanSettings.postColorMode,
                        filterIntensity: scanSettings.filterIntensity
                    )
                    if scanSettings.autoCropOnScan {
                        let pageSnapshot = page
                        let detected = await Task.detached(priority: .userInitiated) {
                            ScanImageProcessor.detectDocumentCropRect(for: pageSnapshot)
                        }.value
                        if let detected {
                            page.cropRect = detected
                        }
                    }
                    scannedPages.append(page)
                    selectedScannedPageID = page.id
                    acquiredInBatch += 1
                } catch WSDError.noImagesAvailable {
                    break
                }
            }
            completedNormally = true
            if acquiredInBatch > 0 {
                scanProgressIsError = false
                scanProgressMessage = "\(prefix)Acquired \(acquiredInBatch) page\(acquiredInBatch == 1 ? "" : "s")."
                usageStore.recordScan(UsageScanRecord(
                    printerKey: currentPrinterKey,
                    source: scanSettings.source.rawValue,
                    pageCount: acquiredInBatch,
                    dpi: scanSettings.dpi.rawValue,
                    colorMode: scanSettings.postColorMode.rawValue
                ))
                usageDatabase = usageStore.snapshot()
                outcome = .succeeded(pagesAcquired: acquiredInBatch)
            } else {
                let msg = "No pages returned (check document in \(scanSettings.source.rawValue))."
                scanProgressIsError = true
                scanProgressMessage = msg
                outcome = .failed(msg)
            }
        } catch WSDError.scannerNotAcceptingJobs {
            let liveCaps = try? await wsd.getScannerElements(printer: printer)
            if let liveCaps { telemetry.scannerCapabilities = liveCaps }
            let liveState = (liveCaps?.state ?? telemetry.scannerCapabilities?.state ?? "").lowercased()
            let msg: String
            if scanSettings.source == .adf && liveState == "idle" {
                msg = "Feeder (ADF) appears empty — load sheets into the top feeder and try again."
            } else {
                msg = "Scanner is busy (Processing) and not accepting jobs. Wait a moment, or press Stop on the Canon MX490 if a prior scan is stuck."
            }
            scanProgressIsError = true
            scanProgressMessage = msg
            outcome = .failed(msg)
        } catch is CancellationError {
            scanProgressIsError = false
            scanProgressMessage = "Scan canceled."
            outcome = .canceled
        } catch {
            let msg = "Scan error: \(error.localizedDescription)"
            scanProgressIsError = true
            scanProgressMessage = msg
            outcome = .failed(msg)
        }

        // Prevent leaving an orphaned WSD scan job locking the MX490 in Processing state if retrieval failed/canceled
        if !completedNormally, let jid = createdJobID {
            try? await wsd.cancelScanJob(printer: printer, jobID: jid)
        }

        // Refresh live scanner state badge immediately after scan attempt
        if let updatedCaps = try? await wsd.getScannerElements(printer: printer) {
            telemetry.scannerCapabilities = updatedCaps
        }
        return outcome
    }

    public func cancelActiveScan() async {
        if timedScanState.isActive {
            timedScanTask?.cancel()
            timedScanTask = nil
            endTimedScanActivity()
            timedScanState.reset()
        }
        guard let printer = selectedPrinter, let jid = activeScanJobID else { return }
        try? await wsd.cancelScanJob(printer: printer, jobID: jid)
        scanProgressIsError = false
        scanProgressMessage = "Canceled scan job #\(jid)."
        isScanning = false
        activeScanJobID = nil
        if let updatedCaps = try? await wsd.getScannerElements(printer: printer) {
            telemetry.scannerCapabilities = updatedCaps
        }
    }

    // MARK: - Timed Series Scan Runner

    public func startTimedScanSeries() {
        guard selectedPrinter != nil, !isScanning, !timedScanState.isActive else { return }
        scanProgressIsError = false
        beginTimedScanActivity()
        timedScanState.begin(config: timedScanConfig)
        if timedScanState.phase == .countingDown {
            scanProgressMessage = "Timed series started — \(timedScanState.countdownHeadline)."
            scheduleTimedScanCountdown()
        } else {
            launchNextTimedSeriesScan()
        }
    }

    public func triggerTimedScanNow() {
        guard timedScanState.isActive, timedScanState.phase != .scanning, !isScanning else { return }
        launchNextTimedSeriesScan()
    }

    public func addTimeToTimedScan(seconds: Int = 10) {
        guard timedScanState.phase == .countingDown || timedScanState.phase == .paused else { return }
        timedScanState.extendCountdown(by: seconds)
    }

    public func pauseTimedScanSeries() {
        guard timedScanState.phase == .countingDown else { return }
        timedScanTask?.cancel()
        timedScanTask = nil
        timedScanState.pause()
        scanProgressIsError = false
        scanProgressMessage = "Timed series paused (\(timedScanState.completedScans) scanned so far)."
    }

    public func resumeTimedScanSeries() {
        guard timedScanState.phase == .paused else { return }
        timedScanState.resume()
        scanProgressIsError = false
        scanProgressMessage = "Timed series resumed — \(timedScanState.countdownHeadline)."
        scheduleTimedScanCountdown()
    }

    public func stopTimedScanSeries() async {
        let wasScanning = isScanning
        let kept = timedScanState.totalPagesAcquired
        timedScanTask?.cancel()
        timedScanTask = nil
        endTimedScanActivity()
        timedScanState.reset()
        if wasScanning {
            await cancelActiveScan()
        }
        scanProgressIsError = false
        if kept > 0 {
            scanProgressMessage = "Timed series stopped — \(kept) scanned page\(kept == 1 ? "" : "s") ready."
        } else {
            scanProgressMessage = "Timed series stopped."
        }
    }

    private func handleTimedScanConfigChanged() {
        guard timedScanState.isActive else { return }
        let stillRunning = timedScanState.syncLiveConfig(timedScanConfig)
        if !stillRunning {
            let total = timedScanState.totalPagesAcquired
            timedScanTask?.cancel()
            timedScanTask = nil
            endTimedScanActivity()
            playTimedScanCue(.seriesComplete)
            scanProgressIsError = false
            scanProgressMessage = "Timed series complete — acquired \(total) page\(total == 1 ? "" : "s")."
        }
    }

    private func scheduleTimedScanCountdown() {
        timedScanTask?.cancel()
        timedScanTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, self.timedScanState.phase == .countingDown else { return }
                do {
                    try await Task.sleep(nanoseconds: 1_000_000_000)
                } catch {
                    return
                }
                guard !Task.isCancelled, self.timedScanState.phase == .countingDown else { return }
                let readyToScan = self.timedScanState.tickSecond()
                if readyToScan {
                    self.launchNextTimedSeriesScan()
                    return
                } else if self.timedScanState.remainingSeconds <= 3 && self.timedScanState.remainingSeconds >= 1 {
                    self.playTimedScanCue(.countdownTick)
                }
            }
        }
    }

    private func launchNextTimedSeriesScan() {
        timedScanTask?.cancel()
        timedScanState.markScanStarted()
        playTimedScanCue(.scanStarting)
        let label = timedScanState.scanStepBadge

        timedScanTask = Task { [weak self] in
            guard let self else { return }
            let outcome = await self.performSingleScan(seriesPrefix: label)
            guard !Task.isCancelled, self.timedScanState.isActive else { return }
            switch outcome {
            case .succeeded(let pages):
                let shouldContinue = self.timedScanState.markScanSucceeded(pagesAcquired: pages)
                if shouldContinue {
                    self.playTimedScanCue(.pageComplete)
                    self.scanProgressIsError = false
                    self.scanProgressMessage = "\(label) complete — swap paper (\(self.timedScanState.remainingSeconds)s until \(self.timedScanState.scanStepBadge))."
                    self.scheduleTimedScanCountdown()
                } else {
                    let total = self.timedScanState.totalPagesAcquired
                    let count = self.timedScanState.completedScans
                    self.timedScanTask = nil
                    self.endTimedScanActivity()
                    self.playTimedScanCue(.seriesComplete)
                    self.scanProgressIsError = false
                    self.scanProgressMessage = "Timed series complete — finished \(count) scan\(count == 1 ? "" : "s") (\(total) page\(total == 1 ? "" : "s"))."
                }
            case .canceled:
                let kept = self.timedScanState.totalPagesAcquired
                self.timedScanTask = nil
                self.endTimedScanActivity()
                self.timedScanState.reset()
                self.scanProgressIsError = false
                self.scanProgressMessage = kept > 0
                    ? "Timed series canceled — kept \(kept) scanned page\(kept == 1 ? "" : "s")."
                    : "Timed series canceled."
            case .failed(let message):
                self.timedScanTask = nil
                self.timedScanState.markScanFailed(message: message)
                self.playTimedScanCue(.error)
            }
        }
    }

    private func beginTimedScanActivity() {
        endTimedScanActivity()
        timedScanActivity = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiated, .idleSystemSleepDisabled],
            reason: "PixmaBar Timed Series Scan"
        )
    }

    private func endTimedScanActivity() {
        if let token = timedScanActivity {
            ProcessInfo.processInfo.endActivity(token)
            timedScanActivity = nil
        }
    }

    private func playTimedScanCue(_ cue: TimedScanAudioCue) {
        guard timedScanConfig.playSoundCues else { return }
        let name: NSSound.Name
        switch cue {
        case .pageComplete: name = NSSound.Name("Glass")
        case .countdownTick: name = NSSound.Name("Tink")
        case .scanStarting: name = NSSound.Name("Pop")
        case .seriesComplete: name = NSSound.Name("Hero")
        case .error: name = NSSound.Name("Basso")
        }
        NSSound(named: name)?.play()
    }

    public func updateSelectedScannedPage(_ transform: (inout ScannedPage) -> Void) {
        guard let id = selectedScannedPageID,
              let idx = scannedPages.firstIndex(where: { $0.id == id }) else { return }
        transform(&scannedPages[idx])
    }

    public func setScannedPageIncludedInExport(id: UUID, included: Bool) {
        guard let idx = scannedPages.firstIndex(where: { $0.id == id }) else { return }
        scannedPages[idx].includedInExport = included
    }

    public func toggleScannedPageIncludedInExport(id: UUID) {
        guard let idx = scannedPages.firstIndex(where: { $0.id == id }) else { return }
        scannedPages[idx].includedInExport.toggle()
    }

    public func setAllScannedPagesIncludedInExport(_ included: Bool) {
        for i in scannedPages.indices {
            scannedPages[i].includedInExport = included
        }
    }

    @discardableResult
    public func applyAllZoomedPagesFraming() -> Int {
        var appliedCount = 0
        for i in scannedPages.indices where scannedPages[i].viewportState.isZoomed {
            scannedPages[i] = scannedPages[i].withLiveZoomApplied()
            appliedCount += 1
        }
        return appliedCount
    }

    public func applySelectedPageFilterToAllPages() {
        guard let id = selectedScannedPageID,
              let src = scannedPages.first(where: { $0.id == id }) else { return }
        for i in scannedPages.indices {
            scannedPages[i].postColorMode = src.postColorMode
            scannedPages[i].filterIntensity = src.filterIntensity
            scannedPages[i].brightness = src.brightness
            scannedPages[i].contrast = src.contrast
            scannedPages[i].sharpness = src.sharpness
        }
        scanProgressIsError = false
        scanProgressMessage = "Applied \(src.postColorMode.shortLabel) (level \(src.filterIntensity)/5) to all \(scannedPages.count) pages."
    }

    public func autoCropSelectedScannedPage() async -> Bool {
        guard let id = selectedScannedPageID,
              let page = scannedPages.first(where: { $0.id == id }) else { return false }
        let detected = await Task.detached(priority: .userInitiated) {
            ScanImageProcessor.detectDocumentCropRect(for: page)
        }.value
        guard let detected,
              let idx = scannedPages.firstIndex(where: { $0.id == id }) else {
            scanProgressIsError = false
            scanProgressMessage = "Page already fills the frame — drag crop handles to trim manually."
            return false
        }
        scannedPages[idx].cropRect = detected
        scanProgressIsError = false
        scanProgressMessage = "Auto-detected page edges (\(Int((detected.width * 100).rounded()))% × \(Int((detected.height * 100).rounded()))%)."
        return true
    }

    public func importImageIntoScanStudio(url: URL) {
        guard let rawData = try? Data(contentsOf: url),
              let img = NSImage(data: rawData),
              let tiff = img.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff),
              let jpegData = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.94]) else {
            scanProgressIsError = true
            scanProgressMessage = "Could not load image \(url.lastPathComponent)."
            return
        }
        let page = ScannedPage(
            pageNumber: scannedPages.count + 1,
            rawJPEGData: jpegData,
            dpi: scanSettings.dpi.rawValue,
            postColorMode: scanSettings.postColorMode,
            filterIntensity: scanSettings.filterIntensity
        )
        scannedPages.append(page)
        selectedScannedPageID = page.id
        scanProgressIsError = false
        scanProgressMessage = "Imported \(url.lastPathComponent) as Page \(page.pageNumber)."
    }

    public func moveScannedPage(id: UUID, direction: Int) {
        guard let idx = scannedPages.firstIndex(where: { $0.id == id }) else { return }
        let dest = idx + direction
        guard scannedPages.indices.contains(dest) else { return }
        scannedPages.swapAt(idx, dest)
        for i in scannedPages.indices {
            scannedPages[i].pageNumber = i + 1
        }
    }

    public func deleteScannedPage(id: UUID) {
        scannedPages.removeAll { $0.id == id }
        for i in scannedPages.indices {
            scannedPages[i].pageNumber = i + 1
        }
        if selectedScannedPageID == id {
            selectedScannedPageID = scannedPages.last?.id
        }
    }

    // MARK: - Advanced Hardware Actions

    public func identifyPrinter(action: String) async {
        guard let printer = selectedPrinter else { return }
        _ = try? await ipp.identifyPrinter(printer: printer, action: action, useTLS: printSettings.useIPPS)
    }

    public func registerAirPrintQueue() -> String {
        guard let printer = selectedPrinter else { return "No printer selected." }
        let result = CUPSBridge.registerAirPrintQueue(printer: printer)
        cupsQueueInfo = CUPSBridge.inspectCanonQueue()
        return result.message
    }

    public func clearProtocolLogs() async {
        await ProtocolLogStore.shared.clear()
    }

    // MARK: - Human-Readable Diagnostics & Deep-Link Navigation

    /// Synthesizes live IPP, BJNP (`BSCCe`), WSD, and Remote UI telemetry into clear,
    /// plain-English diagnostics with direct one-click jumps to the relevant setting or action.
    public var activeDiagnostics: [PrinterDiagnostic] {
        var items: [PrinterDiagnostic] = []

        // 1. macOS Local Network privacy block
        if localNetworkBlocked {
            items.append(PrinterDiagnostic(
                id: "local-network-blocked",
                severity: .critical,
                iconName: "network.slash",
                title: "macOS Local Network Access Blocked",
                code: "NSURLError -1009 / PolicyDenied",
                explanation: "macOS is blocking PixmaBar from reaching \(selectedPrinter?.preferredAddress ?? "your Canon MX490"). Enable PixmaBar in System Settings → Privacy & Security → Local Network.",
                primaryActionTitle: "Open Local Network Settings",
                primaryAction: .openLocalNetworkSettings,
                secondaryActionTitle: "Retry Connection",
                secondaryAction: .rescanNetwork
            ))
            return items
        }

        // 2. Printer offline / unreachable
        if telemetry.operationalState == .offline || selectedPrinter == nil {
            items.append(PrinterDiagnostic(
                id: "printer-offline",
                severity: .critical,
                iconName: "wifi.exclamationmark",
                title: "Canon MX490 Is Unreachable",
                code: selectedPrinter?.preferredAddress,
                explanation: lastErrorMessage ?? "The printer did not respond on Wi-Fi. It may be powered off (Auto Power Off) or disconnected from Wi-Fi.",
                primaryActionTitle: "Re-Scan Network",
                primaryAction: .rescanNetwork
            ))
            return items
        }

        // 3. Active Canon Support Code / Operator Call (`DOC:` / `current_support_code`) + IPP hardware faults
        let reasonsLower = telemetry.stateReasons.map { $0.lowercased() }
        let activeSupport = telemetry.bjnpStatus?.activeSupportCode
        let supportInfo = activeSupport.map { CanonSupportCodeInfo.describe($0) }

        // 3a. Cover open (ONLY for real cover-open codes 1200/1202/1203 or IPP cover-open — never for 1003!)
        if telemetry.bjnpStatus?.isCoverOpen == true
            || reasonsLower.contains(where: { $0.contains("cover-open") || $0.contains("door-open") }) {
            let codeLabel = supportInfo?.category == .coverOpen ? "Support Code \(supportInfo!.code)" : "cover-open"
            items.append(PrinterDiagnostic(
                id: "cover-open",
                severity: .critical,
                iconName: "rectangle.topthird.inset.filled",
                title: supportInfo?.category == .coverOpen ? supportInfo!.title : "Printer Cover Is Open",
                code: codeLabel,
                explanation: "Close the MX490 top cartridge access cover so printing and scanning can resume."
            ))
        }

        // 4. Paper jam / out of paper (`1003`, `media-empty-error`) / mismatch / other active support code
        if supportInfo?.category == .paperJam || reasonsLower.contains(where: { $0.contains("media-jam") }) {
            let codeStr = supportInfo?.category == .paperJam ? "Support Code \(supportInfo!.code) · media-jam" : "media-jam"
            items.append(PrinterDiagnostic(
                id: "media-jam",
                severity: .critical,
                iconName: "exclamationmark.triangle.fill",
                title: supportInfo?.category == .paperJam ? supportInfo!.title : "Paper Jam Detected",
                code: codeStr,
                explanation: supportInfo?.category == .paperJam
                    ? supportInfo!.explanation
                    : "Clear any jammed paper from the front tray or rear transport, then run Paper Feed Roller Cleaning if jams recur.",
                primaryActionTitle: "Send Error Recovery",
                primaryAction: .recoverError,
                secondaryActionTitle: "Open Roller Cleaning",
                secondaryAction: .openMaintenance(.maintenanceActions)
            ))
        } else if supportInfo?.category == .paperEmpty
            || reasonsLower.contains(where: { $0.contains("media-empty") || $0.contains("media-needed") }) {
            let isStopped = telemetry.operationalState == .stopped || supportInfo?.category == .paperEmpty
            let codeLabel: String
            if let s = supportInfo, s.category == .paperEmpty {
                codeLabel = "Support Code \(s.code) · media-empty-error"
            } else {
                codeLabel = "media-empty"
            }
            items.append(PrinterDiagnostic(
                id: "media-empty",
                severity: isStopped ? .critical : .warning,
                iconName: "tray.fill",
                title: supportInfo?.category == .paperEmpty ? supportInfo!.title : "Paper Tray Empty or Size Mismatch",
                code: codeLabel,
                explanation: supportInfo?.category == .paperEmpty
                    ? supportInfo!.explanation
                    : "Load plain Letter/A4 paper into the front cassette, push the tray in firmly, and press OK on the printer.",
                primaryActionTitle: "Send Error Recovery",
                primaryAction: .recoverError,
                secondaryActionTitle: "Custom Hardware Settings",
                secondaryAction: .openMaintenance(.customSettings)
            ))
        } else if let info = supportInfo, info.category != .coverOpen {
            let isInkCode = (info.category == .inkLow || info.category == .inkEmpty)
            let suppressColorOnly = blackAndWhiteOnlyMode && isInkCode && !(telemetry.blackCartridge?.isLow ?? false)
            if !suppressColorOnly {
                items.append(PrinterDiagnostic(
                    id: "support-\(info.code)",
                    severity: (info.category == .hardwareError || info.category == .cartridgeError || info.category == .inkEmpty) ? .critical : .warning,
                    iconName: info.category == .inkEmpty ? "drop.triangle.fill" : "exclamationmark.triangle.fill",
                    title: info.title,
                    code: "Canon Support Code \(info.code)",
                    explanation: info.explanation,
                    primaryActionTitle: "Send Error Recovery",
                    primaryAction: .recoverError,
                    secondaryActionTitle: "Open Maintenance",
                    secondaryAction: .openMaintenance(.maintenanceActions)
                ))
            }
        }

        // 5. Low / empty ink cartridges & Canon BJNP DWS code
        let dwsCode = telemetry.bjnpStatus?.warningCode?.trimmingCharacters(in: .whitespacesAndNewlines)
        var suppressedColorInkWarning = false
        for cart in telemetry.cartridges where cart.isLow {
            let model = cart.modelPartNumber ?? cart.slotCode
            let effHealth = cart.effectiveHealth
            let dwsLabel = (dwsCode != nil && !dwsCode!.isEmpty) ? "Canon DWS:\(dwsCode!)" : "marker-supply-low"
            if cart.isColor {
                if blackAndWhiteOnlyMode {
                    suppressedColorInkWarning = true
                    continue
                }
                let bkOK = !(telemetry.blackCartridge?.isLow ?? true)
                let extra = bkOK
                    ? " Black (\(telemetry.blackCartridge?.modelPartNumber ?? "PG-245")) still has \(telemetry.blackCartridge?.levelPercent ?? 0)% — you can switch to Black & White Only Mode and keep printing without replacing Color."
                    : " Both cartridges are low; replace them soon to avoid blank output."
                items.append(PrinterDiagnostic(
                    id: "ink-\(cart.slotCode)",
                    severity: cart.isCriticallyLow ? .critical : .warning,
                    iconName: "drop.triangle.fill",
                    title: "\(cart.name) Ink \(effHealth.displayLabel) (\(model) · \(cart.levelPercent)%)",
                    code: dwsLabel,
                    explanation: "This triggers the Attention badge and Canon code \(dwsLabel).\(extra)",
                    primaryActionTitle: bkOK ? "Enable B&W Only Mode" : "Open Maintenance",
                    primaryAction: bkOK ? .toggleBlackAndWhiteOnlyMode : .openMaintenance(.maintenanceActions),
                    secondaryActionTitle: bkOK ? "Print Head Maintenance" : nil,
                    secondaryAction: bkOK ? .openMaintenance(.maintenanceActions) : nil
                ))
            } else {
                let stepCaveat = cart.levelPercent <= 10
                    ? " Canon MX490 estimates ink in coarse 10% steps without a physical liquid sensor, so \(model) at \(cart.levelPercent)% may already be nearly dry if prints look faint or blank."
                    : ""
                items.append(PrinterDiagnostic(
                    id: "ink-\(cart.slotCode)",
                    severity: cart.isCriticallyLow ? .critical : .warning,
                    iconName: "drop.triangle.fill",
                    title: "\(cart.name) Ink \(effHealth.displayLabel) (\(model) · \(cart.levelPercent)%)",
                    code: "CIR:BK=\(String(format: "%03d", cart.levelPercent)) · low ≤ \(cart.lowThreshold)%",
                    explanation: "Black ink cartridge \(model) is below the \(cart.lowThreshold)% low threshold.\(stepCaveat) Replace \(model) soon or run a Nozzle Check in Maintenance to test output.",
                    primaryActionTitle: "Print Head Maintenance",
                    primaryAction: .openMaintenance(.maintenanceActions)
                ))
            }
        }

        // 5b. Recently Aborted Print Job (helps explain jobs that ejected/dropped paper midway)
        if let latestFinished = telemetry.completedJobs.first, latestFinished.isAborted {
            let isRecent = latestFinished.completedAgoSeconds.map { $0 < 3600 } ?? true
            if isRecent {
                let reason = latestFinished.failureReasonSummary ?? "aborted-by-system"
                let progress = "\(latestFinished.impressionsCompleted)/\(max(1, latestFinished.impressions)) page\(latestFinished.impressions == 1 ? "" : "s")"
                items.append(PrinterDiagnostic(
                    id: "aborted-job-\(latestFinished.id)",
                    severity: .warning,
                    iconName: "exclamationmark.circle.fill",
                    title: "Last Job Aborted: \(latestFinished.name)",
                    code: "Job #\(latestFinished.id) · \(progress) · \(reason)",
                    explanation: "The printer aborted this job before finishing all pages (commonly caused by out-of-paper / cassette misfeed code 1003, paper jam, or an empty cartridge).",
                    primaryActionTitle: "Open Print Studio",
                    primaryAction: .openPrintMonochrome,
                    secondaryActionTitle: "Send Error Recovery",
                    secondaryAction: .recoverError
                ))
            }
        }

        if blackAndWhiteOnlyMode {
            let cupsNote = cupsMonochromeSynced
                ? "macOS ⌘P queue defaulted to Grayscale."
                : "PixmaBar prints locked to PG-245 Black."
            items.append(PrinterDiagnostic(
                id: "bw-only-active",
                severity: .info,
                iconName: "circle.lefthalf.filled",
                title: "Black & White Only Mode Active",
                code: "PG-245 Black · Plain Paper",
                explanation: "\(cupsNote) Color ink alerts (CL-246) are silenced. Keep the empty color cartridge physically installed so the MX490 continues printing.",
                primaryActionTitle: "Disable B&W Only Mode",
                primaryAction: .toggleBlackAndWhiteOnlyMode
            ))
        }

        // Standalone unknown DWS warning if not explained by ink (or suppressed color ink warning in B&W Only mode)
        let isColorOnlyInkDWS = suppressedColorInkWarning && (dwsCode.map { CanonSupportCodeInfo.isInkWarningCode($0) } ?? false)
        if let dws = dwsCode, !dws.isEmpty, !isColorOnlyInkDWS,
           !items.contains(where: { $0.id.hasPrefix("ink-") || $0.id == "support-\(dws)" }) {
            let info = CanonSupportCodeInfo.describe(dws)
            items.append(PrinterDiagnostic(
                id: "dws-\(dws)",
                severity: .warning,
                iconName: "exclamationmark.triangle.fill",
                title: info.title,
                code: "BJNP DWS:\(dws)",
                explanation: info.explanation,
                primaryActionTitle: "Open Maintenance",
                primaryAction: .openMaintenance(.maintenanceActions),
                secondaryActionTitle: "Error Recovery",
                secondaryAction: .recoverError
            ))
        }

        // 6. Remote UI LCD Panel Notice (`BST_STATE` 3 or 4)
        if let st = ruiSnapshot?.printerStatus, st.requiresPanelAttention {
            items.append(PrinterDiagnostic(
                id: "rui-bst-\(st.bstState)",
                severity: st.bstState == 3 ? .critical : .warning,
                iconName: "display.trianglebadge.exclamationmark",
                title: "Printer LCD Notice (\(st.displayStatus))",
                code: "BST_STATE=\(st.bstState) · \(st.warningID)",
                explanation: st.warningID == "WARNING_NETWORK_UPDATE_INFO"
                    ? "The MX490 has a pending firmware update notice on its LCD screen, which can temporarily pause settings writes. Running a Firmware Check clears it."
                    : "The printer is displaying a prompt on its LCD panel. Check the printer or send Error Recovery.",
                primaryActionTitle: st.warningID == "WARNING_NETWORK_UPDATE_INFO" ? "Check Firmware & Clear" : "Send Error Recovery",
                primaryAction: st.warningID == "WARNING_NETWORK_UPDATE_INFO" ? .checkFirmwareAndClearNotice : .recoverError,
                secondaryActionTitle: "Open Firmware Settings",
                secondaryAction: .openMaintenance(.firmwareCloud)
            ))
        }

        // 7. Active print / maintenance operation
        if let activeJob = telemetry.activeJobs.first {
            items.append(PrinterDiagnostic(
                id: "active-job-\(activeJob.id)",
                severity: .info,
                iconName: "printer.dotmatrix.filled.and.paper",
                title: "Printing Job #\(activeJob.id): \(activeJob.name)",
                code: "\(activeJob.impressionsCompleted)/\(max(1, activeJob.impressions)) pages",
                explanation: "The MX490 is currently printing this job.",
                primaryActionTitle: "Cancel Job #\(activeJob.id)",
                primaryAction: .cancelActiveJob(activeJob.id)
            ))
        } else if telemetry.operationalState == .processing || ruiSnapshot?.printerStatus.bstState == 2 {
            items.append(PrinterDiagnostic(
                id: "busy-operation",
                severity: .info,
                iconName: "gearshape.2.fill",
                title: "Printer Is Currently In Operation",
                code: ruiSnapshot?.printerStatus.displayStatus ?? "Busy",
                explanation: "The MX490 is finishing a print, scan, head park, or internal cleaning cycle. It will automatically flip back to Ready when idle.",
                primaryActionTitle: "Open Protocol Log",
                primaryAction: .openInspectorTraffic
            ))
        }

        // 8. Official Canon firmware update available
        if let fw = ruiSnapshot?.firmware, fw.updateAvailable {
            items.append(PrinterDiagnostic(
                id: "firmware-update",
                severity: .info,
                iconName: "arrow.down.circle.fill",
                title: "Canon Firmware Update Available (\(fw.currentVersion) → \(fw.latestVersion))",
                code: "Official Canon Server",
                explanation: "A newer firmware version (\(fw.latestVersion)) is available on Canon's update server.",
                primaryActionTitle: "Open Firmware Update",
                primaryAction: .openMaintenance(.firmwareCloud)
            ))
        }

        // 9. Weak Wi-Fi signal
        if let lan = ruiSnapshot?.lan, lan.signalStrength > 0, lan.signalStrength < 50 {
            items.append(PrinterDiagnostic(
                id: "weak-wifi",
                severity: .warning,
                iconName: "wifi.exclamationmark",
                title: "Weak Wi-Fi Signal (\(lan.signalStrength)%)",
                code: "\(lan.ssid) · \(lan.linkSpeedMbps) Mbps",
                explanation: "Signal strength to '\(lan.ssid)' is low, which can slow down 600 DPI printing and scanning.",
                primaryActionTitle: "Inspect Wi-Fi & LAN",
                primaryAction: .openMaintenance(.wifi)
            ))
        }

        // 10. All clear!
        if items.isEmpty {
            items.append(PrinterDiagnostic(
                id: "all-clear",
                severity: .ok,
                iconName: "checkmark.seal.fill",
                title: "Everything Looks Healthy",
                code: "Ready · FW \(telemetry.firmwareVersion)",
                explanation: "Your Canon MX490 is idle, accepting jobs, and all protocols (IPP, BJNP, WSD Scan/Push, Remote UI) are healthy.",
                primaryActionTitle: "Open Maintenance",
                primaryAction: .openMaintenance(.maintenanceActions)
            ))
        }

        return items.sorted { $0.severity > $1.severity }
    }

    public func navigateToMaintenance(section: MaintenanceSectionAnchor) {
        if section.requiresAdvanced && !showAdvancedFeatures {
            showAdvancedFeatures = true
        }
        onOpenStudioWindow?(.maintenance)
        selectedTab = .maintenance
        highlightedMaintenanceSection = section
        highlightClearTask?.cancel()
        highlightClearTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_600_000_000)
            guard !Task.isCancelled else { return }
            self?.highlightedMaintenanceSection = nil
        }
    }

    public func performDiagnosticAction(_ action: DiagnosticAction) {
        switch action {
        case .openPrintMonochrome:
            printSettings.colorMode = .monochrome
            onOpenStudioWindow?(.print)
            selectedTab = .print
        case .toggleBlackAndWhiteOnlyMode:
            blackAndWhiteOnlyMode.toggle()
        case .openMaintenance(let section):
            navigateToMaintenance(section: section)
        case .openScan:
            onOpenStudioWindow?(.scan)
            selectedTab = .scan
        case .openInspectorTraffic:
            showAdvancedFeatures = true
            onOpenStudioWindow?(.advanced)
            selectedTab = .advanced
        case .openLocalNetworkSettings:
            openLocalNetworkPrivacySettings()
        case .checkFirmwareAndClearNotice:
            navigateToMaintenance(section: .firmwareCloud)
            Task { await checkFirmwareUpdate() }
        case .recoverError:
            Task { await recoverRemoteUIError() }
        case .rescanNetwork:
            Task { await rescanNetwork() }
        case .cancelActiveJob(let jobID):
            Task { await cancelPrintJob(jobID: jobID) }
        }
    }

    // MARK: - Google Drive Direct Save Integration

    public func reloadGoogleDriveKeychainState() {
        if let cfg = GoogleDriveCredentialStore.loadClientConfig(), cfg.isValid {
            googleDriveClientConfigured = true
            let cid = cfg.clientID
            googleDriveClientIDPreview = cid.count > 28 ? "\(cid.prefix(12))…\(cid.suffix(14))" : cid
        } else {
            googleDriveClientConfigured = false
            googleDriveClientIDPreview = nil
        }

        if let tokens = GoogleDriveCredentialStore.loadTokenBundle() {
            googleDriveSignedIn = true
            googleDriveHasFullDriveScope = tokens.hasFullDriveScope
            googleDriveAccountEmail = tokens.accountEmail
        } else {
            googleDriveSignedIn = false
            googleDriveHasFullDriveScope = false
            googleDriveAccountEmail = nil
        }

        // Metadata-only check (never prompts for Keychain password) so existing users can opt-in to 1-time migration.
        let svc = GoogleDriveCredentialStore.keychainService
        let legacyClient = !googleDriveClientConfigured && KeychainStore.hasLegacyKeychainItem(account: "oauth-client-config", service: svc)
        let legacyTokens = !googleDriveSignedIn && KeychainStore.hasLegacyKeychainItem(account: "oauth-tokens", service: svc)
        googleDriveHasLegacyKeychainItems = legacyClient || legacyTokens
    }

    @discardableResult
    public func migrateGoogleDriveFromLegacyKeychain() -> Bool {
        let svc = GoogleDriveCredentialStore.keychainService
        let movedClient = KeychainStore.migrateLegacyKeychainItem(account: "oauth-client-config", service: svc, removeAfterMigration: true)
        let movedTokens = KeychainStore.migrateLegacyKeychainItem(account: "oauth-tokens", service: svc, removeAfterMigration: true)
        reloadGoogleDriveKeychainState()
        if movedClient || movedTokens {
            googleDriveStatusIsError = false
            googleDriveStatusMessage = "Migrated Google Drive credentials to private local storage (0600) — no more Keychain prompts after updates."
            if googleDriveSignedIn {
                Task { await self.refreshGoogleDriveFolders() }
            }
            return true
        } else {
            googleDriveStatusIsError = true
            googleDriveStatusMessage = "Migration canceled or no readable Keychain entries found. You can also import your OAuth JSON directly."
            return false
        }
    }

    public func dismissLegacyGoogleDriveKeychainItems() {
        let svc = GoogleDriveCredentialStore.keychainService
        KeychainStore.deleteLegacyKeychainItem(account: "oauth-client-config", service: svc)
        KeychainStore.deleteLegacyKeychainItem(account: "oauth-tokens", service: svc)
        reloadGoogleDriveKeychainState()
        googleDriveStatusIsError = false
        googleDriveStatusMessage = "Removed old macOS Keychain entries."
    }

    public func selectGoogleDriveFolder(_ folder: GoogleDriveFolder) {
        selectedGoogleDriveFolderID = folder.id
        selectedGoogleDriveFolderName = folder.name
        if !googleDriveFolders.contains(where: { $0.id == folder.id }) {
            googleDriveFolders.append(folder)
        }
    }

    @discardableResult
    public func importGoogleDriveClientJSON(url: URL) -> Bool {
        do {
            let data = try Data(contentsOf: url)
            let config = try GoogleDriveOAuthClientConfig.parseClientSecretJSON(data)
            guard GoogleDriveCredentialStore.saveClientConfig(config) else {
                googleDriveStatusIsError = true
                googleDriveStatusMessage = "Could not save Google OAuth credentials to local storage."
                return false
            }
            reloadGoogleDriveKeychainState()
            googleDriveStatusIsError = false
            googleDriveStatusMessage = "Imported Google OAuth client (\(config.projectID ?? "Desktop App")). Click Sign in with Google to connect."
            return true
        } catch {
            googleDriveStatusIsError = true
            googleDriveStatusMessage = error.localizedDescription
            return false
        }
    }

    @discardableResult
    public func saveGoogleDriveClientCredentials(clientID: String, clientSecret: String) -> Bool {
        let cfg = GoogleDriveOAuthClientConfig(clientID: clientID, clientSecret: clientSecret)
        guard cfg.isValid else {
            googleDriveStatusIsError = true
            googleDriveStatusMessage = "Enter a valid Google OAuth Client ID."
            return false
        }
        guard GoogleDriveCredentialStore.saveClientConfig(cfg) else {
            googleDriveStatusIsError = true
            googleDriveStatusMessage = "Could not save Google OAuth credentials to local storage."
            return false
        }
        reloadGoogleDriveKeychainState()
        googleDriveStatusIsError = false
        googleDriveStatusMessage = "Saved Google OAuth credentials to private local storage (0600)."
        return true
    }

    public func clearGoogleDriveClientCredentials() {
        GoogleDriveCredentialStore.deleteTokenBundle()
        GoogleDriveCredentialStore.deleteClientConfig()
        googleDriveFolders = [.myDriveRoot]
        selectedGoogleDriveFolderID = GoogleDriveFolder.myDriveRoot.id
        reloadGoogleDriveKeychainState()
        googleDriveStatusIsError = false
        googleDriveStatusMessage = "Removed Google Drive OAuth credentials."
    }

    public func connectGoogleDrive() async {
        guard !isAuthenticatingGoogleDrive else { return }
        reloadGoogleDriveKeychainState()
        guard googleDriveClientConfigured else {
            googleDriveStatusIsError = true
            googleDriveStatusMessage = GoogleDriveError.missingClientCredentials.localizedDescription
            return
        }
        isAuthenticatingGoogleDrive = true
        googleDriveStatusIsError = false
        googleDriveStatusMessage = "Opening Google sign-in in your browser…"
        defer { isAuthenticatingGoogleDrive = false }

        do {
            let bundle = try await googleDrive.signIn { authURL in
                await MainActor.run {
                    _ = NSWorkspace.shared.open(authURL)
                }
            }
            reloadGoogleDriveKeychainState()
            googleDriveStatusIsError = false
            googleDriveStatusMessage = "Connected to Google Drive\(bundle.accountEmail.map { " as \($0)" } ?? "")."

            // Ensure default "PixmaBar Scans" folder is ready and load existing folders
            if selectedGoogleDriveFolderID == GoogleDriveFolder.myDriveRoot.id,
               let defaultFolder = try? await googleDrive.findOrCreateFolder(named: "PixmaBar Scans") {
                selectGoogleDriveFolder(defaultFolder)
            }
            await refreshGoogleDriveFolders()
        } catch {
            googleDriveStatusIsError = true
            googleDriveStatusMessage = error.localizedDescription
        }
    }

    public func signOutGoogleDrive() {
        Task {
            await googleDrive.signOut()
            await MainActor.run {
                reloadGoogleDriveKeychainState()
                googleDriveFolders = [.myDriveRoot]
                selectedGoogleDriveFolderID = GoogleDriveFolder.myDriveRoot.id
                selectedGoogleDriveFolderName = GoogleDriveFolder.myDriveRoot.name
                lastGoogleDriveUploadLink = nil
                googleDriveStatusIsError = false
                googleDriveStatusMessage = "Signed out of Google Drive."
            }
        }
    }

    public func refreshGoogleDriveFolders() async {
        guard googleDriveSignedIn, !isLoadingGoogleDriveFolders else { return }
        isLoadingGoogleDriveFolders = true
        defer { isLoadingGoogleDriveFolders = false }
        do {
            let folders = try await googleDrive.listFolders()
            googleDriveFolders = folders
            if let match = folders.first(where: { $0.id == selectedGoogleDriveFolderID }) {
                selectedGoogleDriveFolderName = match.name
            } else if selectedGoogleDriveFolderID == GoogleDriveFolder.myDriveRoot.id {
                selectedGoogleDriveFolderName = GoogleDriveFolder.myDriveRoot.name
            }
        } catch {
            googleDriveStatusIsError = true
            googleDriveStatusMessage = error.localizedDescription
        }
    }

    public func listGoogleDriveChildFolders(in parentID: String) async -> [GoogleDriveFolder] {
        guard googleDriveSignedIn else { return [] }
        isLoadingGoogleDriveFolders = true
        defer { isLoadingGoogleDriveFolders = false }
        do {
            let children = try await googleDrive.listChildFolders(in: parentID)
            googleDriveStatusIsError = false
            return children
        } catch {
            googleDriveStatusIsError = true
            googleDriveStatusMessage = error.localizedDescription
            return []
        }
    }

    public func searchGoogleDriveFolders(matching query: String) async -> [GoogleDriveFolder] {
        guard googleDriveSignedIn else { return [] }
        isLoadingGoogleDriveFolders = true
        defer { isLoadingGoogleDriveFolders = false }
        do {
            let hits = try await googleDrive.searchFolders(matching: query)
            googleDriveStatusIsError = false
            return hits
        } catch {
            googleDriveStatusIsError = true
            googleDriveStatusMessage = error.localizedDescription
            return []
        }
    }

    public func createGoogleDriveFolder(named name: String, inParentID parentID: String? = nil) async -> GoogleDriveFolder? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard googleDriveSignedIn, !trimmed.isEmpty else { return nil }
        isLoadingGoogleDriveFolders = true
        defer { isLoadingGoogleDriveFolders = false }
        do {
            let targetParent = parentID ?? selectedGoogleDriveFolderID
            let apiParent = targetParent == GoogleDriveFolder.myDriveRoot.id ? nil : targetParent
            let created = try await googleDrive.findOrCreateFolder(named: trimmed, parentID: apiParent)
            selectGoogleDriveFolder(created)
            googleDriveStatusIsError = false
            googleDriveStatusMessage = "Created & selected Drive folder “\(created.name)”."
            return created
        } catch {
            googleDriveStatusIsError = true
            googleDriveStatusMessage = error.localizedDescription
            return nil
        }
    }

    public func uploadScannedPagesToGoogleDrive(
        pages: [ScannedPage],
        fileName: String,
        format: ScanExportFormat,
        stitchAsSingleDocument: Bool,
        createSubfolderForSeparateFiles: Bool = false,
        outputScale: Double,
        applyLiveZoom: Bool,
        folderID: String?
    ) async -> [GoogleDriveUploadResult] {
        guard !pages.isEmpty, !isUploadingToGoogleDrive else { return [] }
        isUploadingToGoogleDrive = true
        googleDriveStatusIsError = false
        lastGoogleDriveUploadLink = nil
        googleDriveStatusMessage = "Preparing \(pages.count) page\(pages.count == 1 ? "" : "s") for Google Drive…"
        defer { isUploadingToGoogleDrive = false }

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("pixmabar_gdrive_\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        do {
            try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

            let ext = format.fileExtension
            let cleanName: String = {
                let trimmed = fileName.trimmingCharacters(in: .whitespacesAndNewlines)
                let fallback = "Canon_MX490_Scan.\(ext)"
                guard !trimmed.isEmpty else { return fallback }
                return trimmed.lowercased().hasSuffix(".\(ext)") ? trimmed : "\(trimmed).\(ext)"
            }()
            let targetURL = tempDir.appendingPathComponent(cleanName)

            try await Task.detached(priority: .userInitiated) {
                try ScanImageProcessor.exportPages(
                    pages,
                    format: format,
                    stitchAsSingleDocument: stitchAsSingleDocument,
                    createSubfolderForSeparateFiles: false,
                    outputScale: outputScale,
                    applyLiveZoom: applyLiveZoom,
                    to: targetURL
                )
            }.value

            // Collect exported file(s): single file when stitched or 1 page, numbered files when split
            let filesToUpload: [URL]
            if stitchAsSingleDocument || pages.count == 1 {
                filesToUpload = [targetURL]
            } else {
                let contents = try FileManager.default.contentsOfDirectory(
                    at: tempDir,
                    includingPropertiesForKeys: nil
                )
                filesToUpload = contents.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
            }

            let mime = GoogleDriveClient.mimeType(for: format)
            let parentFolderID = (folderID == GoogleDriveFolder.myDriveRoot.id) ? nil : folderID
            var effectiveUploadFolderID = parentFolderID
            var createdSubfolder: GoogleDriveFolder? = nil

            if !stitchAsSingleDocument && filesToUpload.count > 1 && createSubfolderForSeparateFiles {
                let stem = (cleanName as NSString).deletingPathExtension
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let subfolderName = stem.isEmpty ? "Canon_MX490_Scans" : stem
                googleDriveStatusMessage = "Creating Drive subfolder “\(subfolderName)”…"
                let folder = try await googleDrive.findOrCreateFolder(named: subfolderName, parentID: parentFolderID)
                createdSubfolder = folder
                effectiveUploadFolderID = folder.id
            }

            var uploaded: [GoogleDriveUploadResult] = []

            for (idx, fileURL) in filesToUpload.enumerated() {
                googleDriveStatusMessage = filesToUpload.count == 1
                    ? "Uploading \(fileURL.lastPathComponent) to Google Drive…"
                    : "Uploading file \(idx + 1) of \(filesToUpload.count) to Google Drive…"
                let bytes = try Data(contentsOf: fileURL)
                let res = try await googleDrive.uploadFile(
                    data: bytes,
                    fileName: fileURL.lastPathComponent,
                    mimeType: mime,
                    folderID: effectiveUploadFolderID
                )
                uploaded.append(res)
            }

            if let createdSubfolder, let folderLink = URL(string: "https://drive.google.com/drive/folders/\(createdSubfolder.id)") {
                lastGoogleDriveUploadLink = folderLink
            } else {
                lastGoogleDriveUploadLink = uploaded.first?.webViewLink
            }
            let baseFolderName = selectedGoogleDriveFolderName.isEmpty
                ? (googleDriveFolders.first(where: { $0.id == (folderID ?? GoogleDriveFolder.myDriveRoot.id) })?.name ?? "Google Drive")
                : selectedGoogleDriveFolderName
            googleDriveStatusIsError = false
            if let createdSubfolder {
                googleDriveStatusMessage = "Uploaded \(uploaded.count) separate files into \(baseFolderName) / \(createdSubfolder.name)."
            } else if uploaded.count == 1, let first = uploaded.first {
                googleDriveStatusMessage = "Uploaded \(first.name) to \(baseFolderName)."
            } else {
                googleDriveStatusMessage = "Uploaded \(uploaded.count) separate files to \(baseFolderName)."
            }
            return uploaded
        } catch {
            googleDriveStatusIsError = true
            googleDriveStatusMessage = "Google Drive upload failed: \(error.localizedDescription)"
            return []
        }
    }
}
