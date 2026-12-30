import SwiftUI
import AppKit
import UniformTypeIdentifiers
import PixmaCore

/// CodexBar-inspired Preferences window.
public struct SettingsView: View {
    @Bindable public var store: PrinterStore
    @State private var manualHostField: String = ""
    @State private var showManualOAuthFields: Bool = false
    @State private var manualClientID: String = ""
    @State private var manualClientSecret: String = ""

    public init(store: PrinterStore) {
        self.store = store
    }

    public var body: some View {
        Form {
            Section("Menu Bar Appearance") {
                Picker("Status Icon Style", selection: $store.menuBarStyle) {
                    ForEach(MenuBarDisplayStyle.allCases) { style in
                        Text(style.rawValue).tag(style)
                    }
                }
                .pickerStyle(.segmented)

                Picker("Active Sync Interval", selection: $store.pollingIntervalSeconds) {
                    Text("Every 5 seconds (Fast)").tag(5)
                    Text("Every 10 seconds").tag(10)
                    Text("Every 15 seconds").tag(15)
                    Text("Every 30 seconds").tag(30)
                    Text("Every 60 seconds").tag(60)
                    Text("Hardware Push + Idle Check Only").tag(0)
                }

                Toggle("Smart Battery Saver (Throttle when hidden / on battery)", isOn: $store.smartBatterySaverEnabled)

                let sched = store.effectiveSyncSchedule
                HStack(spacing: 8) {
                    Text("Current Sync Cadence")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                    Spacer()
                    StatusPill(
                        title: sched.modeLabel,
                        color: store.isLowPowerMode ? PixmaTheme.warnAmber : PixmaTheme.okGreen
                    )
                }
                Text(sched.modeSummary)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Section("Printing Mode") {
                Toggle("Black & White Only Mode (PG-245 Black)", isOn: $store.blackAndWhiteOnlyMode)
                Text("Locks PixmaBar printing and your macOS ⌘P print queue (`Canon_MX490_series`) to Grayscale / Plain Paper, disables Borderless & Photo Paper, and hides empty CL-246 Color alerts. Keep the empty Color cartridge physically installed.")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    Text("macOS ⌘P Queue Default")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                    Spacer()
                    StatusPill(
                        title: store.cupsMonochromeSynced ? "Monochrome (Gray)" : "Color (RGB)",
                        color: store.cupsMonochromeSynced ? PixmaTheme.okGreen : .secondary
                    )
                }
            }

            Section("Experience") {
                Toggle("Show Advanced Features & Protocol Inspector", isOn: $store.showAdvancedFeatures)
                Text("Reveals the Protocol Inspector tab (BJNP BSCCe, IPP Attributes, WSD Print/Fax, Privet JSON, Traffic Log), IPPS :443 toggle, URF/JPEG raster overrides, custom numeric scan coordinates, and CUPS AirPrint tools.")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Section("Google Drive (Direct Scan Upload)") {
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(store.googleDriveSignedIn ? "Connected to Google Drive" : "Not Connected")
                            .font(.system(size: 12.5, weight: .semibold))
                        if let email = store.googleDriveAccountEmail {
                            Text(email)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(.secondary)
                        } else if let preview = store.googleDriveClientIDPreview {
                            Text("OAuth Client: \(preview)")
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(.secondary)
                        } else {
                            Text("Import your Google Cloud Desktop OAuth JSON to enable 1-click uploads.")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                        }
                    }
                    Spacer(minLength: 6)
                    StatusPill(
                        title: store.googleDriveSignedIn ? "Connected" : (store.googleDriveClientConfigured ? "Ready" : "Setup Needed"),
                        color: store.googleDriveSignedIn ? PixmaTheme.okGreen : (store.googleDriveClientConfigured ? PixmaTheme.warnAmber : .secondary)
                    )
                }

                if store.googleDriveHasLegacyKeychainItems {
                    HStack(spacing: 8) {
                        Image(systemName: "key.fill")
                            .foregroundStyle(PixmaTheme.warnAmber)
                        Text("Found existing credentials in legacy macOS Keychain. Migrate once to stop startup password prompts permanently.")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 4)
                        Button("Migrate Once") {
                            _ = store.migrateGoogleDriveFromLegacyKeychain()
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)

                        Button("Clear Old") {
                            store.dismissLegacyGoogleDriveKeychainItems()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                    .padding(8)
                    .background(PixmaTheme.warnAmber.opacity(0.12), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }

                if store.googleDriveSignedIn {
                    HStack(spacing: 8) {
                        Picker("Default Folder", selection: $store.selectedGoogleDriveFolderID) {
                            ForEach(store.googleDriveFolders) { folder in
                                Text(folder.name).tag(folder.id)
                            }
                        }
                        Button {
                            Task { await store.refreshGoogleDriveFolders() }
                        } label: {
                            Image(systemName: "arrow.clockwise")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(store.isLoadingGoogleDriveFolders)
                        .help("Refresh Google Drive folders")
                    }
                }

                HStack(spacing: 8) {
                    Button {
                        openClientSecretImportPanel()
                    } label: {
                        Label(store.googleDriveClientConfigured ? "Replace OAuth JSON…" : "Import OAuth JSON…", systemImage: "key.horizontal")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    if store.googleDriveSignedIn {
                        Button("Sign Out", role: .destructive) {
                            store.signOutGoogleDrive()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    } else {
                        Button {
                            Task { await store.connectGoogleDrive() }
                        } label: {
                            Label(store.isAuthenticatingGoogleDrive ? "Waiting for Browser…" : "Sign in with Google", systemImage: "person.badge.key")
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .disabled(!store.googleDriveClientConfigured || store.isAuthenticatingGoogleDrive)
                    }

                    Spacer()

                    Button(showManualOAuthFields ? "Hide Manual" : "Manual ID") {
                        showManualOAuthFields.toggle()
                    }
                    .buttonStyle(.link)
                    .font(.system(size: 11))
                }

                if showManualOAuthFields {
                    VStack(alignment: .leading, spacing: 6) {
                        TextField("OAuth Client ID (…apps.googleusercontent.com)", text: $manualClientID)
                            .textFieldStyle(.roundedBorder)
                        SecureField("OAuth Client Secret", text: $manualClientSecret)
                            .textFieldStyle(.roundedBorder)
                        HStack {
                            Button("Save Credentials") {
                                if store.saveGoogleDriveClientCredentials(clientID: manualClientID, clientSecret: manualClientSecret) {
                                    manualClientSecret = ""
                                    showManualOAuthFields = false
                                }
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                            .disabled(manualClientID.trimmingCharacters(in: .whitespaces).isEmpty)

                            if store.googleDriveClientConfigured {
                                Button("Remove Credentials", role: .destructive) {
                                    store.clearGoogleDriveClientCredentials()
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                        }
                    }
                }

                if let msg = store.googleDriveStatusMessage {
                    Text(msg)
                        .font(.system(size: 11))
                        .foregroundStyle(store.googleDriveStatusIsError ? PixmaTheme.dangerRed : .secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Section("Printer Connection") {
                if !store.discoveredPrinters.isEmpty {
                    ForEach(store.discoveredPrinters) { p in
                        HStack(spacing: 8) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(p.name)
                                    .font(.system(size: 12.5, weight: .semibold))
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                                Text("\(p.preferredAddress) · \(p.macAddress ?? "Bonjour")")
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                            Spacer(minLength: 6)
                            if store.selectedPrinter?.id == p.id {
                                StatusPill(title: "Active", color: PixmaTheme.okGreen)
                            } else {
                                Button("Use") {
                                    store.selectedPrinter = p
                                    Task { await store.refreshAll(includeExtended: true) }
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .fixedSize(horizontal: true, vertical: false)
                            }
                        }
                    }
                }

                HStack(spacing: 8) {
                    TextField("Manual IP or .local host (e.g. 192.168.1.50)", text: $manualHostField)
                        .textFieldStyle(.roundedBorder)
                        .frame(minWidth: 160)
                    Button("Connect") {
                        store.connectManualHost(manualHostField)
                    }
                    .buttonStyle(.borderedProminent)
                    .fixedSize(horizontal: true, vertical: false)
                    .disabled(manualHostField.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
        .formStyle(.grouped)
        .frame(minWidth: 460, idealWidth: 520, maxWidth: .infinity, minHeight: 380, idealHeight: 460, maxHeight: .infinity)
        .onAppear {
            manualHostField = store.manualHostInput.isEmpty ? (store.selectedPrinter?.preferredAddress ?? "") : store.manualHostInput
            store.reloadGoogleDriveKeychainState()
            if store.googleDriveSignedIn && store.googleDriveFolders.count <= 1 {
                Task { await store.refreshGoogleDriveFolders() }
            }
        }
    }

    private func openClientSecretImportPanel() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.message = "Select the Google Cloud Desktop OAuth client_secret_*.json file"
        if panel.runModal() == .OK, let url = panel.url {
            _ = store.importGoogleDriveClientJSON(url: url)
        }
    }
}
