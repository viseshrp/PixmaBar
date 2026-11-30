import Foundation
import IOKit.ps

/// Snapshot of visibility, activity, and macOS power conditions used to compute energy-efficient sync intervals.
public struct SyncPowerState: Sendable, Equatable {
    public var onBattery: Bool
    public var isLowPowerMode: Bool
    public var isSystemSleeping: Bool
    public var isUIVisible: Bool
    public var isActiveJobInFlight: Bool
    public var isPushSubscribed: Bool
    public var smartBatterySaverEnabled: Bool
    public var userPollingIntervalSeconds: Int

    public init(
        onBattery: Bool = false,
        isLowPowerMode: Bool = false,
        isSystemSleeping: Bool = false,
        isUIVisible: Bool = false,
        isActiveJobInFlight: Bool = false,
        isPushSubscribed: Bool = false,
        smartBatterySaverEnabled: Bool = true,
        userPollingIntervalSeconds: Int = 10
    ) {
        self.onBattery = onBattery
        self.isLowPowerMode = isLowPowerMode
        self.isSystemSleeping = isSystemSleeping
        self.isUIVisible = isUIVisible
        self.isActiveJobInFlight = isActiveJobInFlight
        self.isPushSubscribed = isPushSubscribed
        self.smartBatterySaverEnabled = smartBatterySaverEnabled
        self.userPollingIntervalSeconds = userPollingIntervalSeconds
    }
}

/// Effective background/foreground polling schedule computed by `AdaptiveSyncPolicy`.
public struct EffectiveSyncSchedule: Sendable, Equatable {
    /// Interval for lightweight 16-byte UDP BJNP status heartbeat (`nil` = paused).
    public let bjnpHeartbeatSeconds: Int?
    /// Interval for full IPP telemetry sync (`nil` = push / on-demand only).
    public let fullSyncSeconds: Int?
    /// Short badge label for Settings and Live Stream status popover.
    public let modeLabel: String
    /// Plain-English explanation of why the current cadence is active.
    public let modeSummary: String

    public init(
        bjnpHeartbeatSeconds: Int?,
        fullSyncSeconds: Int?,
        modeLabel: String,
        modeSummary: String
    ) {
        self.bjnpHeartbeatSeconds = bjnpHeartbeatSeconds
        self.fullSyncSeconds = fullSyncSeconds
        self.modeLabel = modeLabel
        self.modeSummary = modeSummary
    }
}

/// Pure, unit-testable power- and visibility-aware sync scheduler.
/// Guarantees near-zero background CPU & Wi-Fi wakeups when PixmaBar is hidden in the menu bar
/// or running on battery / Low Power Mode, while keeping live updates instantaneous when a window
/// or popover is open, a print/scan job is running, or the Canon MX490 sends a WS-Eventing push.
public enum AdaptiveSyncPolicy {
    public static func compute(for state: SyncPowerState) -> EffectiveSyncSchedule {
        if state.isSystemSleeping {
            return EffectiveSyncSchedule(
                bjnpHeartbeatSeconds: nil,
                fullSyncSeconds: nil,
                modeLabel: "Paused (Sleep)",
                modeSummary: "All background polling is paused while your Mac sleeps."
            )
        }

        let userFull: Int? = state.userPollingIntervalSeconds > 0
            ? max(5, state.userPollingIntervalSeconds)
            : nil

        // 1. Active print, scan, or maintenance job — stay live regardless of window visibility
        if state.isActiveJobInFlight {
            let bjnp = state.isLowPowerMode ? 4 : 3
            let full = userFull.map { min(max($0, 5), 10) } ?? 10
            return EffectiveSyncSchedule(
                bjnpHeartbeatSeconds: bjnp,
                fullSyncSeconds: full,
                modeLabel: "Active Job · Live",
                modeSummary: "Fast \(bjnp)s UDP + \(full)s IPP tracking while a print, scan, or maintenance job is active."
            )
        }

        // 2. Studio window or Menu Bar popover visibly open
        if state.isUIVisible {
            if !state.smartBatterySaverEnabled {
                return EffectiveSyncSchedule(
                    bjnpHeartbeatSeconds: 3,
                    fullSyncSeconds: userFull,
                    modeLabel: userFull.map { "Live · \($0)s" } ?? "Live · Push + 3s",
                    modeSummary: "Foreground live sync active (Smart Battery Saver disabled)."
                )
            }
            if state.isLowPowerMode {
                let full = userFull.map { max(15, $0) }
                return EffectiveSyncSchedule(
                    bjnpHeartbeatSeconds: 6,
                    fullSyncSeconds: full,
                    modeLabel: "Low Power · Visible",
                    modeSummary: "macOS Low Power Mode active — foreground updates paced to 6s UDP\(full.map { " / \($0)s IPP" } ?? " + Push")."
                )
            }
            if state.onBattery {
                let full = userFull.map { max(10, $0) }
                return EffectiveSyncSchedule(
                    bjnpHeartbeatSeconds: 5,
                    fullSyncSeconds: full,
                    modeLabel: "Battery · Live",
                    modeSummary: "Running on battery — foreground updates paced to 5s UDP\(full.map { " / \($0)s IPP" } ?? " + Push")."
                )
            }
            return EffectiveSyncSchedule(
                bjnpHeartbeatSeconds: 3,
                fullSyncSeconds: userFull,
                modeLabel: userFull.map { "Live · \($0)s" } ?? "Live · Push + 3s",
                modeSummary: "Plugged in & visible — full responsiveness with 3s UDP heartbeat\(userFull.map { " and \($0)s IPP sync" } ?? " + hardware push")."
            )
        }

        // 3. Background menu-bar-only idle (Studio & popover closed, no active jobs)
        if !state.smartBatterySaverEnabled {
            let bjnp = max(5, userFull ?? 10)
            return EffectiveSyncSchedule(
                bjnpHeartbeatSeconds: bjnp,
                fullSyncSeconds: userFull,
                modeLabel: userFull.map { "Fixed · \($0)s" } ?? "Fixed · \(bjnp)s UDP",
                modeSummary: "Smart Battery Saver is off — running fixed background interval."
            )
        }

        if state.isLowPowerMode {
            let bjnp = state.isPushSubscribed ? 120 : 60
            let full = state.isPushSubscribed ? 300 : 180
            return EffectiveSyncSchedule(
                bjnpHeartbeatSeconds: bjnp,
                fullSyncSeconds: full,
                modeLabel: state.isPushSubscribed ? "Low Power · Push + 2m" : "Low Power · 60s",
                modeSummary: "Low Power Mode + hidden in menu bar — relying on WS-Eventing hardware push with ultra-light \(bjnp)s idle check."
            )
        }

        if state.onBattery {
            let bjnp = state.isPushSubscribed ? 60 : 30
            let full = state.isPushSubscribed ? 180 : 120
            return EffectiveSyncSchedule(
                bjnpHeartbeatSeconds: bjnp,
                fullSyncSeconds: full,
                modeLabel: state.isPushSubscribed ? "Battery Saver · Push + 60s" : "Battery Saver · 30s",
                modeSummary: "On battery & hidden in menu bar — instant WS-Eventing push + light \(bjnp)s check (switches to live immediately when opened)."
            )
        }

        // Plugged in, hidden in menu bar
        let bjnp = state.isPushSubscribed ? 30 : 15
        let full = state.isPushSubscribed ? 120 : max(60, (userFull ?? 15) * 4)
        return EffectiveSyncSchedule(
            bjnpHeartbeatSeconds: bjnp,
            fullSyncSeconds: full,
            modeLabel: state.isPushSubscribed ? "Background · Push + 30s" : "Background · 15s",
            modeSummary: "Menu bar idle on AC — instant hardware push + \(bjnp)s lightweight UDP heartbeat."
        )
    }
}

/// Reads macOS Battery vs. AC power source and Low Power Mode state using sanctioned public IOKit APIs,
/// and observes transitions reactively with zero polling.
public final class SystemPowerMonitor: @unchecked Sendable {
    public struct Reading: Sendable, Equatable {
        public let onBattery: Bool
        public let isLowPowerMode: Bool

        public init(onBattery: Bool, isLowPowerMode: Bool) {
            self.onBattery = onBattery
            self.isLowPowerMode = isLowPowerMode
        }
    }

    private var runLoopSource: CFRunLoopSource?
    private var lowPowerObserver: NSObjectProtocol?
    private var onChange: (@Sendable (Reading) -> Void)?

    public init() {}

    public static func currentReading() -> Reading {
        let lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        var onBattery = false
        if let snapshot = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
           let sourceType = IOPSGetProvidingPowerSourceType(snapshot)?.takeRetainedValue() as String? {
            onBattery = (sourceType == kIOPSBatteryPowerValue)
        }
        return Reading(onBattery: onBattery, isLowPowerMode: lowPower)
    }

    public func start(onChange: @escaping @Sendable (Reading) -> Void) {
        stop()
        self.onChange = onChange

        // 1. Observe AC <-> Battery switches via IOKit Power Sources runloop callback
        let context = Unmanaged.passUnretained(self).toOpaque()
        if let source = IOPSNotificationCreateRunLoopSource({ ctx in
            guard let ctx else { return }
            let monitor = Unmanaged<SystemPowerMonitor>.fromOpaque(ctx).takeUnretainedValue()
            monitor.notifyCurrent()
        }, context)?.takeRetainedValue() {
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
            self.runLoopSource = source
        }

        // 2. Observe macOS Low Power Mode toggle
        lowPowerObserver = NotificationCenter.default.addObserver(
            forName: .NSProcessInfoPowerStateDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.notifyCurrent()
        }

        notifyCurrent()
    }

    public func stop() {
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            runLoopSource = nil
        }
        if let obs = lowPowerObserver {
            NotificationCenter.default.removeObserver(obs)
            lowPowerObserver = nil
        }
        onChange = nil
    }

    deinit {
        stop()
    }

    private func notifyCurrent() {
        onChange?(Self.currentReading())
    }
}
