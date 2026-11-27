import SwiftUI
import AppKit
import PixmaCore

/// Complete native SwiftUI replication of the Canon MX490 Remote UI (`/rui/*.cgi`),
/// authenticated via HTTP Basic Auth (`ADMIN`) with macOS Keychain storage.
/// Everyday controls (Wi-Fi, Quiet Mode, Power Save, Custom Settings, Print Head Maintenance)
/// appear cleanly up front; AirPrint, DNS/Proxy, Security/TLS, Firmware, and Cloud Services
/// reveal automatically when the global `Advanced` toggle is enabled.
public struct MaintenanceAndAdminView: View {
    @Bindable public var store: PrinterStore

    @State private var customPasswordInput: String = ""

    // Editable local drafts synced from `store.ruiSnapshot`
    @State private var utilitiesDraft = RUIUtilitiesSettings()
    @State private var airPrintDraft = RUIAirPrintSettings()
    @State private var dnsAuto: Bool = true
    @State private var dnsPrimary: String = ""
    @State private var dnsSecondary: String = ""
    @State private var proxyEnabled: Bool = false
    @State private var proxyAddress: String = ""
    @State private var proxyPort: String = ""
    @State private var proxyAuthEnabled: Bool = false
    @State private var proxyUsername: String = ""
    @State private var proxyPassword: String = ""
    @State private var newAdminPassword: String = ""
    @State private var confirmAdminPassword: String = ""
    @State private var adminScope: String = "RUI_NETTOOL"

    // TLS certificate / CSR sheet state
    @State private var tlsRequestDraft = RUITLSCertRequest()
    @State private var showSelfSignedSheet: Bool = false
    @State private var showCSRSheet: Bool = false

    // Explicit destructive confirmation dialogs
    @State private var showConfirmLANRestart: Bool = false
    @State private var showConfirmDeleteGCP: Bool = false
    @State private var showConfirmDeleteIJCPC: Bool = false
    @State private var showConfirmRemovePassword: Bool = false
    @State private var showConfirmDeleteCert: Bool = false
    @State private var showConfirmFirmwareInstall: Bool = false
    @State private var showStatusDiagnosticsPopover: Bool = false

    public init(store: PrinterStore) {
        self.store = store
    }

    public var body: some View {
        authenticatedContent
            .onAppear {
                syncDraftsFromSnapshot(previous: nil)
                Task { await store.refreshLiveMaintenancePulse(fullIfMissing: true) }
            }
            .onChange(of: store.ruiSnapshot) { oldSnap, _ in
                syncDraftsFromSnapshot(previous: oldSnap)
            }
        .sheet(item: $store.pendingMaintenanceAction) { action in
            maintenanceConfirmationSheet(action)
        }
        .sheet(isPresented: $showSelfSignedSheet) {
            tlsCreationSheet(isCSR: false)
        }
        .sheet(isPresented: $showCSRSheet) {
            tlsCreationSheet(isCSR: true)
        }
        .confirmationDialog("Restart Printer Network Interface?", isPresented: $showConfirmLANRestart) {
            Button("Restart LAN", role: .destructive) {
                Task { await store.restartPrinterLAN() }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The Canon MX490 will briefly disconnect from Wi-Fi (~15 seconds) while restarting its network stack.")
        }
        .confirmationDialog("Remove Google Cloud Print Registration?", isPresented: $showConfirmDeleteGCP) {
            Button("Unregister", role: .destructive) {
                Task { await store.unregisterGoogleCloudPrint() }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Google Cloud Print was retired by Google. Unregistering cleans up the legacy cloud entry stored on the printer.")
        }
        .confirmationDialog("Remove Canon IJ Cloud Printing Center Registration?", isPresented: $showConfirmDeleteIJCPC) {
            Button("Unregister", role: .destructive) {
                Task { await store.unregisterIJCloudPrint() }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Removes this printer's Canon IJ Cloud Printing Center registration.")
        }
        .confirmationDialog("Remove Administrator Password?", isPresented: $showConfirmRemovePassword) {
            Button("Remove Password", role: .destructive) {
                Task { await store.removeAdminPassword() }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Anyone on your local Wi-Fi network will be able to modify printer settings without a password.")
        }
        .confirmationDialog("Delete Custom TLS Certificate?", isPresented: $showConfirmDeleteCert) {
            Button("Delete Certificate", role: .destructive) {
                Task { await store.deleteCustomCertificate() }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Deletes the custom SSL/TLS certificate stored on the MX490 and reverts to the factory self-signed certificate after LAN restart.")
        }
        .confirmationDialog("Install Official Canon Firmware Update?", isPresented: $showConfirmFirmwareInstall) {
            Button("Install Firmware \(store.ruiSnapshot?.firmware.latestVersion ?? "")", role: .destructive) {
                Task { await store.startConfirmedFirmwareUpdate() }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Updating firmware takes several minutes and cannot be rolled back. Do not power off the MX490 or disconnect Wi-Fi during the update.")
        }
    }

    // MARK: - Maintenance & Device Settings Content

    private var authenticatedContent: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    headerBanner

                if store.ruiNeedsCustomPassword {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 10) {
                            customPasswordPromptText
                            Spacer(minLength: 6)
                            customPasswordPromptControls
                        }
                        VStack(alignment: .leading, spacing: 8) {
                            customPasswordPromptText
                            FlowLayout(horizontalSpacing: 8, verticalSpacing: 8) {
                                customPasswordPromptControls
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                    .background(PixmaTheme.warnAmber.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
                }

                if let st = store.ruiSnapshot?.printerStatus, st.requiresPanelAttention {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 10) {
                            lcdNoticeText(st)
                            Spacer(minLength: 6)
                            lcdNoticeButton
                        }
                        VStack(alignment: .leading, spacing: 8) {
                            lcdNoticeText(st)
                            lcdNoticeButton
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                    .background(PixmaTheme.warnAmber.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
                    .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(PixmaTheme.warnAmber.opacity(0.3)))
                }

                if let active = store.activeMaintenanceAction {
                    activeMaintenanceBanner(active)
                }

                if let banner = store.ruiStatusBanner {
                    let isErr = banner.lowercased().contains("error") || banner.lowercased().contains("failed") || banner.lowercased().contains("requires attention")
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: isErr ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                            .foregroundStyle(isErr ? PixmaTheme.dangerRed : PixmaTheme.okGreen)
                            .padding(.top, 1)
                        Text(banner)
                            .font(.system(size: 12, weight: .medium))
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 6)
                        Button { store.ruiStatusBanner = nil } label: { Image(systemName: "xmark") }
                            .buttonStyle(.plain)
                            .foregroundStyle(.secondary)
                    }
                    .padding(10)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
                    .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.primary.opacity(0.08)))
                }

                // Row 1: Wi-Fi / LAN Status + Quiet Mode & Power Save
                AdaptiveTwoColumnLayout(minTwoColumnWidth: 740, horizontalSpacing: 16, verticalSpacing: 16) {
                    wifiAndLANCard
                        .id(MaintenanceSectionAnchor.wifi)
                        .overlay(highlightBorder(for: .wifi))
                    quietAndPowerCard
                        .id(MaintenanceSectionAnchor.quietPower)
                        .overlay(highlightBorder(for: .quietPower))
                }

                // Row 2: Print Head & Roller Maintenance + Custom Print Settings
                AdaptiveTwoColumnLayout(minTwoColumnWidth: 740, horizontalSpacing: 16, verticalSpacing: 16) {
                    maintenanceActionsCard
                        .id(MaintenanceSectionAnchor.maintenanceActions)
                        .overlay(highlightBorder(for: .maintenanceActions))
                    customSettingsCard
                        .id(MaintenanceSectionAnchor.customSettings)
                        .overlay(highlightBorder(for: .customSettings))
                }

                // ADVANCED ADMIN SECTIONS (Hidden behind global Advanced toggle!)
                if store.showAdvancedFeatures {
                    HStack(spacing: 8) {
                        Image(systemName: "wrench.and.screwdriver.fill")
                            .foregroundStyle(Color.accentColor)
                        Text("ADVANCED DEVICE ADMINISTRATION")
                            .font(.system(size: 11, weight: .bold))
                            .tracking(0.8)
                            .foregroundStyle(Color.accentColor)
                        Spacer()
                    }
                    .padding(.top, 8)

                    AdaptiveTwoColumnLayout(minTwoColumnWidth: 740, horizontalSpacing: 16, verticalSpacing: 16) {
                        airPrintCard
                            .id(MaintenanceSectionAnchor.airPrint)
                            .overlay(highlightBorder(for: .airPrint))
                        dnsAndProxyCard
                            .id(MaintenanceSectionAnchor.dnsProxy)
                            .overlay(highlightBorder(for: .dnsProxy))
                    }

                    AdaptiveTwoColumnLayout(minTwoColumnWidth: 740, horizontalSpacing: 16, verticalSpacing: 16) {
                        adminSecurityCard
                            .id(MaintenanceSectionAnchor.security)
                            .overlay(highlightBorder(for: .security))
                        tlsFirmwareAndCloudCard
                            .id(MaintenanceSectionAnchor.firmwareCloud)
                            .overlay(highlightBorder(for: .firmwareCloud))
                    }
                } else {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 8) {
                            advancedHiddenNoticeText
                            Spacer(minLength: 6)
                            advancedHiddenButton
                        }
                        VStack(alignment: .leading, spacing: 8) {
                            advancedHiddenNoticeText
                            advancedHiddenButton
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                    .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 10))
                }
            }
            .padding(20)
        }
        .onAppear {
            if let anchor = store.highlightedMaintenanceSection {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                    withAnimation(.easeInOut(duration: 0.35)) {
                        proxy.scrollTo(anchor, anchor: .center)
                    }
                }
            }
        }
        .onChange(of: store.highlightedMaintenanceSection) { _, anchor in
            guard let anchor else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                withAnimation(.easeInOut(duration: 0.35)) {
                    proxy.scrollTo(anchor, anchor: .center)
                }
            }
        }
        }
    }

    @ViewBuilder
    private func highlightBorder(for anchor: MaintenanceSectionAnchor) -> some View {
        let active = store.highlightedMaintenanceSection == anchor
        RoundedRectangle(cornerRadius: 14, style: .continuous)
            .strokeBorder(Color.accentColor.opacity(active ? 0.85 : 0), lineWidth: 2.2)
            .shadow(color: Color.accentColor.opacity(active ? 0.35 : 0), radius: 8)
            .animation(.easeInOut(duration: 0.25), value: active)
            .allowsHitTesting(false)
    }

    private var customPasswordPromptText: some View {
        HStack(spacing: 8) {
            Image(systemName: "key.fill")
                .foregroundStyle(PixmaTheme.warnAmber)
            Text(store.ruiAuthError ?? "Printer requires a custom ADMIN password.")
                .font(.system(size: 12))
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private var customPasswordPromptControls: some View {
        SecureField("Custom printer password", text: $customPasswordInput)
            .textFieldStyle(.roundedBorder)
            .frame(width: 180)
            .onSubmit {
                Task { await store.applyCustomPrinterPassword(customPasswordInput) }
            }
        Button("Apply") {
            Task { await store.applyCustomPrinterPassword(customPasswordInput) }
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.small)
        .fixedSize(horizontal: true, vertical: false)
        .disabled(customPasswordInput.isEmpty || store.isLoadingRUI)
    }

    private func lcdNoticeText(_ st: RUIPrinterStatus) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(PixmaTheme.warnAmber)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 2) {
                Text("Printer LCD Notice Active (\(st.displayStatus))")
                    .font(.system(size: 12.5, weight: .semibold))
                    .fixedSize(horizontal: false, vertical: true)
                Text("While an LCD notice (`\(st.warningID)`) is pending, Canon firmware may reject settings writes until cleared.")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var lcdNoticeButton: some View {
        Button("Run Firmware Check") {
            Task { await store.checkFirmwareUpdate() }
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .fixedSize(horizontal: true, vertical: false)
    }

    private var advancedHiddenNoticeText: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "info.circle")
                .foregroundStyle(.secondary)
                .padding(.top, 1)
            Text("AirPrint settings, DNS/Proxy, Admin Password, SSL/TLS certificates, Firmware updates, and Cloud services are hidden. Flip the Advanced toggle in the toolbar to manage them.")
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var advancedHiddenButton: some View {
        Button("Enable Advanced") {
            store.showAdvancedFeatures = true
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .fixedSize(horizontal: true, vertical: false)
    }

    private var headerBanner: some View {
        let st = store.ruiSnapshot?.printerStatus ?? RUIPrinterStatus()
        return ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: 12) {
                headerTitleGroup(st)
                Spacer(minLength: 8)
                syncSettingsButton
            }
            VStack(alignment: .leading, spacing: 10) {
                headerTitleGroup(st)
                syncSettingsButton
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func headerTitleGroup(_ st: RUIPrinterStatus) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            FlowLayout(horizontalSpacing: 8, verticalSpacing: 6) {
                Text("Maintenance & Device Settings")
                    .font(.system(size: 18, weight: .bold))
                Button {
                    showStatusDiagnosticsPopover.toggle()
                } label: {
                    StatusPill(
                        title: st.displayStatus,
                        color: st.bstState == 0 ? PixmaTheme.okGreen : (st.requiresPanelAttention ? PixmaTheme.warnAmber : Color.accentColor),
                        pulsing: st.bstState == 2,
                        interactive: true
                    )
                }
                .buttonStyle(.plain)
                .help("Click to inspect live printer status & diagnostics")
                .popover(isPresented: $showStatusDiagnosticsPopover, arrowEdge: .bottom) {
                    DiagnosticsPopoverView(store: store) {
                        showStatusDiagnosticsPopover = false
                    }
                }
            }
            Text("Native Canon MX490 Remote UI control over HTTPS (`ADMIN`)")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var syncSettingsButton: some View {
        Button {
            Task { await store.refreshRemoteUI() }
        } label: {
            HStack(spacing: 6) {
                if store.isLoadingRUI { ProgressView().controlSize(.small) }
                Label("Sync Settings", systemImage: "arrow.clockwise")
            }
        }
        .buttonStyle(.bordered)
        .fixedSize(horizontal: true, vertical: false)
        .disabled(store.isLoadingRUI)
    }

    private func activeMaintenanceBanner(_ action: RUIMaintenanceAction) -> some View {
        GlassCard(padding: 14) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    activeMaintenanceText(action)
                    Spacer(minLength: 8)
                    cancelMaintenanceButton
                }
                VStack(alignment: .leading, spacing: 8) {
                    activeMaintenanceText(action)
                    cancelMaintenanceButton
                }
            }
        }
    }

    private func activeMaintenanceText(_ action: RUIMaintenanceAction) -> some View {
        HStack(alignment: .top, spacing: 10) {
            ProgressView().controlSize(.small).padding(.top, 2)
            VStack(alignment: .leading, spacing: 2) {
                Text("Running: \(action.title)")
                    .font(.system(size: 13, weight: .semibold))
                    .fixedSize(horizontal: false, vertical: true)
                Text("Polling printer status (`get_job_status.cgi`)… Do not power off the MX490.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var cancelMaintenanceButton: some View {
        Button("Cancel Job", role: .destructive) {
            Task { await store.cancelActiveMaintenanceJob() }
        }
        .buttonStyle(.bordered)
        .fixedSize(horizontal: true, vertical: false)
    }

    // MARK: - 1. Wi-Fi & LAN Health Card

    private var wifiAndLANCard: some View {
        let lan = store.ruiSnapshot?.lan ?? RUILANSettings()
        return GlassCard(padding: 16) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Label("Wi-Fi & Network", systemImage: "wifi")
                        .font(.system(size: 13.5, weight: .semibold))
                        .lineLimit(1)
                    Spacer(minLength: 6)
                    Button {
                        store.navigateToMaintenance(section: .dnsProxy)
                    } label: {
                        StatusPill(
                            title: "\(lan.signalStrength)% · \(lan.linkSpeedMbps) Mbps",
                            color: lan.signalStrength >= 60 ? PixmaTheme.okGreen : PixmaTheme.warnAmber,
                            interactive: true
                        )
                    }
                    .buttonStyle(.plain)
                    .help("Jump to DNS & Proxy / Network settings")
                }

                VStack(spacing: 6) {
                    infoRow("SSID", lan.ssid.isEmpty ? "—" : lan.ssid)
                    infoRow("Security", "\(lan.security) (\(lan.communicationMode))")
                    infoRow("Signal / Quality", "\(lan.signalStrength)% / \(lan.linkQuality)%")
                    infoRow("IPv4 Address", "\(lan.ipv4Address) / \(lan.ipv4Mask)")
                    infoRow("Gateway", lan.ipv4Gateway)
                    infoRow("IPv6 Link-Local", "\(lan.ipv6Address)/\(lan.ipv6PrefixLength)")
                    infoRow("MAC Address", lan.macAddress)
                }
            }
        }
    }

    // MARK: - 2. Quiet Mode & Power Save Card

    private var quietAndPowerCard: some View {
        GlassCard(padding: 16) {
            VStack(alignment: .leading, spacing: 12) {
                Label("Quiet Mode & Power", systemImage: "moon.zzz.fill")
                    .font(.system(size: 13.5, weight: .semibold))

                VStack(alignment: .leading, spacing: 10) {
                    LabeledControl("Quiet Mode") {
                        Picker("Quiet Mode", selection: $utilitiesDraft.quietMode) {
                            ForEach(QuietModeOption.allCases) { opt in
                                Text(opt.displayName).tag(opt)
                            }
                        }
                        .pickerStyle(.segmented)
                    }

                    if utilitiesDraft.quietMode == .scheduled {
                        Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 6) {
                            GridRow {
                                Text("Start")
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(.secondary)
                                Stepper("\(String(format: "%02d", utilitiesDraft.quietStartHour))h", value: $utilitiesDraft.quietStartHour, in: 0...23)
                                    .monospacedDigit()
                                    .fixedSize(horizontal: true, vertical: false)
                                Stepper("\(String(format: "%02d", utilitiesDraft.quietStartMinute))m", value: $utilitiesDraft.quietStartMinute, in: 0...59, step: 5)
                                    .monospacedDigit()
                                    .fixedSize(horizontal: true, vertical: false)
                            }
                            GridRow {
                                Text("End")
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(.secondary)
                                Stepper("\(String(format: "%02d", utilitiesDraft.quietEndHour))h", value: $utilitiesDraft.quietEndHour, in: 0...23)
                                    .monospacedDigit()
                                    .fixedSize(horizontal: true, vertical: false)
                                Stepper("\(String(format: "%02d", utilitiesDraft.quietEndMinute))m", value: $utilitiesDraft.quietEndMinute, in: 0...59, step: 5)
                                    .monospacedDigit()
                                    .fixedSize(horizontal: true, vertical: false)
                            }
                        }
                    }

                    HStack(alignment: .center, spacing: 8) {
                        Text("Reduces printer carriage & feed noise.")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 6)
                        Button("Save Quiet Mode") {
                            Task { await store.saveQuietMode(utilitiesDraft) }
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .fixedSize(horizontal: true, vertical: false)
                    }
                }

                Divider()

                VStack(alignment: .leading, spacing: 10) {
                    LabeledControl("Auto Power Off") {
                        Picker("Auto Power Off", selection: $utilitiesDraft.autoPowerOffMinutes) {
                            ForEach(AutoPowerOffMinutes.allCases) { opt in
                                Text(opt.displayName).tag(opt)
                            }
                        }
                    }

                    Toggle(isOn: $utilitiesDraft.autoPowerOn) {
                        Text("Auto Power On (wake when print job arrives)")
                            .font(.system(size: 12))
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    HStack {
                        Spacer()
                        Button("Save Power Settings") {
                            Task { await store.savePowerSave(utilitiesDraft) }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .fixedSize(horizontal: true, vertical: false)
                    }
                }
            }
        }
    }

    // MARK: - 3. Print Head & Roller Maintenance Card

    private var maintenanceActionsCard: some View {
        GlassCard(padding: 16) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Label("Print Head & Paper Maintenance", systemImage: "sparkles")
                        .font(.system(size: 13.5, weight: .semibold))
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Text("Confirms first")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }

                VStack(spacing: 6) {
                    ForEach(RUIMaintenanceAction.allCases) { action in
                        Button {
                            store.pendingMaintenanceAction = action
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: action.iconName)
                                    .frame(width: 18)
                                    .foregroundStyle(action == .deepCleaning ? PixmaTheme.warnAmber : Color.accentColor)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(action.title)
                                        .font(.system(size: 12.5, weight: .medium))
                                        .foregroundStyle(.primary)
                                        .fixedSize(horizontal: false, vertical: true)
                                    Text(action.usesPaper ? "Uses 1 sheet" : "No paper required")
                                        .font(.system(size: 10.5))
                                        .foregroundStyle(.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                Spacer(minLength: 4)
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(.tertiary)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 8))
                        }
                        .buttonStyle(.plain)
                        .disabled(store.activeMaintenanceAction != nil)
                    }
                }
            }
        }
    }

    // MARK: - 4. Custom Print Settings Card

    private var customSettingsCard: some View {
        GlassCard(padding: 16) {
            VStack(alignment: .leading, spacing: 12) {
                Label("Custom Hardware Settings", systemImage: "slider.horizontal.3")
                    .font(.system(size: 13.5, weight: .semibold))

                Toggle(isOn: $utilitiesDraft.preventPaperAbrasion) {
                    Text("Prevent Paper Abrasion (wider head gap)")
                        .font(.system(size: 12.5))
                        .fixedSize(horizontal: false, vertical: true)
                }

                Toggle(isOn: $utilitiesDraft.detectMediaMismatch) {
                    Text("Detect Paper Setting Mismatch")
                        .font(.system(size: 12.5))
                        .fixedSize(horizontal: false, vertical: true)
                }

                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("Ink Drying Wait Time")
                            .font(.system(size: 12.5))
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        Text("Level \(utilitiesDraft.inkDryingWaitLevel) / 5")
                            .font(.system(size: 12, weight: .semibold, design: .monospaced))
                            .foregroundStyle(Color.accentColor)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    Slider(
                        value: Binding(
                            get: { Double(utilitiesDraft.inkDryingWaitLevel) },
                            set: { utilitiesDraft.inkDryingWaitLevel = Int($0.rounded()) }
                        ),
                        in: 1...5,
                        step: 1
                    )
                    HStack {
                        Text("Shorter").font(.system(size: 10)).foregroundStyle(.secondary)
                        Spacer()
                        Text("Longer (reduces smudging)").font(.system(size: 10)).foregroundStyle(.secondary)
                    }
                }

                HStack {
                    Spacer()
                    Button("Save Custom Settings") {
                        Task { await store.saveCustomPrintSettings(utilitiesDraft) }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .fixedSize(horizontal: true, vertical: false)
                }
            }
        }
    }

    // MARK: - 5. ADVANCED: AirPrint Settings

    private var airPrintCard: some View {
        GlassCard(padding: 16) {
            VStack(alignment: .leading, spacing: 10) {
                Label("AirPrint & Bonjour Settings", systemImage: "bonjour")
                    .font(.system(size: 13.5, weight: .semibold))

                Toggle("Enable AirPrint", isOn: $airPrintDraft.airPrintEnabled)
                    .font(.system(size: 12.5))

                LabeledControl("Bonjour Service Name (1–48 ASCII)") {
                    TextField("Canon MX490 series", text: $airPrintDraft.bonjourName)
                        .textFieldStyle(.roundedBorder)
                }

                LabeledControl("Printer Location (0–15 ASCII)") {
                    TextField("Location note", text: $airPrintDraft.locationNote)
                        .textFieldStyle(.roundedBorder)
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text("Geo-Location (Optional DMS & Altitude)")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)

                    Grid(alignment: .leading, horizontalSpacing: 6, verticalSpacing: 6) {
                        GridRow {
                            Text("Lat").font(.system(size: 11)).foregroundStyle(.secondary)
                            Picker("Lat", selection: $airPrintDraft.latNorth) {
                                Text("N").tag(true); Text("S").tag(false)
                            }
                            .labelsHidden()
                            .frame(width: 54)
                            TextField("Deg", value: $airPrintDraft.latDegrees, format: .number)
                                .textFieldStyle(.roundedBorder)
                                .frame(minWidth: 36, maxWidth: .infinity)
                            TextField("Min", value: $airPrintDraft.latMinutes, format: .number)
                                .textFieldStyle(.roundedBorder)
                                .frame(minWidth: 36, maxWidth: .infinity)
                            TextField("Sec", value: $airPrintDraft.latSeconds, format: .number)
                                .textFieldStyle(.roundedBorder)
                                .frame(minWidth: 36, maxWidth: .infinity)
                        }
                        GridRow {
                            Text("Lon").font(.system(size: 11)).foregroundStyle(.secondary)
                            Picker("Lon", selection: $airPrintDraft.lonEast) {
                                Text("E").tag(true); Text("W").tag(false)
                            }
                            .labelsHidden()
                            .frame(width: 54)
                            TextField("Deg", value: $airPrintDraft.lonDegrees, format: .number)
                                .textFieldStyle(.roundedBorder)
                                .frame(minWidth: 36, maxWidth: .infinity)
                            TextField("Min", value: $airPrintDraft.lonMinutes, format: .number)
                                .textFieldStyle(.roundedBorder)
                                .frame(minWidth: 36, maxWidth: .infinity)
                            TextField("Sec", value: $airPrintDraft.lonSeconds, format: .number)
                                .textFieldStyle(.roundedBorder)
                                .frame(minWidth: 36, maxWidth: .infinity)
                        }
                    }

                    HStack(spacing: 8) {
                        Text("Altitude (m)")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                        TextField("Alt", value: $airPrintDraft.altitude, format: .number)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 80)
                        Spacer()
                    }
                }

                HStack {
                    Spacer()
                    Button("Save AirPrint Settings") {
                        Task { await store.saveAirPrintSettings(airPrintDraft) }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .fixedSize(horizontal: true, vertical: false)
                }
            }
        }
    }

    // MARK: - 6. ADVANCED: DNS & HTTP Proxy

    private var dnsAndProxyCard: some View {
        GlassCard(padding: 16) {
            VStack(alignment: .leading, spacing: 10) {
                Label("DNS & HTTP Proxy", systemImage: "network.badge.shield.half.filled")
                    .font(.system(size: 13.5, weight: .semibold))

                Toggle("Automatic DNS (DHCP)", isOn: $dnsAuto)
                    .font(.system(size: 12.5))

                AdaptiveTwoColumnLayout(minTwoColumnWidth: 280, horizontalSpacing: 8, verticalSpacing: 8) {
                    TextField("Primary DNS", text: $dnsPrimary)
                        .textFieldStyle(.roundedBorder)
                        .disabled(dnsAuto)
                    TextField("Secondary DNS", text: $dnsSecondary)
                        .textFieldStyle(.roundedBorder)
                        .disabled(dnsAuto)
                }

                HStack {
                    Spacer()
                    Button("Save DNS") {
                        Task { await store.saveDNSSettings(auto: dnsAuto, primary: dnsPrimary, secondary: dnsSecondary) }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .fixedSize(horizontal: true, vertical: false)
                }

                Divider()

                Toggle("Use HTTP Proxy", isOn: $proxyEnabled)
                    .font(.system(size: 12.5))

                if proxyEnabled {
                    HStack(spacing: 8) {
                        TextField("Proxy Host", text: $proxyAddress)
                            .textFieldStyle(.roundedBorder)
                        TextField("Port", text: $proxyPort)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 72)
                    }
                    Toggle("Proxy Authentication", isOn: $proxyAuthEnabled).font(.system(size: 12))
                    if proxyAuthEnabled {
                        AdaptiveTwoColumnLayout(minTwoColumnWidth: 280, horizontalSpacing: 8, verticalSpacing: 8) {
                            TextField("Username", text: $proxyUsername).textFieldStyle(.roundedBorder)
                            SecureField("Password", text: $proxyPassword).textFieldStyle(.roundedBorder)
                        }
                    }
                }

                HStack {
                    Spacer()
                    Button("Save Proxy") {
                        Task {
                            await store.saveProxySettings(
                                enabled: proxyEnabled, address: proxyAddress, port: proxyPort,
                                authEnabled: proxyAuthEnabled, username: proxyUsername, proxyPassword: proxyPassword
                            )
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .fixedSize(horizontal: true, vertical: false)
                }
            }
        }
    }

    // MARK: - 7. ADVANCED: Administrator Password & SSL/TLS Management

    private var adminSecurityCard: some View {
        let sec = store.ruiSnapshot?.security ?? RUISecurityInfo()
        let cert = sec.tlsCert

        return GlassCard(padding: 16) {
            VStack(alignment: .leading, spacing: 12) {
                Label("Administrator Security & SSL/TLS", systemImage: "shield.lefthalf.filled")
                    .font(.system(size: 13.5, weight: .semibold))

                VStack(alignment: .leading, spacing: 8) {
                    FlowLayout(horizontalSpacing: 8, verticalSpacing: 6) {
                        Text("ADMIN PASSWORD")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(.secondary)
                        StatusPill(
                            title: sec.adminPasswordSet ? "Protected (\(sec.scope))" : "Unprotected",
                            color: sec.adminPasswordSet ? PixmaTheme.okGreen : PixmaTheme.warnAmber
                        )
                    }

                    LabeledControl("Password Scope") {
                        Picker("Scope", selection: $adminScope) {
                            Text("Remote UI & Network Tools").tag("RUI_NETTOOL")
                            Text("Remote UI, Tools & LCD Panel").tag("RUI_NETTOOL_MACHINE")
                        }
                    }

                    AdaptiveTwoColumnLayout(minTwoColumnWidth: 280, horizontalSpacing: 8, verticalSpacing: 8) {
                        SecureField("New password (A-Z, 0-9)", text: $newAdminPassword).textFieldStyle(.roundedBorder)
                        SecureField("Confirm", text: $confirmAdminPassword).textFieldStyle(.roundedBorder)
                    }

                    FlowLayout(horizontalSpacing: 8, verticalSpacing: 8, alignment: .trailing) {
                        if sec.adminPasswordSet {
                            Button("Remove Password", role: .destructive) {
                                showConfirmRemovePassword = true
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                        Button("Update Password") {
                            guard !newAdminPassword.isEmpty && newAdminPassword == confirmAdminPassword else {
                                store.ruiStatusBanner = "Error: Passwords must match and not be empty."
                                return
                            }
                            let pw = newAdminPassword
                            newAdminPassword = ""
                            confirmAdminPassword = ""
                            Task { await store.changeAdminPassword(newPassword: pw, scope: adminScope) }
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .disabled(newAdminPassword.isEmpty || newAdminPassword != confirmAdminPassword)
                    }
                    .frame(maxWidth: .infinity, alignment: .trailing)
                }

                Divider()

                VStack(alignment: .leading, spacing: 8) {
                    Text("SSL/TLS CERTIFICATE MANAGEMENT")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.secondary)

                    VStack(spacing: 4) {
                        infoRow("TLS Subject", cert.subject.isEmpty ? "—" : cert.subject)
                        infoRow("Validity", "\(cert.startDate) → \(cert.endDate)")
                        infoRow("Key / Serial", "\(cert.keyBits)-bit RSA · \(cert.serialNumber)")
                        infoRow("SHA-1", cert.sha1Fingerprint)
                        infoRow("Custom / CSR", "\(cert.hasCustomCert ? "Custom Installed" : "Factory Default") · \(cert.hasCSR ? "CSR Ready" : "No CSR")")
                    }

                    FlowLayout(horizontalSpacing: 8, verticalSpacing: 8) {
                        Button("New Self-Signed…") {
                            tlsRequestDraft = RUITLSCertRequest()
                            showSelfSignedSheet = true
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)

                        Button("Create CSR…") {
                            tlsRequestDraft = RUITLSCertRequest()
                            showCSRSheet = true
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)

                        if cert.hasCSR {
                            Button("Download CSR") {
                                Task { await exportCSRWithSavePanel() }
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }

                        if cert.hasCustomCert {
                            Button("Delete Cert", role: .destructive) {
                                showConfirmDeleteCert = true
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                    }
                }
            }
        }
    }

    // MARK: - 8. ADVANCED: Firmware, Network Tools & Cloud Services

    private var tlsFirmwareAndCloudCard: some View {
        let fw = store.ruiSnapshot?.firmware ?? RUIFirmwareAndNetwork()
        let cloud = store.ruiSnapshot?.cloud ?? RUICloudStatus()

        return GlassCard(padding: 16) {
            VStack(alignment: .leading, spacing: 12) {
                Label("Firmware, LAN & Cloud Services", systemImage: "checkmark.seal")
                    .font(.system(size: 13.5, weight: .semibold))

                VStack(spacing: 6) {
                    infoRow("Installed Firmware", fw.currentVersion)
                    infoRow("Latest on Server", fw.updateAvailable ? "\(fw.latestVersion) (Update Available)" : fw.latestVersion)
                    infoRow("Fax Memory", "\(fw.faxStatus) (\(fw.faxMemoryCount) stored)")
                }

                FlowLayout(horizontalSpacing: 8, verticalSpacing: 8) {
                    Button("Check Canon Server") {
                        Task { await store.checkFirmwareUpdate() }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    if fw.updateAvailable {
                        Button("Install \(fw.latestVersion)…") {
                            showConfirmFirmwareInstall = true
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }
                }

                Divider()

                VStack(alignment: .leading, spacing: 6) {
                    Text("NETWORK & RECOVERY")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.secondary)
                    FlowLayout(horizontalSpacing: 8, verticalSpacing: 8) {
                        Button("Restart LAN") { showConfirmLANRestart = true }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        Button("Error Recovery") {
                            Task { await store.recoverRemoteUIError() }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }

                Divider()

                VStack(alignment: .leading, spacing: 8) {
                    Text("CLOUD REGISTRATIONS")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.secondary)

                    HStack(spacing: 8) {
                        Text("Google Cloud Print (Legacy)")
                            .font(.system(size: 12))
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 4)
                        Text(cloud.googleCloudPrintRegistered ? "Registered" : "Not Registered")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: true, vertical: false)
                        if cloud.googleCloudPrintRegistered {
                            Button("Unregister") { showConfirmDeleteGCP = true }
                                .buttonStyle(.bordered)
                                .controlSize(.mini)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                    }

                    HStack(spacing: 8) {
                        Text("Canon IJ Cloud Printing Center")
                            .font(.system(size: 12))
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 4)
                        Text(cloud.canonIJCloudRegistered ? "Registered" : "Not Registered")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: true, vertical: false)
                        if cloud.canonIJCloudRegistered {
                            Button("Unregister") { showConfirmDeleteIJCPC = true }
                                .buttonStyle(.bordered)
                                .controlSize(.mini)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                    }
                }
            }
        }
    }

    // MARK: - Sheets (Maintenance Confirmation & TLS Certificate / CSR Generator)

    private func maintenanceConfirmationSheet(_ action: RUIMaintenanceAction) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: action.iconName)
                    .font(.system(size: 28))
                    .foregroundStyle(action == .deepCleaning ? PixmaTheme.warnAmber : Color.accentColor)
                VStack(alignment: .leading, spacing: 2) {
                    Text(action.title)
                        .font(.system(size: 16, weight: .bold))
                        .fixedSize(horizontal: false, vertical: true)
                    Text("Confirm physical printer maintenance")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
            }

            Text(action.impactWarning)
                .font(.system(size: 12.5))
                .fixedSize(horizontal: false, vertical: true)
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))

            HStack(spacing: 10) {
                Button("Cancel") {
                    store.pendingMaintenanceAction = nil
                }
                .keyboardShortcut(.cancelAction)
                .fixedSize(horizontal: true, vertical: false)
                Spacer(minLength: 8)
                Button("Start \(action.title)") {
                    store.pendingMaintenanceAction = nil
                    Task { await store.executeConfirmedMaintenance(action) }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .fixedSize(horizontal: true, vertical: false)
            }
        }
        .padding(22)
        .frame(minWidth: 440, idealWidth: 460, maxWidth: 520)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func tlsCreationSheet(isCSR: Bool) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(isCSR ? "Create Certificate Signing Request (CSR)" : "Create Self-Signed TLS Certificate")
                .font(.system(size: 16, weight: .bold))
                .fixedSize(horizontal: false, vertical: true)
            Text("Generated directly on the Canon MX490 hardware. Uses letters, digits, '-' and '.' only.")
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Form {
                TextField("Common Name (CN)", text: $tlsRequestDraft.commonName)
                Picker("Signature Algorithm", selection: $tlsRequestDraft.signatureAlgorithm) {
                    Text("SHA-256").tag(0)
                    Text("SHA-384").tag(1)
                    Text("SHA-512").tag(2)
                }
                Picker("Key Length", selection: $tlsRequestDraft.keyBits) {
                    Text("2048-bit RSA").tag(2048)
                    Text("4096-bit RSA").tag(4096)
                }
                if !isCSR {
                    HStack {
                        Text("Valid From")
                        Spacer()
                        TextField("YYYY", value: $tlsRequestDraft.startYear, format: .number).frame(width: 58)
                        TextField("MM", value: $tlsRequestDraft.startMonth, format: .number).frame(width: 38)
                        TextField("DD", value: $tlsRequestDraft.startDay, format: .number).frame(width: 38)
                    }
                    HStack {
                        Text("Valid Until")
                        Spacer()
                        TextField("YYYY", value: $tlsRequestDraft.endYear, format: .number).frame(width: 58)
                        TextField("MM", value: $tlsRequestDraft.endMonth, format: .number).frame(width: 38)
                        TextField("DD", value: $tlsRequestDraft.endDay, format: .number).frame(width: 38)
                    }
                }
                TextField("Country (2 letters, optional)", text: $tlsRequestDraft.country)
                TextField("State / Province (optional)", text: $tlsRequestDraft.prefecture)
                TextField("City (optional)", text: $tlsRequestDraft.municipality)
                TextField("Organization (optional)", text: $tlsRequestDraft.organization)
                TextField("Org Unit (optional)", text: $tlsRequestDraft.orgUnit)
            }
            .formStyle(.grouped)

            HStack {
                Button("Cancel") {
                    showSelfSignedSheet = false
                    showCSRSheet = false
                }
                .keyboardShortcut(.cancelAction)
                Spacer()
                Button(isCSR ? "Generate CSR" : "Generate Certificate") {
                    let req = tlsRequestDraft
                    showSelfSignedSheet = false
                    showCSRSheet = false
                    Task {
                        if isCSR {
                            await store.createCSR(req)
                        } else {
                            await store.createSelfSignedCertificate(req)
                        }
                    }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(minWidth: 480, idealWidth: 500, minHeight: 420, idealHeight: 520, maxHeight: 620)
    }

    // MARK: - Helpers

    private func exportCSRWithSavePanel() async {
        guard let data = await store.downloadCSRData() else { return }
        let panel = NSSavePanel()
        panel.title = "Save Canon MX490 CSR"
        panel.nameFieldStringValue = "canon-mx490.csr"
        if panel.runModal() == .OK, let url = panel.url {
            try? data.write(to: url)
            store.ruiStatusBanner = "Saved CSR to \(url.lastPathComponent)."
        }
    }

    private func infoRow(_ k: String, _ v: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text(k)
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .frame(width: 110, alignment: .leading)
                .lineLimit(2)
            Text(v)
                .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                .textSelection(.enabled)
                .lineLimit(2)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func syncDraftsFromSnapshot(previous: RUISnapshot?) {
        guard let snap = store.ruiSnapshot else { return }
        if previous == nil || previous?.utilities != snap.utilities {
            utilitiesDraft = snap.utilities
        }
        if previous == nil || previous?.airPrint != snap.airPrint {
            airPrintDraft = snap.airPrint
        }
        if previous == nil || previous?.firmware != snap.firmware {
            dnsAuto = snap.firmware.dnsAuto
            dnsPrimary = snap.firmware.dnsPrimary
            dnsSecondary = snap.firmware.dnsSecondary == "0.0.0.0" ? "" : snap.firmware.dnsSecondary
            proxyEnabled = snap.firmware.proxyEnabled
            proxyAddress = snap.firmware.proxyAddress
            proxyPort = snap.firmware.proxyPort
            proxyAuthEnabled = snap.firmware.proxyAuthEnabled
            proxyUsername = snap.firmware.proxyUsername
        }
        if previous == nil || previous?.security.scope != snap.security.scope {
            adminScope = snap.security.scope
        }
    }
}
