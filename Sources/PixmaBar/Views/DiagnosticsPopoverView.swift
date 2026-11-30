import SwiftUI
import PixmaCore

/// Actionable plain-English diagnostics popover shown when clicking any Attention, Status,
/// Warning (`DWS`), or Error badge in PixmaBar. Explains *why* the badge is active and gives
/// one-click deep-links straight to the relevant setting or action.
public struct DiagnosticsPopoverView: View {
    @Bindable public var store: PrinterStore
    public var filterPrefix: String? = nil
    public var onDismiss: (() -> Void)? = nil

    public init(store: PrinterStore, filterPrefix: String? = nil, onDismiss: (() -> Void)? = nil) {
        self.store = store
        self.filterPrefix = filterPrefix
        self.onDismiss = onDismiss
    }

    private var diagnostics: [PrinterDiagnostic] {
        let all = store.activeDiagnostics
        if let prefix = filterPrefix {
            let filtered = all.filter { $0.id.hasPrefix(prefix) }
            if !filtered.isEmpty { return filtered }
        }
        return all
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("Printer Status & Diagnostics", systemImage: "stethoscope")
                    .font(.system(size: 13, weight: .bold))
                    .lineLimit(1)
                Spacer(minLength: 6)
                Button {
                    Task { await store.refreshAll(includeExtended: false) }
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 11.5, weight: .medium))
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help("Re-check Live Status")
            }

            Divider()

            PopoverScrollContainer(maxHeight: 420) {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(diagnostics) { item in
                        diagnosticRow(item)
                    }
                }
            }
        }
        .padding(14)
        .frame(width: 384)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func diagnosticRow(_ item: PrinterDiagnostic) -> some View {
        let tint = severityColor(item.severity)
        return VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .top, spacing: 9) {
                Image(systemName: item.iconName)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(tint)
                    .frame(width: 20)
                    .padding(.top, 1)

                VStack(alignment: .leading, spacing: 3) {
                    Text(item.title)
                        .font(.system(size: 12.5, weight: .semibold))
                        .fixedSize(horizontal: false, vertical: true)
                    if let code = item.code, !code.isEmpty {
                        Text(code)
                            .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                            .foregroundStyle(tint)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Text(item.explanation)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            if item.primaryAction != nil || item.secondaryAction != nil {
                FlowLayout(horizontalSpacing: 8, verticalSpacing: 6, alignment: .trailing) {
                    if let title = item.secondaryActionTitle, let act = item.secondaryAction {
                        Button(title) {
                            onDismiss?()
                            store.performDiagnosticAction(act)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                    if let title = item.primaryActionTitle, let act = item.primaryAction {
                        Button(title) {
                            onDismiss?()
                            store.performDiagnosticAction(act)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
                .padding(.top, 2)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(tint.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(tint.opacity(0.22), lineWidth: 0.75))
    }

    private func severityColor(_ s: DiagnosticSeverity) -> Color {
        switch s {
        case .critical: return PixmaTheme.dangerRed
        case .warning: return PixmaTheme.warnAmber
        case .info: return Color.accentColor
        case .ok: return PixmaTheme.okGreen
        }
    }
}

/// Live streaming diagnostics popover opened by clicking the `LIVE · Push` pill in the toolbar.
public struct LiveStreamPopoverView: View {
    @Bindable public var store: PrinterStore
    public var onDismiss: (() -> Void)? = nil

    public init(store: PrinterStore, onDismiss: (() -> Void)? = nil) {
        self.store = store
        self.onDismiss = onDismiss
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Label("Live Hardware Stream", systemImage: "dot.radiowaves.left.and.right")
                    .font(.system(size: 13, weight: .bold))
                    .lineLimit(1)
                Spacer(minLength: 4)
                StatusPill(
                    title: store.isPushSubscribed ? "Push Active" : "Polling",
                    color: store.isPushSubscribed ? PixmaTheme.okGreen : PixmaTheme.warnAmber,
                    pulsing: store.isPushSubscribed
                )
            }

            Divider()

            let sched = store.effectiveSyncSchedule
            VStack(alignment: .leading, spacing: 5) {
                row("Power Mode", sched.modeLabel)
                row("Power Source", store.isLowPowerMode ? "Low Power Mode" : (store.isOnBattery ? "Battery" : "AC Power"))
                row("WS-Eventing Push", store.isPushSubscribed ? "Subscribed (Print + Scan)" : "Connecting…")
                row("Push Events Received", "\(store.pushEventCount)")
                row("BJNP Heartbeat", sched.bjnpHeartbeatSeconds.map { "Every \($0)s (UDP 8611)" } ?? "Paused")
                row("Full IPP Sync", sched.fullSyncSeconds.map { "Every \($0)s" } ?? "Push / On Open")
                if let last = store.lastLivePulseAt {
                    row("Last Live Update", last.formatted(date: .omitted, time: .standard))
                }
            }

            if let latest = store.lastPushEvent {
                VStack(alignment: .leading, spacing: 2) {
                    Text("LAST HARDWARE PUSH EVENT")
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundStyle(.secondary)
                    Text("\(latest.source): \(latest.action) — \(latest.summary)")
                        .font(.system(size: 11, design: .monospaced))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
            }

            FlowLayout(horizontalSpacing: 8, verticalSpacing: 6, alignment: .trailing) {
                Button("Sync Everything Now") {
                    Task { await store.refreshAll(includeExtended: true) }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button("Open Protocol Log") {
                    onDismiss?()
                    store.performDiagnosticAction(.openInspectorTraffic)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(14)
        .frame(width: 356)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func row(_ k: String, _ v: String) -> some View {
        HStack(spacing: 8) {
            Text(k)
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer(minLength: 4)
            Text(v)
                .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                .lineLimit(1)
                .truncationMode(.tail)
                .layoutPriority(1)
        }
    }
}
