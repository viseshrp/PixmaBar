import SwiftUI
import Charts
import AppKit
import UniformTypeIdentifiers
import PixmaCore

/// Rich native macOS Swift Charts analytics dashboard showing temporal ink levels,
/// Color vs. Black & White print volume and estimated ink consumption over time,
/// distribution donut, day-of-week cadence, app/paper breakdowns, Wi-Fi stability, and exportable ledger.
public struct UsageStatisticsView: View {
    @Bindable public var store: PrinterStore

    @State private var range: UsageTimeRange = .days30
    @State private var colorFilter: UsageColorFilter = .all
    @State private var volumeMetric: VolumeMetric = .pages
    @State private var ledgerFilter: LedgerFilter = .all
    @State private var ledgerSearch: String = ""
    @State private var hoveredInkSample: InkTelemetrySample?
    @State private var hoveredVolumeDate: Date?
    @State private var showClearHistoryConfirm: Bool = false
    @State private var statusBanner: String?

    enum VolumeMetric: String, CaseIterable, Identifiable {
        case pages = "Pages"
        case inkBurn = "Est. Ink %"
        case dataMB = "Data (MB)"
        var id: String { rawValue }
    }

    enum LedgerFilter: String, CaseIterable, Identifiable {
        case all = "All"
        case bwPrints = "B&W Prints"
        case colorPrints = "Color Prints"
        case scans = "Scans"
        case maintenance = "Maintenance"
        var id: String { rawValue }
    }

    public init(store: PrinterStore) {
        self.store = store
    }

    private var stats: UsageAnalyticsSnapshot {
        store.usageAnalytics(range: range, colorFilter: colorFilter)
    }

    private var blackChartColor: Color {
        Color(red: 0.25, green: 0.30, blue: 0.42)
    }

    private var colorChartColor: Color {
        PixmaTheme.magenta
    }

    public var body: some View {
        let s = stats
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                headerBar(s)

                if let banner = statusBanner {
                    HStack(spacing: 8) {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(PixmaTheme.okGreen)
                        Text(banner)
                            .font(.system(size: 12, weight: .medium))
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 6)
                        Button { statusBanner = nil } label: { Image(systemName: "xmark") }
                            .buttonStyle(.plain)
                            .foregroundStyle(.secondary)
                    }
                    .padding(10)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
                    .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.primary.opacity(0.08)))
                }

                // 1. Responsive 4-Card KPI Strip (4-col wide -> 2x2 medium -> 1x4 narrow)
                kpiStrip(s)

                // 2. Hero Temporal Chart 1: Cartridge Ink Levels Over Time (Black PG-245 + Color CL-246)
                inkLevelsOverTimeCard(s)

                // 3. Hero Temporal Chart 2: Print Volume & Ink Consumption Over Time (Color vs. B&W)
                volumeOverTimeCard(s)

                // 4. Visual Distribution Donut + Cadence & Sources
                AdaptiveTwoColumnLayout(minTwoColumnWidth: 680, horizontalSpacing: 16, verticalSpacing: 16) {
                    colorSplitDonutCard(s)
                    cadenceAndSourcesCard(s)
                }

                // 5. Hardware Health: Scanning, Maintenance & Wi-Fi Signal Over Time
                AdaptiveTwoColumnLayout(minTwoColumnWidth: 680, horizontalSpacing: 16, verticalSpacing: 16) {
                    scansAndMaintenanceCard(s)
                    wifiAndInkProjectionCard(s)
                }

                // 6. Searchable, Filterable Activity Ledger
                activityLedgerCard(s)
            }
            .padding(20)
        }
        .onAppear {
            store.recordCurrentTelemetrySample(force: store.usageDatabase.inkSamples.isEmpty)
            Task { await store.syncCUPSJobHistory() }
        }
        .confirmationDialog("Clear Recorded Usage History?", isPresented: $showClearHistoryConfirm) {
            Button("Clear History", role: .destructive) {
                store.clearUsageHistory()
                statusBanner = "Cleared local usage history. Live recording continues."
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Removes saved ink samples, scan logs, and maintenance records from PixmaBar. Historical macOS CUPS jobs can still be re-imported via Sync History.")
        }
    }

    // MARK: - Header & Controls

    private func headerBar(_ s: UsageAnalyticsSnapshot) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: 12) {
                headerTitle(s)
                Spacer(minLength: 8)
                headerControls
            }
            VStack(alignment: .leading, spacing: 10) {
                headerTitle(s)
                FlowLayout(horizontalSpacing: 8, verticalSpacing: 8) {
                    headerControls
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func headerTitle(_ s: UsageAnalyticsSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            FlowLayout(horizontalSpacing: 8, verticalSpacing: 6) {
                Text("Usage & Ink Analytics")
                    .font(.system(size: 18, weight: .bold))
                StatusPill(
                    title: store.blackAndWhiteOnlyMode ? "Live · B&W Only" : "Live Recording",
                    color: PixmaTheme.okGreen,
                    pulsing: store.telemetry.operationalState != .offline
                )
            }
            Text("\(s.totalJobsAll) print job\(s.totalJobsAll == 1 ? "" : "s") · \(max(1, s.sampleCountInRange)) telemetry sample\(s.sampleCountInRange == 1 ? "" : "s") · \(range.fullLabel)")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private var headerControls: some View {
        Picker("Time Range", selection: $range) {
            ForEach(UsageTimeRange.allCases) { r in
                Text(r.rawValue).tag(r)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .frame(width: 196)

        Picker("Color Mode Filter", selection: $colorFilter) {
            ForEach(UsageColorFilter.allCases) { f in
                Text(f.rawValue).tag(f)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .frame(width: 210)

        Menu {
            Button {
                Task {
                    await store.syncCUPSJobHistory()
                    store.recordCurrentTelemetrySample(force: true)
                    statusBanner = "Synced macOS CUPS print history and captured a fresh ink snapshot."
                }
            } label: {
                Label("Sync History & Sample Now", systemImage: "arrow.clockwise")
            }

            Divider()

            Button {
                exportCSVWithSavePanel()
            } label: {
                Label("Export CSV…", systemImage: "tablecells")
            }

            Button {
                exportJSONWithSavePanel()
            } label: {
                Label("Export JSON…", systemImage: "curlybraces")
            }

            Divider()

            Button(role: .destructive) {
                showClearHistoryConfirm = true
            } label: {
                Label("Clear Usage History…", systemImage: "trash")
            }
        } label: {
            Label("Actions", systemImage: "ellipsis.circle")
        }
        .menuStyle(.borderlessButton)
        .fixedSize(horizontal: true, vertical: false)
    }

    // MARK: - 1. 4-Card KPI Strip

    private func kpiStrip(_ s: UsageAnalyticsSnapshot) -> some View {
        AdaptiveTwoColumnLayout(minTwoColumnWidth: 740, horizontalSpacing: 14, verticalSpacing: 14) {
            AdaptiveTwoColumnLayout(minTwoColumnWidth: 330, horizontalSpacing: 14, verticalSpacing: 14) {
                kpiPagesCard(s)
                kpiBlackInkCard(s)
            }
            AdaptiveTwoColumnLayout(minTwoColumnWidth: 330, horizontalSpacing: 14, verticalSpacing: 14) {
                kpiColorInkCard(s)
                kpiActivityCard(s)
            }
        }
    }

    private func kpiPagesCard(_ s: UsageAnalyticsSnapshot) -> some View {
        GlassCard(padding: 14) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "doc.on.doc.fill")
                        .font(.system(size: 11.5))
                        .foregroundStyle(Color.accentColor)
                    Text("PAGES PRINTED")
                        .font(.system(size: 10, weight: .bold))
                        .tracking(0.6)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Text("\(s.totalJobsAll) jobs")
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: true, vertical: false)
                }

                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("\(s.filteredPages)")
                        .font(.system(size: 28, weight: .bold, design: .rounded))
                        .monospacedDigit()
                    if s.totalPagesAll > 0 {
                        Text(String(format: "%.0f%% B&W", s.bwSharePercent))
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(PixmaTheme.okGreen)
                            .lineLimit(1)
                    }
                }

                // Mini B&W vs Color ratio bar
                GeometryReader { g in
                    let total = max(1, s.totalPagesAll)
                    let bwFrac = CGFloat(s.bwPages) / CGFloat(total)
                    let clFrac = CGFloat(s.colorPages) / CGFloat(total)
                    HStack(spacing: 2) {
                        if s.bwPages > 0 {
                            Capsule(style: .continuous)
                                .fill(blackChartColor)
                                .frame(width: max(4, (g.size.width - (s.colorPages > 0 ? 2 : 0)) * bwFrac))
                        }
                        if s.colorPages > 0 {
                            Capsule(style: .continuous)
                                .fill(PixmaTheme.triColorGradient)
                                .frame(width: max(4, (g.size.width - (s.bwPages > 0 ? 2 : 0)) * clFrac))
                        }
                        if s.totalPagesAll == 0 {
                            Capsule(style: .continuous)
                                .fill(Color.primary.opacity(0.08))
                        }
                    }
                }
                .frame(height: 5)

                Text("\(s.bwPages) B&W · \(s.colorPages) Color")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
    }

    private func kpiBlackInkCard(_ s: UsageAnalyticsSnapshot) -> some View {
        let model = store.telemetry.blackCartridge?.modelPartNumber ?? "PG-245"
        let isLow = s.currentBlackPercent <= 15
        return GlassCard(padding: 14) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Circle().fill(Color.primary.opacity(0.85)).frame(width: 8, height: 8)
                    Text("BLACK INK (\(model))")
                        .font(.system(size: 10, weight: .bold))
                        .tracking(0.6)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    if s.blackDeltaInRange > 0 {
                        Text("-\(s.blackDeltaInRange)%")
                            .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                            .foregroundStyle(PixmaTheme.warnAmber)
                            .fixedSize(horizontal: true, vertical: false)
                    } else if s.estimatedBlackInkUsedInRange > 0.05 {
                        Text(String(format: "~%.1f%%", s.estimatedBlackInkUsedInRange))
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                }

                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("\(s.currentBlackPercent)%")
                        .font(.system(size: 28, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(isLow ? PixmaTheme.dangerRed : .primary)
                    Text("~\(s.estimatedBlackPagesRemaining)p left")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                ProgressView(value: Double(s.currentBlackPercent), total: 100)
                    .tint(isLow ? PixmaTheme.dangerRed : blackChartColor)

                Text(blackBurnCaption(s))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        }
    }

    private func blackBurnCaption(_ s: UsageAnalyticsSnapshot) -> String {
        if let days = s.estimatedBlackDaysRemaining, let rate = s.blackBurnRatePerWeek {
            return String(format: "%.1f%%/wk · ~%dd remaining", rate, days)
        }
        if s.estimatedBlackInkUsedInRange > 0.05 {
            return String(format: "Est. %.1f%% used in %@", s.estimatedBlackInkUsedInRange, range.rawValue)
        }
        return "PG-245 yield est. (~180p full)"
    }

    private func kpiColorInkCard(_ s: UsageAnalyticsSnapshot) -> some View {
        let model = store.telemetry.colorCartridge?.modelPartNumber ?? "CL-246"
        let bypassed = store.blackAndWhiteOnlyMode
        return GlassCard(padding: 14) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    HStack(spacing: -2.5) {
                        Circle().fill(PixmaTheme.cyan).frame(width: 7.5, height: 7.5)
                        Circle().fill(PixmaTheme.magenta).frame(width: 7.5, height: 7.5)
                        Circle().fill(PixmaTheme.yellow).frame(width: 7.5, height: 7.5)
                    }
                    .fixedSize()
                    Text("COLOR INK (\(model))")
                        .font(.system(size: 10, weight: .bold))
                        .tracking(0.6)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    if bypassed {
                        Text("Bypassed")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(PixmaTheme.okGreen)
                            .fixedSize(horizontal: true, vertical: false)
                    } else if s.colorDeltaInRange > 0 {
                        Text("-\(s.colorDeltaInRange)%")
                            .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                            .foregroundStyle(PixmaTheme.warnAmber)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                }

                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("\(s.currentColorPercent)%")
                        .font(.system(size: 28, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(bypassed ? .secondary : (s.currentColorPercent <= 15 ? PixmaTheme.warnAmber : .primary))
                    Text(bypassed ? "B&W Only" : "~\(s.estimatedColorPagesRemaining)p left")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(bypassed ? PixmaTheme.okGreen : .secondary)
                        .lineLimit(1)
                }

                GeometryReader { g in
                    let frac = CGFloat(max(0, min(100, s.currentColorPercent))) / 100.0
                    ZStack(alignment: .leading) {
                        Capsule(style: .continuous).fill(Color.primary.opacity(0.09))
                        if frac > 0 {
                            Capsule(style: .continuous)
                                .fill(PixmaTheme.triColorGradient)
                                .frame(width: max(5, g.size.width * frac))
                        }
                    }
                }
                .frame(height: 5)
                .opacity(bypassed ? 0.5 : 1.0)

                Text(colorBurnCaption(s, bypassed: bypassed))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        }
    }

    private func colorBurnCaption(_ s: UsageAnalyticsSnapshot, bypassed: Bool) -> String {
        if bypassed {
            return "Color ink saved · keep cartridge installed"
        }
        if let days = s.estimatedColorDaysRemaining, let rate = s.colorBurnRatePerWeek {
            return String(format: "%.1f%%/wk · ~%dd remaining", rate, days)
        }
        if s.estimatedColorInkUsedInRange > 0.05 {
            return String(format: "Est. %.1f%% used in %@", s.estimatedColorInkUsedInRange, range.rawValue)
        }
        return s.currentColorPercent == 0 ? "Empty · switch to B&W or replace" : "CL-246 yield est. (~180p full)"
    }

    private func kpiActivityCard(_ s: UsageAnalyticsSnapshot) -> some View {
        GlassCard(padding: 14) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "waveform.path.ecg")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.teal)
                    Text("SCANS & EFFICIENCY")
                        .font(.system(size: 10, weight: .bold))
                        .tracking(0.6)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Text(String(format: "%.1f MB", s.totalPayloadMB))
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: true, vertical: false)
                }

                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(s.averageJobDurationSeconds > 0 ? "\(Int(s.averageJobDurationSeconds.rounded()))s" : "—")
                        .font(.system(size: 28, weight: .bold, design: .rounded))
                        .monospacedDigit()
                    Text("avg print time")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                HStack(spacing: 10) {
                    Label("\(s.totalScannedPages) scanned", systemImage: "scanner")
                    Label("\(s.maintenanceInRange.count) maint", systemImage: "sparkles")
                }
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .lineLimit(1)

                Text("Printer uptime: \(store.telemetry.formattedUptime)")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
    }

    // MARK: - 2. Temporal Chart 1: Ink Levels Over Time (Black + Color)

    private func inkLevelsOverTimeCard(_ s: UsageAnalyticsSnapshot) -> some View {
        GlassCard(padding: 16) {
            VStack(alignment: .leading, spacing: 12) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) {
                        inkChartHeaderTitle(s)
                        Spacer(minLength: 8)
                        inkChartLegend(s)
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        inkChartHeaderTitle(s)
                        FlowLayout(horizontalSpacing: 12, verticalSpacing: 6) {
                            inkChartLegend(s)
                        }
                    }
                }

                if s.inkTimeline.isEmpty {
                    emptyChartPlaceholder("Connect to your Canon MX490 to begin recording live Black & Color ink curves.")
                } else {
                    Chart {
                        // 15% low-ink threshold guide
                        RuleMark(y: .value("Low Ink", 15))
                            .lineStyle(StrokeStyle(lineWidth: 1, dash: [5, 4]))
                            .foregroundStyle(PixmaTheme.warnAmber.opacity(0.65))
                            .annotation(position: .top, alignment: .trailing) {
                                Text("15% Low")
                                    .font(.system(size: 9.5, weight: .semibold))
                                    .foregroundStyle(PixmaTheme.warnAmber)
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .background(.regularMaterial, in: Capsule())
                            }

                        ForEach(s.inkTimeline) { pt in
                            AreaMark(
                                x: .value("Time", pt.timestamp),
                                y: .value("Ink %", pt.levelPercent),
                                series: .value("Cartridge", pt.series)
                            )
                            .interpolationMethod(.monotone)
                            .foregroundStyle(
                                LinearGradient(
                                    colors: [
                                        (pt.isColor ? colorChartColor : blackChartColor).opacity(0.22),
                                        (pt.isColor ? colorChartColor : blackChartColor).opacity(0.01),
                                    ],
                                    startPoint: .top,
                                    endPoint: .bottom
                                )
                            )

                            LineMark(
                                x: .value("Time", pt.timestamp),
                                y: .value("Ink %", pt.levelPercent),
                                series: .value("Cartridge", pt.series)
                            )
                            .interpolationMethod(.monotone)
                            .lineStyle(StrokeStyle(lineWidth: 2.4, lineCap: .round, lineJoin: .round))
                            .foregroundStyle(by: .value("Cartridge", pt.series))

                            if s.inkSamplesInRange.count <= 24 {
                                PointMark(
                                    x: .value("Time", pt.timestamp),
                                    y: .value("Ink %", pt.levelPercent)
                                )
                                .symbolSize(26)
                                .foregroundStyle(by: .value("Cartridge", pt.series))
                            }
                        }

                        // Cartridge replacement annotations
                        ForEach(s.replacementsInRange) { rep in
                            RuleMark(x: .value("Refill", rep.timestamp))
                                .lineStyle(StrokeStyle(lineWidth: 1.2, dash: [3, 3]))
                                .foregroundStyle(PixmaTheme.okGreen.opacity(0.8))
                                .annotation(position: .top, alignment: .leading) {
                                    Text("Refill \(rep.cartridgeModel)")
                                        .font(.system(size: 9.5, weight: .semibold))
                                        .foregroundStyle(PixmaTheme.okGreen)
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 1)
                                        .background(.regularMaterial, in: Capsule())
                                }
                        }

                        // Interactive hover crosshair
                        if let hovered = hoveredInkSample {
                            RuleMark(x: .value("Selected", hovered.timestamp))
                                .lineStyle(StrokeStyle(lineWidth: 1, dash: [2, 2]))
                                .foregroundStyle(Color.secondary.opacity(0.5))
                        }
                    }
                    .chartForegroundStyleScale([
                        "Black (PG-245)": blackChartColor,
                        "Color (CL-246)": colorChartColor,
                    ])
                    .chartLegend(.hidden)
                    .chartYScale(domain: 0...100)
                    .chartYAxis {
                        AxisMarks(position: .leading, values: [0, 25, 50, 75, 100]) { val in
                            AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5, dash: [3, 3]))
                                .foregroundStyle(Color.primary.opacity(0.08))
                            AxisValueLabel {
                                if let v = val.as(Int.self) {
                                    Text("\(v)%")
                                        .font(.system(size: 10, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                    .chartXAxis {
                        AxisMarks(values: .automatic(desiredCount: 6)) { _ in
                            AxisGridLine(stroke: StrokeStyle(lineWidth: 0.4))
                                .foregroundStyle(Color.primary.opacity(0.06))
                            AxisValueLabel()
                                .font(.system(size: 10))
                                .foregroundStyle(.secondary)
                        }
                    }
                    .chartOverlay { proxy in
                        GeometryReader { geo in
                            Rectangle()
                                .fill(.clear)
                                .contentShape(Rectangle())
                                .onContinuousHover { phase in
                                    switch phase {
                                    case .active(let loc):
                                        guard let plotFrame = proxy.plotFrame else { return }
                                        let origin = geo[plotFrame].origin
                                        let plotX = loc.x - origin.x
                                        if let date: Date = proxy.value(atX: plotX) {
                                            hoveredInkSample = nearestInkSample(to: date, in: s.inkSamplesInRange)
                                        }
                                    case .ended:
                                        hoveredInkSample = nil
                                    }
                                }
                        }
                    }
                    .frame(height: 220)
                }

                // Interactive hover readout OR live tracking caption
                HStack(spacing: 10) {
                    if let hovered = hoveredInkSample {
                        Text(hovered.timestamp.formatted(date: .abbreviated, time: .shortened))
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        Text("·")
                            .foregroundStyle(.tertiary)
                        Text("Black \(hovered.blackPercent)%")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(blackChartColor)
                        Text("·")
                            .foregroundStyle(.tertiary)
                        Text("Color \(hovered.colorPercent)%")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(colorChartColor)
                    } else if s.isLiveBaselineOnly {
                        Image(systemName: "waveform.path")
                            .font(.system(size: 11))
                            .foregroundStyle(PixmaTheme.okGreen)
                        Text("Live tracking active — PixmaBar automatically logs every 1% ink drop, cartridge refill, and 10-minute checkpoint to build your depletion curve.")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        Text("Hover over the chart to inspect exact timestamps. Samples are stored locally in ~/Library/Application Support/PixmaBar.")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                }
            }
        }
    }

    private func inkChartHeaderTitle(_ s: UsageAnalyticsSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Label("Ink Level Over Time (Black & Color)", systemImage: "drop.halffull")
                .font(.system(size: 13.5, weight: .semibold))
            Text("Real hardware BJNP & IPP cartridge telemetry (`PG-245` Black · `CL-246` Color)")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private func inkChartLegend(_ s: UsageAnalyticsSnapshot) -> some View {
        if colorFilter == .all || colorFilter == .blackAndWhite {
            legendDot(label: "Black \(s.currentBlackPercent)%", color: blackChartColor)
        }
        if colorFilter == .all || colorFilter == .color {
            legendDot(label: "Color \(s.currentColorPercent)%", color: colorChartColor)
        }
    }

    // MARK: - 3. Temporal Chart 2: Print Volume & Est. Ink Consumption Over Time (Color vs. B&W)

    private func volumeOverTimeCard(_ s: UsageAnalyticsSnapshot) -> some View {
        let hoveredSummary = hoveredVolumeSummary(s)
        return GlassCard(padding: 16) {
            VStack(alignment: .leading, spacing: 12) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) {
                        volumeHeaderTitle
                        Spacer(minLength: 8)
                        volumeMetricPicker
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        volumeHeaderTitle
                        volumeMetricPicker
                    }
                }

                if s.totalPagesAll == 0 {
                    emptyChartPlaceholder("No print jobs recorded in \(range.fullLabel.lowercased()). Switch to \"All\" or print a document to populate this timeline.")
                } else {
                    Chart(s.volumeBuckets) { pt in
                        BarMark(
                            x: .value("Date", pt.bucketDate, unit: range == .day24h ? .hour : .day),
                            y: .value(volumeMetric.rawValue, metricValue(for: pt))
                        )
                        .foregroundStyle(by: .value("Mode", pt.colorCategory.rawValue))
                        .cornerRadius(3)
                    }
                    .chartForegroundStyleScale([
                        UsageColorCategory.blackAndWhite.rawValue: blackChartColor,
                        UsageColorCategory.color.rawValue: colorChartColor,
                    ])
                    .chartLegend(position: .top, alignment: .trailing)
                    .chartYAxis {
                        AxisMarks(position: .leading) { val in
                            AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5, dash: [3, 3]))
                                .foregroundStyle(Color.primary.opacity(0.08))
                            AxisValueLabel {
                                if volumeMetric == .pages, let v = val.as(Int.self) {
                                    Text("\(v)")
                                        .font(.system(size: 10, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                } else if let v = val.as(Double.self) {
                                    Text(volumeMetric == .inkBurn ? String(format: "%.1f%%", v) : String(format: "%.1f", v))
                                        .font(.system(size: 10, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                    .chartXAxis {
                        AxisMarks(values: .automatic(desiredCount: 7)) { _ in
                            AxisGridLine(stroke: StrokeStyle(lineWidth: 0.4))
                                .foregroundStyle(Color.primary.opacity(0.05))
                            AxisValueLabel()
                                .font(.system(size: 10))
                                .foregroundStyle(.secondary)
                        }
                    }
                    .chartOverlay { proxy in
                        GeometryReader { geo in
                            Rectangle()
                                .fill(.clear)
                                .contentShape(Rectangle())
                                .onContinuousHover { phase in
                                    switch phase {
                                    case .active(let loc):
                                        guard let plotFrame = proxy.plotFrame else { return }
                                        let plotX = loc.x - geo[plotFrame].origin.x
                                        if let date: Date = proxy.value(atX: plotX) {
                                            hoveredVolumeDate = nearestBucketDate(to: date, in: s.volumeBuckets)
                                        }
                                    case .ended:
                                        hoveredVolumeDate = nil
                                    }
                                }
                        }
                    }
                    .frame(height: 210)
                }

                HStack(spacing: 8) {
                    if let summary = hoveredSummary {
                        Text(summary)
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        Text(volumeMetric == .inkBurn
                            ? "Estimated ink consumption per bucket based on Canon PG-245 / CL-246 ~180-page ISO yields weighted by raster payload density."
                            : "Combined history from macOS ⌘P (CUPS), PixmaBar Print Studio, and live printer IPP records.")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                }
            }
        }
    }

    private var volumeHeaderTitle: some View {
        VStack(alignment: .leading, spacing: 2) {
            Label("Print Volume & Ink Burn Over Time", systemImage: "chart.bar.fill")
                .font(.system(size: 13.5, weight: .semibold))
            Text("Stacked Black & White vs. Color usage per \(range == .day24h ? "hour" : "day")")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
        }
    }

    private var volumeMetricPicker: some View {
        Picker("Metric", selection: $volumeMetric) {
            ForEach(VolumeMetric.allCases) { m in
                Text(m.rawValue).tag(m)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .frame(width: 230)
    }

    private func metricValue(for pt: VolumeBucketPoint) -> Double {
        switch volumeMetric {
        case .pages: return Double(pt.pages)
        case .inkBurn: return pt.estimatedInkPercent
        case .dataMB: return pt.payloadMB
        }
    }

    private func hoveredVolumeSummary(_ s: UsageAnalyticsSnapshot) -> String? {
        guard let target = hoveredVolumeDate else { return nil }
        let matching = s.volumeBuckets.filter { $0.bucketDate == target }
        guard !matching.isEmpty else { return nil }
        let label = matching.first?.label ?? target.formatted(date: .abbreviated, time: .omitted)
        let bw = matching.first(where: { $0.colorCategory == .blackAndWhite })
        let cl = matching.first(where: { $0.colorCategory == .color })
        switch volumeMetric {
        case .pages:
            return "\(label)  ·  B&W: \(bw?.pages ?? 0)p  ·  Color: \(cl?.pages ?? 0)p  ·  Total: \((bw?.pages ?? 0) + (cl?.pages ?? 0))p"
        case .inkBurn:
            return String(format: "%@  ·  Est. B&W: %.2f%%  ·  Est. Color: %.2f%%", label, bw?.estimatedInkPercent ?? 0, cl?.estimatedInkPercent ?? 0)
        case .dataMB:
            return String(format: "%@  ·  B&W: %.2f MB  ·  Color: %.2f MB", label, bw?.payloadMB ?? 0, cl?.payloadMB ?? 0)
        }
    }

    // MARK: - 4A. Color vs. Black & White Split Donut

    private func colorSplitDonutCard(_ s: UsageAnalyticsSnapshot) -> some View {
        struct Slice: Identifiable {
            let id: String
            let label: String
            let pages: Int
            let color: Color
        }
        let slices: [Slice] = [
            Slice(id: "bw", label: "Black & White", pages: s.bwPages, color: blackChartColor),
            Slice(id: "color", label: "Color", pages: s.colorPages, color: colorChartColor),
        ].filter { $0.pages > 0 }

        return GlassCard(padding: 16) {
            VStack(alignment: .leading, spacing: 14) {
                Label("Color vs. Black & White Split", systemImage: "chart.pie.fill")
                    .font(.system(size: 13.5, weight: .semibold))

                if s.totalPagesAll == 0 {
                    emptyChartPlaceholder("No pages recorded in this time window.")
                } else {
                    HStack(spacing: 18) {
                        ZStack {
                            Chart(slices) { sl in
                                SectorMark(
                                    angle: .value("Pages", sl.pages),
                                    innerRadius: .ratio(0.62),
                                    angularInset: 2
                                )
                                .foregroundStyle(sl.color)
                                .cornerRadius(4)
                            }
                            .frame(width: 138, height: 138)

                            VStack(spacing: 1) {
                                Text("\(s.totalPagesAll)")
                                    .font(.system(size: 22, weight: .bold, design: .rounded))
                                    .monospacedDigit()
                                Text("pages")
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(.secondary)
                            }
                        }

                        VStack(alignment: .leading, spacing: 10) {
                            splitMetricRow(
                                title: "Black & White (PG-245)",
                                pages: s.bwPages,
                                jobs: s.bwJobs,
                                percent: s.bwSharePercent,
                                estInk: s.estimatedBlackInkUsedInRange,
                                dotColor: blackChartColor
                            )
                            Divider()
                            splitMetricRow(
                                title: "Color (CL-246)",
                                pages: s.colorPages,
                                jobs: s.colorJobs,
                                percent: s.colorSharePercent,
                                estInk: s.estimatedColorInkUsedInRange,
                                dotColor: colorChartColor
                            )
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }

                    if s.bwPages > 0 {
                        HStack(spacing: 8) {
                            Image(systemName: "leaf.fill")
                                .font(.system(size: 11.5))
                                .foregroundStyle(PixmaTheme.okGreen)
                            Text("Printing \(s.bwPages) page\(s.bwPages == 1 ? "" : "s") in Black & White avoided ~\(String(format: "%.1f%%", Double(s.bwPages) * (100.0 / 180.0))) color cartridge drain.")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(9)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(PixmaTheme.okGreen.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                    }
                }
            }
        }
    }

    private func splitMetricRow(title: String, pages: Int, jobs: Int, percent: Double, estInk: Double, dotColor: Color) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Circle().fill(dotColor).frame(width: 8, height: 8)
                Text(title)
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(1)
                Spacer(minLength: 4)
                Text(String(format: "%.0f%%", percent))
                    .font(.system(size: 12, weight: .bold, design: .rounded))
                    .monospacedDigit()
            }
            Text("\(pages)p across \(jobs) job\(jobs == 1 ? "" : "s") · est. \(String(format: "%.1f%%", estInk)) ink")
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: - 4B. Day-of-Week Cadence & Top Sources

    private func cadenceAndSourcesCard(_ s: UsageAnalyticsSnapshot) -> some View {
        GlassCard(padding: 16) {
            VStack(alignment: .leading, spacing: 12) {
                Label("Printing Cadence & Sources", systemImage: "calendar.badge.clock")
                    .font(.system(size: 13.5, weight: .semibold))

                Chart(s.dayOfWeekSeries) { pt in
                    BarMark(
                        x: .value("Day", pt.dayLabel),
                        y: .value("Pages", pt.pages)
                    )
                    .foregroundStyle(by: .value("Mode", pt.colorCategory.rawValue))
                    .cornerRadius(3)
                }
                .chartForegroundStyleScale([
                    UsageColorCategory.blackAndWhite.rawValue: blackChartColor,
                    UsageColorCategory.color.rawValue: colorChartColor,
                ])
                .chartLegend(.hidden)
                .chartYAxis {
                    AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { _ in
                        AxisGridLine(stroke: StrokeStyle(lineWidth: 0.4, dash: [2, 2]))
                            .foregroundStyle(Color.primary.opacity(0.08))
                        AxisValueLabel()
                            .font(.system(size: 9.5, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                }
                .chartXAxis {
                    AxisMarks { _ in
                        AxisValueLabel()
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(height: 112)

                if !s.appBreakdown.isEmpty || !s.mediaBreakdown.isEmpty {
                    Divider()
                    AdaptiveTwoColumnLayout(minTwoColumnWidth: 280, horizontalSpacing: 14, verticalSpacing: 10) {
                        breakdownColumn(title: "TOP APPS", items: Array(s.appBreakdown.prefix(4)))
                        breakdownColumn(title: "PAPER SIZES", items: Array(s.mediaBreakdown.prefix(4)))
                    }
                }
            }
        }
    }

    private func breakdownColumn(title: String, items: [BreakdownItem]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.system(size: 9.5, weight: .bold))
                .tracking(0.6)
                .foregroundStyle(.secondary)
            if items.isEmpty {
                Text("—").font(.system(size: 11)).foregroundStyle(.tertiary)
            } else {
                ForEach(items) { item in
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            Text(item.label)
                                .font(.system(size: 11, weight: .medium))
                                .lineLimit(1)
                                .truncationMode(.tail)
                            Spacer(minLength: 4)
                            Text("\(item.count)")
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                        GeometryReader { g in
                            ZStack(alignment: .leading) {
                                Capsule().fill(Color.primary.opacity(0.08))
                                Capsule()
                                    .fill(Color.accentColor.opacity(0.75))
                                    .frame(width: max(4, g.size.width * CGFloat(item.share)))
                            }
                        }
                        .frame(height: 4)
                    }
                }
            }
        }
    }

    // MARK: - 5A. Scanning & Maintenance Summary Card

    private func scansAndMaintenanceCard(_ s: UsageAnalyticsSnapshot) -> some View {
        GlassCard(padding: 16) {
            VStack(alignment: .leading, spacing: 12) {
                Label("Scanning & Maintenance Activity", systemImage: "scanner.fill")
                    .font(.system(size: 13.5, weight: .semibold))

                HStack(spacing: 12) {
                    miniStatBox(title: "Pages Scanned", value: "\(s.totalScannedPages)", subtitle: "\(s.platenScannedPages) Flatbed · \(s.adfScannedPages) ADF")
                    miniStatBox(title: "Maintenance Runs", value: "\(s.maintenanceInRange.count)", subtitle: "\(s.replacementsInRange.count) cartridge refill\(s.replacementsInRange.count == 1 ? "" : "s")")
                }

                if s.scansInRange.isEmpty && s.maintenanceInRange.isEmpty {
                    Text("Scans from Scan Studio and confirmed Remote UI maintenance runs are recorded automatically here.")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(s.maintenanceInRange.prefix(3)) { m in
                            HStack(spacing: 8) {
                                Image(systemName: m.succeeded ? "sparkles" : "exclamationmark.triangle")
                                    .font(.system(size: 11))
                                    .foregroundStyle(m.succeeded ? Color.accentColor : PixmaTheme.warnAmber)
                                Text(m.title)
                                    .font(.system(size: 11.5, weight: .medium))
                                    .lineLimit(1)
                                Spacer(minLength: 4)
                                Text(m.timestamp.formatted(date: .abbreviated, time: .shortened))
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: true, vertical: false)
                            }
                        }
                    }
                }
            }
        }
    }

    private func miniStatBox(title: String, value: String, subtitle: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Text(value)
                .font(.system(size: 20, weight: .bold, design: .rounded))
                .monospacedDigit()
            Text(subtitle)
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 8))
    }

    // MARK: - 5B. Wi-Fi Signal Stability & Cartridge Yield Projections

    private func wifiAndInkProjectionCard(_ s: UsageAnalyticsSnapshot) -> some View {
        GlassCard(padding: 16) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    Label("Wi-Fi Signal History & Health", systemImage: "wifi")
                        .font(.system(size: 13.5, weight: .semibold))
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    if let lan = store.ruiSnapshot?.lan, lan.signalStrength > 0 {
                        StatusPill(
                            title: "\(lan.signalStrength)% · \(lan.linkSpeedMbps) Mbps",
                            color: lan.signalStrength >= 60 ? PixmaTheme.okGreen : PixmaTheme.warnAmber
                        )
                    }
                }

                if s.wifiSeries.count >= 2 {
                    Chart(s.wifiSeries) { pt in
                        AreaMark(
                            x: .value("Time", pt.timestamp),
                            y: .value("Signal", pt.signalPercent)
                        )
                        .interpolationMethod(.monotone)
                        .foregroundStyle(
                            LinearGradient(
                                colors: [PixmaTheme.okGreen.opacity(0.24), PixmaTheme.okGreen.opacity(0.01)],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                        LineMark(
                            x: .value("Time", pt.timestamp),
                            y: .value("Signal", pt.signalPercent)
                        )
                        .interpolationMethod(.monotone)
                        .lineStyle(StrokeStyle(lineWidth: 2))
                        .foregroundStyle(PixmaTheme.okGreen)
                    }
                    .chartYScale(domain: 0...100)
                    .chartYAxis {
                        AxisMarks(position: .leading, values: [0, 50, 100]) { val in
                            AxisGridLine(stroke: StrokeStyle(lineWidth: 0.4, dash: [2, 2]))
                                .foregroundStyle(Color.primary.opacity(0.08))
                            AxisValueLabel {
                                if let v = val.as(Int.self) {
                                    Text("\(v)%").font(.system(size: 9.5, design: .monospaced)).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                    .chartXAxis(.hidden)
                    .frame(height: 82)
                } else {
                    Text("Wi-Fi signal sparkline populates automatically as telemetry samples accumulate.")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.vertical, 8)
                }

                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Recorded Samples")
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                        Text("\(store.usageDatabase.inkSamples.count) total")
                            .font(.system(size: 12, weight: .semibold, design: .monospaced))
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: 2) {
                        Text("Hardware Push Events")
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                        Text("\(store.pushEventCount) live")
                            .font(.system(size: 12, weight: .semibold, design: .monospaced))
                    }
                }
            }
        }
    }

    // MARK: - 6. Detailed Filterable Activity Ledger

    private struct LedgerRow: Identifiable {
        let id: String
        let timestamp: Date
        let iconName: String
        let iconColor: Color
        let title: String
        let subtitle: String
        let badgeText: String
        let badgeColor: Color
        let trailingPrimary: String
        let trailingSecondary: String
    }

    private func buildLedgerRows(_ s: UsageAnalyticsSnapshot) -> [LedgerRow] {
        var rows: [LedgerRow] = []

        if ledgerFilter == .all || ledgerFilter == .bwPrints || ledgerFilter == .colorPrints {
            for j in s.filteredJobs {
                if ledgerFilter == .bwPrints && j.colorCategory != .blackAndWhite { continue }
                if ledgerFilter == .colorPrints && j.colorCategory != .color { continue }
                let isColor = j.colorCategory == .color
                var meta: [String] = []
                if let app = j.appName, !app.isEmpty { meta.append(app) }
                meta.append(j.source.rawValue)
                meta.append(j.mediaSize)
                if j.payloadKB > 0 { meta.append("\(j.payloadKB) KB") }
                if j.durationSeconds > 0 { meta.append("\(j.durationSeconds)s") }

                rows.append(LedgerRow(
                    id: "job-\(j.id)",
                    timestamp: j.completedAt,
                    iconName: "printer.fill",
                    iconColor: isColor ? colorChartColor : blackChartColor,
                    title: j.name,
                    subtitle: meta.joined(separator: " · "),
                    badgeText: j.colorCategory.shortLabel,
                    badgeColor: isColor ? colorChartColor : blackChartColor,
                    trailingPrimary: "\(j.totalSheets) page\(j.totalSheets == 1 ? "" : "s")",
                    trailingSecondary: j.completedAt.formatted(date: .abbreviated, time: .shortened)
                ))
            }
        }

        if ledgerFilter == .all || ledgerFilter == .scans {
            for sc in s.scansInRange {
                rows.append(LedgerRow(
                    id: "scan-\(sc.id.uuidString)",
                    timestamp: sc.timestamp,
                    iconName: "scanner",
                    iconColor: .teal,
                    title: "WSD Scan (\(sc.source))",
                    subtitle: "\(sc.dpi) DPI · \(sc.colorMode)",
                    badgeText: "Scan",
                    badgeColor: .teal,
                    trailingPrimary: "\(sc.pageCount) page\(sc.pageCount == 1 ? "" : "s")",
                    trailingSecondary: sc.timestamp.formatted(date: .abbreviated, time: .shortened)
                ))
            }
        }

        if ledgerFilter == .all || ledgerFilter == .maintenance {
            for m in s.maintenanceInRange {
                rows.append(LedgerRow(
                    id: "maint-\(m.id.uuidString)",
                    timestamp: m.timestamp,
                    iconName: "sparkles",
                    iconColor: m.succeeded ? Color.accentColor : PixmaTheme.warnAmber,
                    title: m.title,
                    subtitle: m.usesPaper ? "Remote UI Maintenance · 1 sheet" : "Remote UI Maintenance",
                    badgeText: m.succeeded ? "Done" : "Failed",
                    badgeColor: m.succeeded ? PixmaTheme.okGreen : PixmaTheme.warnAmber,
                    trailingPrimary: m.usesPaper ? "1 sheet" : "No paper",
                    trailingSecondary: m.timestamp.formatted(date: .abbreviated, time: .shortened)
                ))
            }
        }

        let query = ledgerSearch.trimmingCharacters(in: .whitespacesAndNewlines)
        let filtered = query.isEmpty ? rows : rows.filter {
            $0.title.localizedCaseInsensitiveContains(query) || $0.subtitle.localizedCaseInsensitiveContains(query)
        }
        return filtered.sorted { $0.timestamp > $1.timestamp }
    }

    private func activityLedgerCard(_ s: UsageAnalyticsSnapshot) -> some View {
        let rows = buildLedgerRows(s)
        return GlassCard(padding: 16) {
            VStack(alignment: .leading, spacing: 12) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) {
                        Label("Detailed Usage History (\(rows.count))", systemImage: "list.bullet.rectangle.portrait")
                            .font(.system(size: 13.5, weight: .semibold))
                        Spacer(minLength: 8)
                        ledgerSearchField
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        Label("Detailed Usage History (\(rows.count))", systemImage: "list.bullet.rectangle.portrait")
                            .font(.system(size: 13.5, weight: .semibold))
                        ledgerSearchField
                    }
                }

                FlowLayout(horizontalSpacing: 6, verticalSpacing: 6) {
                    ForEach(LedgerFilter.allCases) { f in
                        let selected = ledgerFilter == f
                        Button {
                            ledgerFilter = f
                        } label: {
                            Text(f.rawValue)
                                .font(.system(size: 11, weight: selected ? .semibold : .medium))
                                .padding(.horizontal, 9)
                                .padding(.vertical, 4)
                                .background(
                                    Capsule(style: .continuous)
                                        .fill(selected ? Color.accentColor.opacity(0.18) : Color.primary.opacity(0.05))
                                )
                                .foregroundStyle(selected ? Color.accentColor : .secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }

                if rows.isEmpty {
                    Text("No matching events recorded in \(range.fullLabel.lowercased()).")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 8)
                } else {
                    VStack(spacing: 0) {
                        ForEach(Array(rows.prefix(40).enumerated()), id: \.element.id) { idx, row in
                            HStack(spacing: 10) {
                                Image(systemName: row.iconName)
                                    .font(.system(size: 12.5))
                                    .foregroundStyle(row.iconColor)
                                    .frame(width: 18)

                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 6) {
                                        Text(row.title)
                                            .font(.system(size: 12.5, weight: .medium))
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                        Text(row.badgeText)
                                            .font(.system(size: 9.5, weight: .semibold))
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 1.5)
                                            .background(row.badgeColor.opacity(0.14), in: Capsule())
                                            .foregroundStyle(row.badgeColor)
                                            .fixedSize(horizontal: true, vertical: false)
                                    }
                                    Text(row.subtitle)
                                        .font(.system(size: 11))
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                        .truncationMode(.tail)
                                }

                                Spacer(minLength: 8)

                                VStack(alignment: .trailing, spacing: 2) {
                                    Text(row.trailingPrimary)
                                        .font(.system(size: 11.5, weight: .semibold))
                                        .monospacedDigit()
                                        .lineLimit(1)
                                    Text(row.trailingSecondary)
                                        .font(.system(size: 10.5))
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                .fixedSize(horizontal: true, vertical: false)
                            }
                            .padding(.vertical, 8)

                            if idx < min(rows.count, 40) - 1 {
                                Divider()
                            }
                        }
                    }
                }
            }
        }
    }

    private var ledgerSearchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            TextField("Filter jobs & events…", text: $ledgerSearch)
                .textFieldStyle(.plain)
                .font(.system(size: 11.5))
            if !ledgerSearch.isEmpty {
                Button { ledgerSearch = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .frame(width: 210)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 7))
    }

    // MARK: - Helpers & Export

    private func legendDot(label: String, color: Color) -> some View {
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 7.5, height: 7.5)
            Text(label)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    private func emptyChartPlaceholder(_ message: String) -> some View {
        VStack(spacing: 8) {
            Image(systemName: "chart.xyaxis.line")
                .font(.system(size: 26, weight: .light))
                .foregroundStyle(.tertiary)
            Text(message)
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 28)
        .background(Color.primary.opacity(0.025), in: RoundedRectangle(cornerRadius: 10))
    }

    private func nearestInkSample(to date: Date, in samples: [InkTelemetrySample]) -> InkTelemetrySample? {
        samples.min { abs($0.timestamp.timeIntervalSince(date)) < abs($1.timestamp.timeIntervalSince(date)) }
    }

    private func nearestBucketDate(to date: Date, in buckets: [VolumeBucketPoint]) -> Date? {
        buckets.min { abs($0.bucketDate.timeIntervalSince(date)) < abs($1.bucketDate.timeIntervalSince(date)) }?.bucketDate
    }

    private func exportCSVWithSavePanel() {
        let panel = NSSavePanel()
        panel.title = "Export PixmaBar Usage History (CSV)"
        panel.nameFieldStringValue = "pixmabar-usage-history.csv"
        panel.allowedContentTypes = [.commaSeparatedText]
        if panel.runModal() == .OK, let url = panel.url {
            do {
                try store.exportUsageCSVString().write(to: url, atomically: true, encoding: .utf8)
                statusBanner = "Exported CSV to \(url.lastPathComponent)."
            } catch {
                statusBanner = "CSV export failed: \(error.localizedDescription)"
            }
        }
    }

    private func exportJSONWithSavePanel() {
        let panel = NSSavePanel()
        panel.title = "Export PixmaBar Usage History (JSON)"
        panel.nameFieldStringValue = "pixmabar-usage-history.json"
        panel.allowedContentTypes = [.json]
        if panel.runModal() == .OK, let url = panel.url {
            do {
                try store.exportUsageJSONData().write(to: url, options: .atomic)
                statusBanner = "Exported JSON to \(url.lastPathComponent)."
            } catch {
                statusBanner = "JSON export failed: \(error.localizedDescription)"
            }
        }
    }
}
