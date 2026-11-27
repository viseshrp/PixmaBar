import SwiftUI
import PixmaCore

public struct StudioWindowView: View {
    @Bindable public var store: PrinterStore
    @State private var showLiveStreamPopover: Bool = false

    public init(store: PrinterStore) {
        self.store = store
    }

    private var visibleTabs: [StudioTab] {
        store.showAdvancedFeatures ? StudioTab.allCases : [.overview, .print, .scan, .usage, .maintenance]
    }

    public var body: some View {
        NavigationSplitView {
            sidebar
                .navigationSplitViewColumnWidth(min: 185, ideal: 210, max: 245)
        } detail: {
            Group {
                switch store.selectedTab {
                case .overview:
                    OverviewView(store: store)
                case .print:
                    PrintStudioView(store: store)
                case .scan:
                    ScanStudioView(store: store)
                case .usage:
                    UsageStatisticsView(store: store)
                case .maintenance:
                    MaintenanceAndAdminView(store: store)
                case .advanced:
                    if store.showAdvancedFeatures {
                        AdvancedInspectorView(store: store)
                    } else {
                        OverviewView(store: store)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .toolbar {
                ToolbarItemGroup(placement: .automatic) {
                    if store.telemetry.operationalState != .offline && store.selectedPrinter != nil {
                        Button {
                            showLiveStreamPopover.toggle()
                        } label: {
                            StatusPill(
                                title: store.isPushSubscribed ? "LIVE · Push" : "LIVE",
                                color: PixmaTheme.okGreen,
                                pulsing: true,
                                interactive: true
                            )
                        }
                        .buttonStyle(.plain)
                        .help(store.isPushSubscribed
                            ? "WS-Eventing Hardware Push active (\(store.pushEventCount) events) + 2.5s BJNP live stream"
                            : "Live 2.5s BJNP + IPP + Remote UI telemetry stream")
                        .popover(isPresented: $showLiveStreamPopover, arrowEdge: .bottom) {
                            LiveStreamPopoverView(store: store) {
                                showLiveStreamPopover = false
                            }
                        }
                    }

                    Toggle(isOn: $store.showAdvancedFeatures) {
                        Label("Advanced", systemImage: "wrench.and.screwdriver")
                    }
                    .toggleStyle(.button)
                    .help("Toggle Advanced Print, Scan, and Protocol Inspector Features")

                    Button {
                        Task { await store.refreshAll(includeExtended: store.showAdvancedFeatures) }
                    } label: {
                        Label("Refresh", systemImage: "arrow.clockwise")
                    }
                    .disabled(store.isRefreshing)

                    Button {
                        store.onOpenSettingsWindow?()
                    } label: {
                        Label("Settings", systemImage: "gearshape")
                    }
                }
            }
        }
        .frame(minWidth: 720, minHeight: 520)
    }

    private var sidebar: some View {
        VStack(spacing: 0) {
            List(visibleTabs, selection: Binding(
                get: { store.selectedTab },
                set: { if let v = $0 { store.selectedTab = v } }
            )) { tab in
                Label {
                    HStack(spacing: 6) {
                        Text(tab.rawValue)
                            .font(.system(size: 13, weight: .medium))
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        if tab == .scan && !store.scannedPages.isEmpty {
                            Text("\(store.scannedPages.count)")
                                .font(.system(size: 10.5, weight: .semibold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1)
                                .background(Color.accentColor.opacity(0.18), in: Capsule())
                                .fixedSize()
                        }
                    }
                } icon: {
                    Image(systemName: tab.iconName)
                }
                .tag(tab)
            }
            .listStyle(.sidebar)

            Divider()

            // Compact live printer & mini ink status pinned to bottom of sidebar
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Circle()
                        .fill(store.telemetry.operationalState == .offline ? Color.secondary : (store.hasEffectiveAttentionWarning ? PixmaTheme.warnAmber : PixmaTheme.okGreen))
                        .frame(width: 7, height: 7)
                    Text(store.selectedPrinter?.model ?? "Searching…")
                        .font(.system(size: 11.5, weight: .semibold))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }

                if store.discoveredPrinters.count > 1 {
                    Picker("Device", selection: Binding(
                        get: { store.selectedPrinter?.id ?? "" },
                        set: { id in
                            if let p = store.discoveredPrinters.first(where: { $0.id == id }) {
                                store.selectedPrinter = p
                                Task { await store.refreshAll(includeExtended: true) }
                            }
                        }
                    )) {
                        ForEach(store.discoveredPrinters) { p in
                            Text(p.name).tag(p.id)
                        }
                    }
                    .labelsHidden()
                    .controlSize(.small)
                    .frame(maxWidth: .infinity)
                }

                ForEach(store.telemetry.cartridges) { cart in
                    HStack(spacing: 6) {
                        Text(cart.modelPartNumber ?? cart.slotCode)
                            .font(.system(size: 10, weight: .medium, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .frame(width: 44, alignment: .leading)
                        ProgressView(value: Double(cart.levelPercent), total: 100)
                            .tint(cart.isColor ? PixmaTheme.magenta : .primary)
                            .frame(minWidth: 40)
                        Text("\(cart.levelPercent)%")
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(cart.isLow ? PixmaTheme.dangerRed : .secondary)
                            .lineLimit(1)
                            .frame(width: 30, alignment: .trailing)
                    }
                }
            }
            .padding(12)
            .background(Color.primary.opacity(0.025))
        }
    }
}
