import SwiftUI
import AppKit
import PixmaCore

/// Full protocol diagnostics & hardware utilities view — strictly hidden unless `showAdvancedFeatures == true`.
public struct AdvancedInspectorView: View {
    @Bindable public var store: PrinterStore
    @State private var section: InspectorSection = .bjnp
    @State private var searchQuery: String = ""
    @State private var cupsMessage: String?
    @State private var ippListWidth: CGFloat = 700

    enum InspectorSection: String, CaseIterable, Identifiable {
        case bjnp = "BJNP / BSCCe"
        case ipp = "IPP Attributes"
        case wsd = "WSD & Privet"
        case traffic = "Protocol Log"
        case tools = "Utilities"
        var id: String { rawValue }
    }

    public init(store: PrinterStore) {
        self.store = store
    }

    public var body: some View {
        VStack(spacing: 0) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    sectionPicker
                    Spacer(minLength: 8)
                    deepRefreshButton
                }
                VStack(alignment: .leading, spacing: 8) {
                    sectionPicker
                        .frame(maxWidth: .infinity)
                    HStack {
                        Spacer()
                        deepRefreshButton
                    }
                }
                HStack(spacing: 10) {
                    Picker("Inspector Section", selection: $section) {
                        ForEach(InspectorSection.allCases) { sec in
                            Text(sec.rawValue).tag(sec)
                        }
                    }
                    .labelsHidden()
                    Spacer(minLength: 6)
                    deepRefreshButton
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)

            Divider()

            Group {
                switch section {
                case .bjnp: bjnpView
                case .ipp: ippAttributesView
                case .wsd: wsdAndPrivetView
                case .traffic: protocolLogView
                case .tools: utilitiesView
                }
            }
        }
    }

    private var sectionPicker: some View {
        Picker("Inspector Section", selection: $section) {
            ForEach(InspectorSection.allCases) { sec in
                Text(sec.rawValue).tag(sec)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
    }

    private var deepRefreshButton: some View {
        Button {
            Task { await store.refreshAll(includeExtended: true) }
        } label: {
            Label("Deep Refresh", systemImage: "arrow.clockwise")
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .fixedSize(horizontal: true, vertical: false)
    }

    // MARK: - 1. BJNP / BSCCe Telemetry

    private var bjnpView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if let bjnp = store.telemetry.bjnpStatus {
                    GlassCard(padding: 14) {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("CANON BJNP UDP :8611 (CMD 0x20 GET_STATUS)")
                                .font(.system(size: 10.5, weight: .bold))
                                .tracking(0.6)
                                .foregroundStyle(.secondary)
                            FlowLayout(horizontalSpacing: 18, verticalSpacing: 10) {
                                kvBadge("IVEC Status", bjnp.status)
                                kvBadge("Detail", bjnp.statusDetail.isEmpty ? "—" : bjnp.statusDetail)
                                kvBadge("Warning (DWS)", bjnp.warningCode ?? "None")
                                kvBadge("Cover (DOC)", bjnp.coverState ?? "—")
                                kvBadge("Input Bin", bjnp.inputBin ?? "—")
                            }
                        }
                    }

                    GlassCard(padding: 14) {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("PARSED BSCCe FIELDS (\(bjnp.bscceFields.count))")
                                .font(.system(size: 10.5, weight: .bold))
                                .tracking(0.6)
                                .foregroundStyle(.secondary)

                            ForEach(bjnp.bscceFields.keys.sorted(), id: \.self) { key in
                                HStack(alignment: .top, spacing: 10) {
                                    Text(key)
                                        .font(.system(size: 11.5, weight: .bold, design: .monospaced))
                                        .frame(width: 60, alignment: .leading)
                                        .foregroundStyle(Color.accentColor)
                                    Text(bjnp.bscceFields[key] ?? "")
                                        .font(.system(size: 11.5, design: .monospaced))
                                        .textSelection(.enabled)
                                        .fixedSize(horizontal: false, vertical: true)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                }
                                Divider()
                            }
                        }
                    }

                    GlassCard(padding: 14) {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("RAW IVEC XML")
                                .font(.system(size: 10.5, weight: .bold))
                                .tracking(0.6)
                                .foregroundStyle(.secondary)
                            CodeScrollBlock(bjnp.rawXML, fontSize: 10.5, maxHeight: 260)
                        }
                    }
                } else {
                    Text("No BJNP status snapshot yet. Click Deep Refresh.")
                        .foregroundStyle(.secondary)
                        .padding(24)
                }
            }
            .padding(18)
        }
    }

    // MARK: - 2. Searchable IPP Attributes

    private var ippAttributesView: some View {
        let keys = store.telemetry.rawIPPAttributes.keys.sorted().filter { k in
            searchQuery.isEmpty
                || k.localizedCaseInsensitiveContains(searchQuery)
                || (store.telemetry.rawIPPAttributes[k]?.localizedCaseInsensitiveContains(searchQuery) ?? false)
        }
        return VStack(spacing: 0) {
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Filter \(store.telemetry.rawIPPAttributes.count) IPP attributes…", text: $searchQuery)
                    .textFieldStyle(.plain)
                if !searchQuery.isEmpty {
                    Button { searchQuery = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .background(Color.primary.opacity(0.04))

            Divider()

            List(keys, id: \.self) { key in
                Group {
                    if ippListWidth >= 560 {
                        HStack(alignment: .top, spacing: 12) {
                            Text(key)
                                .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                                .frame(width: min(230, max(150, ippListWidth * 0.35)), alignment: .leading)
                                .fixedSize(horizontal: false, vertical: true)
                                .textSelection(.enabled)
                            Text(store.telemetry.rawIPPAttributes[key] ?? "")
                                .font(.system(size: 11.5, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .textSelection(.enabled)
                        }
                    } else {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(key)
                                .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                                .fixedSize(horizontal: false, vertical: true)
                                .textSelection(.enabled)
                            Text(store.telemetry.rawIPPAttributes[key] ?? "")
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                                .textSelection(.enabled)
                        }
                    }
                }
                .padding(.vertical, 3)
            }
            .listStyle(.inset)
            .onGeometryChange(for: CGFloat.self) { proxy in
                proxy.size.width
            } action: { newWidth in
                if newWidth > 0 && abs(newWidth - ippListWidth) > 4 {
                    ippListWidth = newWidth
                }
            }
        }
    }

    // MARK: - 3. WSD Print v2.0, WSD Fax & Privet JSON

    private var wsdAndPrivetView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                GlassCard(padding: 14) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("RESOLVED WSD ENDPOINTS")
                            .font(.system(size: 10.5, weight: .bold))
                            .tracking(0.6)
                            .foregroundStyle(.secondary)
                        endpointRow("Metadata", store.selectedPrinter?.wsdMetadataURL ?? "—")
                        endpointRow("WSD Scan", store.selectedPrinter?.effectiveWSDScanURL.absoluteString ?? "—")
                        endpointRow("WSD Print v2.0", store.selectedPrinter?.effectiveWSDPrintURL.absoluteString ?? "—")
                        endpointRow("WSD Fax", "\(store.selectedPrinter?.effectiveWSDFaxURL.absoluteString ?? "—") (\(store.telemetry.wsdFaxState ?? "Not queried"))")
                    }
                }

                if let privetInfo = store.telemetry.privetInfoJSON {
                    GlassCard(padding: 14) {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("PRIVET /privet/info JSON")
                                .font(.system(size: 10.5, weight: .bold))
                                .tracking(0.6)
                                .foregroundStyle(.secondary)
                            CodeScrollBlock(privetInfo, fontSize: 10.5, maxHeight: 260)
                        }
                    }
                }

                if let pdc = store.telemetry.wsdPrintCapabilitiesXML {
                    GlassCard(padding: 14) {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("WSD PRINT v2.0 PrintDeviceCapabilities XML")
                                .font(.system(size: 10.5, weight: .bold))
                                .tracking(0.6)
                                .foregroundStyle(.secondary)
                            CodeScrollBlock(pdc, fontSize: 10, maxHeight: 300)
                        }
                    }
                }
            }
            .padding(18)
        }
    }

    // MARK: - 4. Live Network Protocol Log

    private var protocolLogView: some View {
        VStack(spacing: 0) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) {
                    protocolLogStatusInfo
                    Spacer(minLength: 8)
                    clearLogButton
                }
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        protocolLogStatusInfo
                        Spacer(minLength: 4)
                    }
                    HStack {
                        Spacer()
                        clearLogButton
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)

            Divider()

            List(store.protocolLogs) { entry in
                HStack(spacing: 10) {
                    Text(entry.kind.rawValue)
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(protocolColor(entry.kind).opacity(0.16), in: RoundedRectangle(cornerRadius: 4))
                        .foregroundStyle(protocolColor(entry.kind))
                        .frame(width: 58)

                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(entry.operation)
                                .font(.system(size: 11.5, weight: .semibold))
                                .lineLimit(1)
                                .truncationMode(.tail)
                            Text(entry.statusText)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(entry.isError ? PixmaTheme.dangerRed : PixmaTheme.okGreen)
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                        Text("\(entry.endpoint) \(entry.details.isEmpty ? "" : "· \(entry.details)")")
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }

                    Spacer(minLength: 6)

                    Text("\(entry.durationMs) ms")
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(.tertiary)
                        .monospacedDigit()
                        .fixedSize(horizontal: true, vertical: false)
                }
                .padding(.vertical, 2)
            }
            .listStyle(.inset)
        }
    }

    @ViewBuilder
    private var protocolLogStatusInfo: some View {
        StatusPill(
            title: store.isPushSubscribed ? "WSD Push Active (\(store.pushEventCount) events)" : "WSD Push Connecting",
            color: store.isPushSubscribed ? PixmaTheme.okGreen : .secondary,
            pulsing: store.isPushSubscribed
        )
        Text("\(store.protocolLogs.count) protocol exchanges captured")
            .font(.system(size: 11.5))
            .foregroundStyle(.secondary)
            .lineLimit(1)
    }

    private var clearLogButton: some View {
        Button("Clear Log") {
            Task { await store.clearProtocolLogs() }
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .fixedSize(horizontal: true, vertical: false)
    }

    // MARK: - 5. Hardware & System Utilities

    private var utilitiesView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                GlassCard(padding: 16) {
                    VStack(alignment: .leading, spacing: 10) {
                        Label("Identify Printer (IPP Identify-Printer)", systemImage: "light.beacon.max")
                            .font(.system(size: 13, weight: .semibold))
                        Text("Sends an IPP Identify-Printer request to locate the physical Canon MX490 on your network.")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        FlowLayout(horizontalSpacing: 10, verticalSpacing: 8) {
                            Button {
                                Task { await store.identifyPrinter(action: "flash") }
                            } label: { Label("Flash LED", systemImage: "flashlight.on.fill") }
                            .buttonStyle(.bordered)

                            Button {
                                Task { await store.identifyPrinter(action: "sound") }
                            } label: { Label("Play Beep", systemImage: "speaker.wave.2.fill") }
                            .buttonStyle(.bordered)
                        }
                    }
                }

                GlassCard(padding: 16) {
                    VStack(alignment: .leading, spacing: 10) {
                        Label("Canon Remote Web UI (Admin)", systemImage: "globe")
                            .font(.system(size: 13, weight: .semibold))
                        Text("Opens https://\(store.selectedPrinter?.preferredAddress ?? "192.168.1.50")/rui/index.html in your default browser (Basic Auth username: ADMIN).")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Button("Open Remote UI in Browser") {
                            if let url = store.selectedPrinter?.remoteUIURL {
                                NSWorkspace.shared.open(url)
                            }
                        }
                        .buttonStyle(.bordered)
                    }
                }

                GlassCard(padding: 16) {
                    VStack(alignment: .leading, spacing: 10) {
                        Label("macOS CUPS System Queue Bridge", systemImage: "printer.dotmatrix")
                            .font(.system(size: 13, weight: .semibold))
                        if let q = store.cupsQueueInfo {
                            Text("Registered queue: \(q.queueName)")
                                .font(.system(size: 12, weight: .medium, design: .monospaced))
                                .foregroundStyle(PixmaTheme.okGreen)
                                .fixedSize(horizontal: false, vertical: true)
                            Text(q.deviceURI)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                                .textSelection(.enabled)
                        } else {
                            Text("No Canon CUPS queue detected for system-wide ⌘P printing.")
                                .font(.system(size: 11.5))
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        VStack(alignment: .leading, spacing: 6) {
                            Button("Register / Repair AirPrint Queue (lpadmin -m everywhere)") {
                                cupsMessage = store.registerAirPrintQueue()
                            }
                            .buttonStyle(.bordered)
                            if let msg = cupsMessage {
                                Text(msg)
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                }
            }
            .padding(18)
        }
    }

    private func kvBadge(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1)
            Text(value).font(.system(size: 12, weight: .semibold, design: .monospaced)).lineLimit(1)
        }
    }

    private func endpointRow(_ label: String, _ url: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text(label)
                .font(.system(size: 11.5, weight: .semibold))
                .frame(width: 106, alignment: .leading)
            Text(url)
                .font(.system(size: 11.5, design: .monospaced))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
        }
    }

    private func protocolColor(_ k: ProtocolKind) -> Color {
        switch k {
        case .ipp, .ipps: return .blue
        case .bjnp: return PixmaTheme.canonRed
        case .wsd: return .purple
        case .privet: return .teal
        case .mdns: return .orange
        case .http, .cups: return .secondary
        }
    }
}
