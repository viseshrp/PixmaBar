import SwiftUI
import AppKit
import PixmaCore

public struct OverviewView: View {
    @Bindable public var store: PrinterStore
    @State private var quickIPInput: String = ""
    @State private var showDiagnosticsPopover: Bool = false
    @State private var showInkWarningPopover: Bool = false

    public init(store: PrinterStore) {
        self.store = store
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if store.localNetworkBlocked {
                    localNetworkPermissionBanner
                } else if store.selectedPrinter == nil || store.telemetry.operationalState == .offline {
                    quickConnectBanner
                }
                heroCard
                AdaptiveTwoColumnLayout(minTwoColumnWidth: 660, horizontalSpacing: 16, verticalSpacing: 16) {
                    cartridgesCard
                    scannerAndHardwareCard
                }
                jobsCard
            }
            .padding(20)
        }
        .onAppear {
            if quickIPInput.isEmpty {
                quickIPInput = store.selectedPrinter?.preferredAddress ?? store.manualHostInput
            }
        }
        .onChange(of: store.selectedPrinter?.preferredAddress) { _, newAddr in
            if let newAddr, !newAddr.isEmpty {
                quickIPInput = newAddr
            }
        }
    }

    private var localNetworkPermissionBanner: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                localNetworkBannerText
                Spacer(minLength: 8)
                localNetworkBannerButtons
            }
            VStack(alignment: .leading, spacing: 10) {
                localNetworkBannerText
                FlowLayout(horizontalSpacing: 8, verticalSpacing: 8) {
                    localNetworkBannerButtons
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(PixmaTheme.warnAmber.opacity(0.14), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(PixmaTheme.warnAmber.opacity(0.35)))
    }

    private var localNetworkBannerText: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "network.slash")
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(PixmaTheme.warnAmber)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 3) {
                Text("macOS Local Network Access is Off for PixmaBar")
                    .font(.system(size: 13, weight: .semibold))
                    .fixedSize(horizontal: false, vertical: true)
                Text("Click Allow if macOS prompts, or open Privacy & Security → Local Network (just below Bluetooth) and enable PixmaBar.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder
    private var localNetworkBannerButtons: some View {
        Button("Open Local Network Settings") {
            store.openLocalNetworkPrivacySettings()
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.small)
        .fixedSize(horizontal: true, vertical: false)

        Button("Retry") {
            Task { await store.rescanNetwork() }
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .fixedSize(horizontal: true, vertical: false)
    }

    private var quickConnectBanner: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) {
                quickConnectMessage
                Spacer(minLength: 8)
                quickConnectControls
            }
            VStack(alignment: .leading, spacing: 10) {
                quickConnectMessage
                FlowLayout(horizontalSpacing: 8, verticalSpacing: 8) {
                    quickConnectControls
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private var quickConnectMessage: some View {
        HStack(spacing: 8) {
            Image(systemName: "wifi.exclamationmark")
                .foregroundStyle(.secondary)
            Text(store.lastErrorMessage ?? "Looking for your Canon MX490 on Wi-Fi…")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private var quickConnectControls: some View {
        TextField("Printer IP (e.g. 192.168.1.50)", text: $quickIPInput)
            .textFieldStyle(.roundedBorder)
            .frame(width: 170)
            .onSubmit { store.connectManualHost(quickIPInput) }

        Button("Connect") {
            store.connectManualHost(quickIPInput)
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.small)
        .fixedSize(horizontal: true, vertical: false)
        .disabled(quickIPInput.trimmingCharacters(in: .whitespaces).isEmpty)

        Button("Re-Scan") {
            Task { await store.rescanNetwork() }
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .fixedSize(horizontal: true, vertical: false)
    }

    // MARK: - Hero Banner

    private var heroCard: some View {
        GlassCard(padding: 18) {
            HStack(alignment: .top, spacing: 16) {
                ZStack {
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(Color.primary.opacity(0.04))
                    if let img = store.printerIconImage {
                        Image(nsImage: img)
                            .resizable()
                            .scaledToFit()
                            .padding(8)
                    } else {
                        Image(systemName: "printer.filled.and.paper")
                            .font(.system(size: 36, weight: .light))
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(width: 78, height: 78)

                VStack(alignment: .leading, spacing: 8) {
                    FlowLayout(horizontalSpacing: 10, verticalSpacing: 6) {
                        Text(store.selectedPrinter?.model ?? "Canon MX490 series")
                            .font(.system(size: 20, weight: .bold))
                            .lineLimit(2)
                        statePill
                    }

                    FlowLayout(horizontalSpacing: 12, verticalSpacing: 6) {
                        Button {
                            store.navigateToMaintenance(section: .wifi)
                        } label: {
                            Label(store.selectedPrinter?.preferredAddress ?? "Discovering…", systemImage: "network")
                        }
                        .buttonStyle(.plain)
                        .help("View Wi-Fi & Network details in Maintenance")

                        if let lan = store.ruiSnapshot?.lan, !lan.ssid.isEmpty {
                            Button {
                                store.navigateToMaintenance(section: .wifi)
                            } label: {
                                Label("\(lan.ssid) (\(lan.signalStrength)%)", systemImage: "wifi")
                            }
                            .buttonStyle(.plain)
                            .help("Jump to Wi-Fi & Network settings")
                        } else if let mac = store.selectedPrinter?.macAddress {
                            Label(mac, systemImage: "cpu")
                        }

                        Button {
                            store.navigateToMaintenance(section: .firmwareCloud)
                        } label: {
                            let fw = store.ruiSnapshot?.firmware
                            let updateAvail = fw?.updateAvailable == true
                            Label(
                                updateAvail ? "FW \(store.telemetry.firmwareVersion) → \(fw?.latestVersion ?? "")" : "FW \(store.telemetry.firmwareVersion)",
                                systemImage: updateAvail ? "arrow.down.circle.fill" : "memorychip"
                            )
                            .foregroundStyle(updateAvail ? Color.accentColor : .secondary)
                        }
                        .buttonStyle(.plain)
                        .help("Jump to Firmware settings")

                        Label("Up \(store.telemetry.formattedUptime)", systemImage: "clock")

                        if let ut = store.ruiSnapshot?.utilities, ut.quietMode != .off {
                            Button {
                                store.navigateToMaintenance(section: .quietPower)
                            } label: {
                                Label("Quiet \(ut.quietMode.displayName)", systemImage: "moon.zzz.fill")
                                    .foregroundStyle(Color.accentColor)
                            }
                            .buttonStyle(.plain)
                            .help("Jump to Quiet Mode settings")
                        }
                    }
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundStyle(.secondary)

                    FlowLayout(horizontalSpacing: 10, verticalSpacing: 8) {
                        Button {
                            store.selectedTab = .print
                        } label: {
                            Label("Print Document…", systemImage: "doc.text.image")
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.regular)

                        Button {
                            store.selectedTab = .scan
                        } label: {
                            Label("Scan Document…", systemImage: "scanner")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.regular)

                        Button {
                            store.selectedTab = .usage
                        } label: {
                            Label("Usage Stats", systemImage: "chart.xyaxis.line")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.regular)

                        Button {
                            store.selectedTab = .maintenance
                        } label: {
                            Label("Maintenance", systemImage: "wrench.adjustable")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.regular)

                        if store.showAdvancedFeatures {
                            Button {
                                store.selectedTab = .advanced
                            } label: {
                                Label("Protocol Inspector", systemImage: "waveform.path.ecg")
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.regular)
                        }
                    }
                    .padding(.top, 2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private var statePill: some View {
        let s = store.telemetry.operationalState
        let (title, color, pulse): (String, Color, Bool) = switch s {
        case .idle:
            store.hasEffectiveAttentionWarning
                ? ("Attention", PixmaTheme.warnAmber, false)
                : (store.blackAndWhiteOnlyMode ? "Ready · B&W" : "Ready", PixmaTheme.okGreen, false)
        case .processing: ("Printing", PixmaTheme.okGreen, true)
        case .stopped: ("Stopped", PixmaTheme.dangerRed, false)
        case .offline: ("Offline", .secondary, false)
        case .unknown: ("Connecting", .secondary, false)
        }
        return Button {
            showDiagnosticsPopover.toggle()
        } label: {
            StatusPill(title: title, color: color, pulsing: pulse, interactive: true)
        }
        .buttonStyle(.plain)
        .help("Click to see exact status details and quick fixes")
        .popover(isPresented: $showDiagnosticsPopover, arrowEdge: .bottom) {
            DiagnosticsPopoverView(store: store) {
                showDiagnosticsPopover = false
            }
        }
    }

    // MARK: - Ink Cartridges Card

    private var cartridgesCard: some View {
        GlassCard(padding: 16) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 8) {
                    Label("Ink Supplies", systemImage: "drop.halffull")
                        .font(.system(size: 13.5, weight: .semibold))
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    if let supportCode = store.telemetry.bjnpStatus?.activeSupportCode {
                        Button {
                            showInkWarningPopover.toggle()
                        } label: {
                            StatusPill(title: "Code \(supportCode)", color: PixmaTheme.dangerRed, interactive: true)
                        }
                        .buttonStyle(.plain)
                        .help("Click to inspect Canon support code \(supportCode)")
                        .popover(isPresented: $showInkWarningPopover, arrowEdge: .bottom) {
                            DiagnosticsPopoverView(store: store) {
                                showInkWarningPopover = false
                            }
                        }
                    } else if let bk = store.telemetry.blackCartridge, bk.isLow {
                        Button {
                            showInkWarningPopover.toggle()
                        } label: {
                            StatusPill(
                                title: "Black \(bk.effectiveHealth.displayLabel)",
                                color: bk.isCriticallyLow ? PixmaTheme.dangerRed : PixmaTheme.warnAmber,
                                interactive: true
                            )
                        }
                        .buttonStyle(.plain)
                        .help("Click to inspect Black ink warning")
                        .popover(isPresented: $showInkWarningPopover, arrowEdge: .bottom) {
                            DiagnosticsPopoverView(store: store, filterPrefix: "ink-") {
                                showInkWarningPopover = false
                            }
                        }
                    } else if store.blackAndWhiteOnlyMode {
                        StatusPill(title: "B&W Only", color: PixmaTheme.okGreen)
                    } else if let dws = store.telemetry.bjnpStatus?.warningCode, !dws.isEmpty {
                        Button {
                            showInkWarningPopover.toggle()
                        } label: {
                            StatusPill(title: "Warning \(dws)", color: PixmaTheme.warnAmber, interactive: true)
                        }
                        .buttonStyle(.plain)
                        .help("Click to inspect Canon warning code \(dws)")
                        .popover(isPresented: $showInkWarningPopover, arrowEdge: .bottom) {
                            DiagnosticsPopoverView(store: store, filterPrefix: "ink-") {
                                showInkWarningPopover = false
                            }
                        }
                    }
                }

                if store.telemetry.cartridges.isEmpty {
                    Text("Connect to your printer to inspect cartridge levels.")
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 12)
                } else {
                    ForEach(store.telemetry.cartridges) { cart in
                        if cart.isColor && store.blackAndWhiteOnlyMode {
                            VStack(alignment: .leading, spacing: 4) {
                                CartridgeMeterRow(cartridge: cart, compact: false)
                                    .opacity(0.45)
                                Text("Ignored in B&W Only Mode · keep cartridge physically installed")
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        } else {
                            CartridgeMeterRow(cartridge: cart, compact: false)
                        }
                    }
                }

                Divider()

                Toggle(isOn: $store.blackAndWhiteOnlyMode) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Black & White Only Mode")
                            .font(.system(size: 12, weight: .semibold))
                        Text(store.blackAndWhiteOnlyMode
                            ? (store.cupsMonochromeSynced ? "Active — PixmaBar & macOS ⌘P locked to PG-245 Black" : "Active — PixmaBar locked to PG-245 Black")
                            : "Lock PixmaBar & macOS ⌘P to Black ink only and hide Color alerts")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .toggleStyle(.switch)
                .controlSize(.small)

                Divider()

                HStack(spacing: 12) {
                    metricChip(label: "Mono Speed", value: "\(store.telemetry.pagesPerMinute) ppm")
                    metricChip(label: "Color Speed", value: "\(store.telemetry.pagesPerMinuteColor) ppm")
                    metricChip(label: "Cover", value: store.telemetry.bjnpStatus?.coverState ?? "Closed")
                    if let supportCode = store.telemetry.bjnpStatus?.activeSupportCode {
                        metricChip(label: "Alert Code", value: supportCode, tint: PixmaTheme.dangerRed)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: - Scanner & Services Readiness

    private var scannerAndHardwareCard: some View {
        GlassCard(padding: 16) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    Label("Scanner & Services", systemImage: "scanner.fill")
                        .font(.system(size: 13.5, weight: .semibold))
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    if let sc = store.telemetry.scannerCapabilities {
                        Button {
                            store.selectedTab = .scan
                        } label: {
                            StatusPill(title: sc.state, color: sc.state.lowercased() == "idle" ? PixmaTheme.okGreen : PixmaTheme.warnAmber, interactive: true)
                        }
                        .buttonStyle(.plain)
                        .help("Open Scan Studio")
                    }
                }

                VStack(alignment: .leading, spacing: 8) {
                    serviceRow(title: "Direct Print (IPP/2.0 AirPrint)", detail: "600 DPI Apple Raster · Borderless Photo", ok: store.telemetry.operationalState != .offline)
                    serviceRow(title: "Flatbed Scanner (WSD Platen)", detail: "150 / 300 / 600 DPI · up to 8.5 × 11.68\"", ok: store.telemetry.scannerCapabilities != nil)
                    serviceRow(title: "Auto Feeder (WSD ADF)", detail: "Multi-page simplex · up to 8.5 × 14\" Legal", ok: store.telemetry.scannerCapabilities?.adfSupported == true)
                    serviceRow(title: "Canon BJNP Telemetry", detail: "Live CL-246 / PG-245 cartridge diagnostics", ok: store.telemetry.bjnpStatus != nil)
                }

                if let err = store.lastErrorMessage {
                    Text(err)
                        .font(.system(size: 11.5))
                        .foregroundStyle(PixmaTheme.dangerRed)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 2)
                }
            }
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: - Print Queue & Recent Jobs

    private var jobsCard: some View {
        let allJobs = store.telemetry.activeJobs + store.telemetry.completedJobs
        return GlassCard(padding: 16) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    Label("Job Activity", systemImage: "list.bullet.rectangle.portrait")
                        .font(.system(size: 13.5, weight: .semibold))
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Text("\(store.telemetry.queuedJobCount) queued · \(store.telemetry.completedJobs.count) recent")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }

                if allJobs.isEmpty {
                    Text("No active or recently completed jobs reported by the printer.")
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.vertical, 8)
                } else {
                    VStack(spacing: 0) {
                        ForEach(Array(allJobs.enumerated()), id: \.element.id) { idx, job in
                            let jobIcon: String = job.isActive
                                ? "printer.dotmatrix.filled.and.paper"
                                : (job.isAborted ? "exclamationmark.circle.fill" : (job.isCanceled ? "xmark.circle.fill" : "checkmark.circle.fill"))
                            let jobColor: Color = job.isActive
                                ? Color.accentColor
                                : (job.isAborted ? PixmaTheme.dangerRed : (job.isCanceled ? PixmaTheme.warnAmber : PixmaTheme.okGreen))
                            HStack(spacing: 12) {
                                Image(systemName: jobIcon)
                                    .foregroundStyle(jobColor)
                                    .frame(width: 18)

                                VStack(alignment: .leading, spacing: 2) {
                                    Text(job.name)
                                        .font(.system(size: 12.5, weight: .medium))
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                    Text(jobSummaryLine(job))
                                        .font(.system(size: 11))
                                        .foregroundStyle(job.isAborted ? PixmaTheme.dangerRed : .secondary)
                                        .lineLimit(1)
                                        .truncationMode(.tail)
                                }

                                Spacer(minLength: 6)

                                if job.isActive {
                                    Button("Cancel Job") {
                                        Task { await store.cancelPrintJob(jobID: job.id) }
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                                    .fixedSize(horizontal: true, vertical: false)
                                } else {
                                    VStack(alignment: .trailing, spacing: 2) {
                                        Text(job.stateDisplayName)
                                            .font(.system(size: 11.5, weight: job.isAborted ? .semibold : .medium))
                                            .foregroundStyle(job.isAborted ? PixmaTheme.dangerRed : (job.isCanceled ? PixmaTheme.warnAmber : .secondary))
                                            .lineLimit(1)
                                        Text(formatRelativeAge(seconds: job.completedAgoSeconds))
                                            .font(.system(size: 10.5))
                                            .foregroundStyle(.tertiary)
                                            .monospacedDigit()
                                            .lineLimit(1)
                                    }
                                    .fixedSize(horizontal: true, vertical: false)
                                }
                            }
                            .padding(.vertical, 8)
                            if idx < allJobs.count - 1 {
                                Divider()
                            }
                        }
                    }
                }
            }
        }
    }

    private func jobSummaryLine(_ job: PrintJobRecord) -> String {
        var parts = [
            "#\(job.id)",
            "\(job.impressionsCompleted)/\(max(1, job.impressions)) page\(job.impressions == 1 ? "" : "s")",
        ]
        if let reason = job.failureReasonSummary, job.isAborted || job.isCanceled {
            parts.append(reason)
        }
        if let mode = job.colorMode, !mode.isEmpty {
            parts.append(mode)
        }
        if !job.userName.isEmpty {
            parts.append(job.userName)
        }
        return parts.joined(separator: " · ")
    }

    private func metricChip(label: String, value: String, tint: Color? = nil) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Text(value)
                .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                .foregroundStyle(tint ?? .primary)
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.85)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func serviceRow(title: String, detail: String, ok: Bool) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: ok ? "checkmark.circle.fill" : "circle.dashed")
                .font(.system(size: 13))
                .foregroundStyle(ok ? PixmaTheme.okGreen : .secondary)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.system(size: 12, weight: .medium))
                    .fixedSize(horizontal: false, vertical: true)
                Text(detail)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 4)
        }
    }
}
