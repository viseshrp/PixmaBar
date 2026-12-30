import SwiftUI
import AppKit
import PixmaCore

/// Glanceable CodexBar-inspired menu bar popover with pinned header & footer
/// and an intrinsic-sizing scrollable middle body so expanding diagnostics or jobs never clips.
public struct MenuBarPopoverView: View {
    @Bindable public var store: PrinterStore
    @State private var showInlineDiagnostics: Bool = false

    public init(store: PrinterStore) {
        self.store = store
    }

    private var maxBodyHeight: CGFloat {
        let screenHeight = NSScreen.main?.visibleFrame.height ?? 800
        return max(240, min(480, screenHeight - 230))
    }

    public var body: some View {
        Group {
            if store.isPopoverVisible {
                popoverContent
            } else {
                // Keep zero @Observable telemetry subscriptions while popover is hidden
                Color.clear
                    .frame(width: 384, height: 12)
            }
        }
    }

    private var popoverContent: some View {
        VStack(spacing: 10) {
            headerCard

            PopoverScrollContainer(maxHeight: maxBodyHeight) {
                VStack(spacing: 10) {
                    if store.localNetworkBlocked {
                        HStack(spacing: 8) {
                            Image(systemName: "network.slash")
                                .foregroundStyle(PixmaTheme.warnAmber)
                            Text("Allow Local Network in System Settings")
                                .font(.system(size: 11, weight: .medium))
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 4)
                            Button("Open") {
                                store.openLocalNetworkPrivacySettings()
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.mini)
                            .fixedSize(horizontal: true, vertical: false)
                        }
                        .padding(8)
                        .background(PixmaTheme.warnAmber.opacity(0.16), in: RoundedRectangle(cornerRadius: 8))
                    }

                    if showInlineDiagnostics {
                        inlineDiagnosticsCard
                    } else if let alertCode = store.telemetry.bjnpStatus?.activeSupportCode {
                        let info = CanonSupportCodeInfo.describe(alertCode)
                        Button {
                            withAnimation(.easeInOut(duration: 0.16)) {
                                showInlineDiagnostics = true
                            }
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .foregroundStyle(PixmaTheme.dangerRed)
                                Text(info.title)
                                    .font(.system(size: 11.5, weight: .semibold))
                                    .foregroundStyle(.primary)
                                    .lineLimit(2)
                                    .multilineTextAlignment(.leading)
                                Spacer(minLength: 4)
                                Text("Details")
                                    .font(.system(size: 10.5, weight: .medium))
                                    .foregroundStyle(PixmaTheme.dangerRed)
                            }
                            .padding(8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(PixmaTheme.dangerRed.opacity(0.14), in: RoundedRectangle(cornerRadius: 8))
                            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(PixmaTheme.dangerRed.opacity(0.32), lineWidth: 0.75))
                        }
                        .buttonStyle(.plain)
                    }
                    inkCard
                    quickActionsRow
                    recentJobsCard
                }
            }

            footerBar
        }
        .padding(12)
        .frame(width: 384)
        .fixedSize(horizontal: false, vertical: true)
        .background(.ultraThinMaterial)
    }

    private var inlineDiagnosticsCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(store.activeDiagnostics) { item in
                let tint: Color = switch item.severity {
                case .critical: PixmaTheme.dangerRed
                case .warning: PixmaTheme.warnAmber
                case .info: Color.accentColor
                case .ok: PixmaTheme.okGreen
                }
                VStack(alignment: .leading, spacing: 5) {
                    HStack(alignment: .top, spacing: 6) {
                        Image(systemName: item.iconName)
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(tint)
                            .padding(.top, 1)
                        Text(item.title)
                            .font(.system(size: 11.5, weight: .semibold))
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    Text(item.explanation)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if item.primaryAction != nil || item.secondaryAction != nil {
                        FlowLayout(horizontalSpacing: 6, verticalSpacing: 6, alignment: .trailing) {
                            if let secTitle = item.secondaryActionTitle, let sec = item.secondaryAction {
                                Button(secTitle) {
                                    showInlineDiagnostics = false
                                    store.performDiagnosticAction(sec)
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.mini)
                            }
                            if let actTitle = item.primaryActionTitle, let act = item.primaryAction {
                                Button(actTitle) {
                                    showInlineDiagnostics = false
                                    store.performDiagnosticAction(act)
                                }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.mini)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .trailing)
                    }
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(tint.opacity(0.09), in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(tint.opacity(0.22), lineWidth: 0.6))
            }
        }
    }

    // MARK: - 1. Printer Header Card

    private var headerCard: some View {
        GlassCard(padding: 11) {
            HStack(spacing: 11) {
                Group {
                    if let img = store.printerIconImage {
                        Image(nsImage: img)
                            .resizable()
                            .scaledToFit()
                    } else {
                        Image(systemName: "printer.filled.and.paper")
                            .font(.system(size: 24, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(width: 42, height: 42)
                .background(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(Color.primary.opacity(0.05))
                )

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(store.selectedPrinter?.model ?? "Canon MX490 series")
                            .font(.system(size: 13.5, weight: .semibold))
                            .lineLimit(1)
                            .truncationMode(.tail)
                        Spacer(minLength: 4)
                        statusBadge
                            .layoutPriority(1)
                    }

                    HStack(spacing: 5) {
                        Text(store.selectedPrinter?.preferredAddress ?? "Searching LAN…")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Text("·")
                            .foregroundStyle(.tertiary)
                        Text("FW \(store.telemetry.firmwareVersion)")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                        Spacer(minLength: 4)
                        Button {
                            Task { await store.refreshAll(includeExtended: false, userInitiated: true) }
                        } label: {
                            if store.isRefreshing {
                                ProgressView()
                                    .controlSize(.mini)
                                    .scaleEffect(0.75)
                                    .frame(width: 12, height: 12)
                            } else {
                                Image(systemName: "arrow.clockwise")
                                    .font(.system(size: 11, weight: .medium))
                            }
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                        .disabled(store.isRefreshing)
                        .help("Refresh Printer Telemetry")
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private var statusBadge: some View {
        let state = store.telemetry.operationalState
        let (label, color, pulse): (String, Color, Bool) = switch state {
        case .idle:
            store.hasEffectiveAttentionWarning
                ? ("Attention", PixmaTheme.warnAmber, false)
                : (store.blackAndWhiteOnlyMode ? "Ready · B&W" : "Ready", PixmaTheme.okGreen, false)
        case .processing: ("Printing", PixmaTheme.okGreen, true)
        case .stopped: ("Stopped", PixmaTheme.dangerRed, false)
        case .offline: ("Offline", .secondary, false)
        case .unknown: ("Checking", .secondary, false)
        }
        return Button {
            withAnimation(.easeInOut(duration: 0.16)) {
                showInlineDiagnostics.toggle()
            }
        } label: {
            StatusPill(title: label, color: color, pulsing: pulse, interactive: true)
        }
        .buttonStyle(.plain)
        .help("Click to see live status details and quick fixes")
    }

    // MARK: - 2. Ink & Hardware Status Card

    private var inkCard: some View {
        GlassCard(padding: 12) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 6) {
                    Text("INK CARTRIDGES")
                        .font(.system(size: 10, weight: .bold))
                        .tracking(0.7)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                    Spacer(minLength: 4)
                    Group {
                        if let code = store.telemetry.bjnpStatus?.activeSupportCode {
                            Text("Code \(code) · Up \(store.telemetry.formattedUptime)")
                                .foregroundStyle(PixmaTheme.dangerRed)
                        } else if let lan = store.ruiSnapshot?.lan, !lan.ssid.isEmpty {
                            Text("Wi-Fi \(lan.signalStrength)% · Up \(store.telemetry.formattedUptime)")
                                .foregroundStyle(.secondary)
                        } else if let bjnp = store.telemetry.bjnpStatus {
                            Text("Cover \(bjnp.coverState ?? "Closed") · Up \(store.telemetry.formattedUptime)")
                                .foregroundStyle(.secondary)
                        } else {
                            Text("Up \(store.telemetry.formattedUptime)")
                                .foregroundStyle(.secondary)
                        }
                    }
                    .font(.system(size: 10.5))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .minimumScaleFactor(0.9)
                }

                if store.telemetry.cartridges.isEmpty {
                    Text("Waiting for cartridge telemetry…")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 4)
                } else {
                    ForEach(store.telemetry.cartridges) { cart in
                        if cart.isColor && store.blackAndWhiteOnlyMode {
                            VStack(alignment: .leading, spacing: 3) {
                                CartridgeMeterRow(cartridge: cart, compact: true)
                                    .opacity(0.45)
                                Text("Bypassed in B&W Only Mode (keep cartridge installed)")
                                    .font(.system(size: 10))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        } else {
                            CartridgeMeterRow(cartridge: cart, compact: true)
                        }
                    }
                }

                Toggle(isOn: $store.blackAndWhiteOnlyMode) {
                    Text("Black & White Only Mode (PixmaBar + macOS ⌘P)")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .toggleStyle(.switch)
                .controlSize(.mini)
                .padding(.top, 2)

                if let err = store.lastErrorMessage {
                    HStack(alignment: .top, spacing: 5) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 10.5))
                            .padding(.top, 1)
                        Text(err)
                            .font(.system(size: 11))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .foregroundStyle(PixmaTheme.dangerRed)
                    .padding(.top, 2)
                }
            }
        }
    }

    // MARK: - 3. Quick Print & Scan Action Pills

    private var quickActionsRow: some View {
        HStack(spacing: 8) {
            Button {
                store.onOpenStudioWindow?(.print)
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "doc.text.image")
                        .font(.system(size: 12.5, weight: .semibold))
                    Text("Print File…")
                        .font(.system(size: 12.5, weight: .semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.88)
                }
                .padding(.horizontal, 8)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
                .background(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(Color.accentColor.opacity(0.16))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(Color.accentColor.opacity(0.32), lineWidth: 0.75)
                )
            }
            .buttonStyle(.plain)

            Button {
                store.onOpenStudioWindow?(.scan)
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "scanner")
                        .font(.system(size: 12.5, weight: .semibold))
                    Text("Scan Studio")
                        .font(.system(size: 12.5, weight: .semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.88)
                }
                .padding(.horizontal, 8)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
                .background(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(.regularMaterial)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.75)
                )
            }
            .buttonStyle(.plain)
        }
    }

    // MARK: - 4. Recent & Active Jobs

    private var recentJobsCard: some View {
        let combined = store.telemetry.activeJobs + store.telemetry.completedJobs.prefix(3)
        return GlassCard(padding: 11) {
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 6) {
                    Text("RECENT JOBS")
                        .font(.system(size: 10, weight: .bold))
                        .tracking(0.7)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                    Spacer(minLength: 4)
                    if let sc = store.telemetry.scannerCapabilities {
                        Text("Scanner: \(sc.state)")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                }

                if combined.isEmpty {
                    Text("No recent jobs recorded on printer.")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 2)
                } else {
                    ForEach(combined) { job in
                        let jobIcon: String = job.isActive
                            ? "circle.dotted.circle"
                            : (job.isAborted ? "exclamationmark.circle.fill" : (job.isCanceled ? "xmark.circle.fill" : "checkmark.circle.fill"))
                        let jobTint: Color = job.isActive
                            ? Color.accentColor
                            : (job.isAborted ? PixmaTheme.dangerRed : (job.isCanceled ? PixmaTheme.warnAmber : PixmaTheme.okGreen))
                        HStack(spacing: 7) {
                            Image(systemName: jobIcon)
                                .font(.system(size: 11))
                                .foregroundStyle(jobTint)
                            Text(job.name)
                                .font(.system(size: 11.5, weight: .medium))
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer(minLength: 4)
                            if job.isActive {
                                Button("Cancel") {
                                    Task { await store.cancelPrintJob(jobID: job.id) }
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.mini)
                                .fixedSize(horizontal: true, vertical: false)
                                .layoutPriority(1)
                            } else {
                                HStack(spacing: 5) {
                                    if job.isAborted || job.isCanceled {
                                        Text(job.stateDisplayName)
                                            .font(.system(size: 9.5, weight: .semibold))
                                            .foregroundStyle(jobTint)
                                    }
                                    Text(formatRelativeAge(seconds: job.completedAgoSeconds))
                                        .font(.system(size: 10.5))
                                        .foregroundStyle(.secondary)
                                        .monospacedDigit()
                                }
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                                .layoutPriority(1)
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: - 5. Footer Controls + Advanced Mode Toggle

    private var footerBar: some View {
        HStack(spacing: 8) {
            Button {
                store.onOpenStudioWindow?(.overview)
            } label: {
                Label("Open Studio", systemImage: "macwindow")
                    .font(.system(size: 11.5, weight: .medium))
                    .lineLimit(1)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.primary)
            .fixedSize(horizontal: true, vertical: false)

            Spacer(minLength: 4)

            Toggle(isOn: $store.showAdvancedFeatures) {
                Text("Advanced")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .toggleStyle(.switch)
            .controlSize(.mini)
            .fixedSize(horizontal: true, vertical: false)
            .help("Show Advanced Protocol Inspector, Raw Telemetry, and Low-Level Print/Scan Options")

            Divider().frame(height: 12)

            Button {
                store.onOpenSettingsWindow?()
            } label: {
                Image(systemName: "gearshape")
                    .font(.system(size: 12))
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .help("Settings")

            Button {
                NSApplication.shared.terminate(nil)
            } label: {
                Image(systemName: "power")
                    .font(.system(size: 12))
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .help("Quit PixmaBar")
        }
        .padding(.horizontal, 4)
        .padding(.top, 2)
    }
}
