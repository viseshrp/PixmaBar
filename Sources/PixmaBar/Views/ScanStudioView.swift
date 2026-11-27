import SwiftUI
import AppKit
import UniformTypeIdentifiers
import PixmaCore

/// End-to-End Zero-Driver WSD Scan Studio (Platen & Multi-Page ADF) with live CoreImage editing,
/// multi-page filmstrip, PDF/JPEG/PNG/TIFF export, and Advanced numeric region controls hidden behind toggle.
public struct ScanStudioView: View {
    @Bindable public var store: PrinterStore
    @State private var exportFormat: ScanExportFormat = .pdf
    @State private var exportBanner: String?

    public init(store: PrinterStore) {
        self.store = store
    }

    private var selectedPage: ScannedPage? {
        guard let id = store.selectedScannedPageID else { return store.scannedPages.last }
        return store.scannedPages.first(where: { $0.id == id }) ?? store.scannedPages.last
    }

    public var body: some View {
        GeometryReader { geo in
            if geo.size.width >= 640 {
                HSplitView {
                    canvasAndFilmstrip
                        .frame(
                            minWidth: 320,
                            idealWidth: max(360, geo.size.width - 330),
                            maxWidth: .infinity,
                            maxHeight: .infinity
                        )

                    ScrollView {
                        controlsContent
                            .padding(16)
                    }
                    .frame(minWidth: 280, idealWidth: 320, maxWidth: 390, maxHeight: .infinity)
                }
            } else {
                ScrollView {
                    VStack(spacing: 0) {
                        canvasAndFilmstrip
                            .frame(height: max(320, min(440, geo.size.height * 0.52)))
                        Divider()
                        controlsContent
                            .padding(16)
                    }
                }
            }
        }
    }

    // MARK: - Left: Live Scanned Page Canvas + Multi-Page Filmstrip

    private var canvasAndFilmstrip: some View {
        VStack(spacing: 12) {
            // Top bar for active scanned page actions
            Group {
                if let page = selectedPage {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 8) {
                            scanPageHeaderText(page)
                            Spacer(minLength: 6)
                            scanPageActionButtons(page)
                        }
                        VStack(alignment: .leading, spacing: 8) {
                            scanPageHeaderText(page)
                            FlowLayout(horizontalSpacing: 6, verticalSpacing: 6) {
                                scanPageActionButtons(page)
                            }
                        }
                    }
                } else {
                    HStack(spacing: 10) {
                        Text("Scan Canvas")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Spacer(minLength: 6)
                        if let sc = store.telemetry.scannerCapabilities {
                            Button {
                                Task { await store.refreshAll(includeExtended: false) }
                            } label: {
                                StatusPill(
                                    title: "WSD Scanner: \(sc.state)",
                                    color: sc.state.lowercased() == "idle" ? PixmaTheme.okGreen : PixmaTheme.warnAmber,
                                    interactive: true
                                )
                            }
                            .buttonStyle(.plain)
                            .help("Click to refresh live WSD Scanner status")
                        }
                    }
                }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .padding(.horizontal, 18)
            .padding(.top, 14)

            // Main Canvas
            ZStack {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Color.primary.opacity(0.035))
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
                    )

                if let page = selectedPage, let cg = ScanImageProcessor.renderProcessedCGImage(for: page) {
                    Image(nsImage: NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height)))
                        .resizable()
                        .scaledToFit()
                        .clipShape(RoundedRectangle(cornerRadius: 4))
                        .shadow(color: .black.opacity(0.18), radius: 14, y: 6)
                        .padding(20)
                } else {
                    VStack(spacing: 10) {
                        Image(systemName: "scanner")
                            .font(.system(size: 36, weight: .light))
                            .foregroundStyle(.secondary)
                        Text("Driverless Canon MX490 Scanning")
                            .font(.system(size: 14.5, weight: .semibold))
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                        Text("Place a page on the Flatbed or load sheets into the Top Feeder (ADF),\nchoose your resolution, and click Scan.")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                        let px = store.scanSettings.estimatedPixels
                        Text("Estimated Output: \(px.width) × \(px.height) px @ \(store.scanSettings.dpi.rawValue) DPI")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.tertiary)
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(20)
                }

                if store.isScanning {
                    VStack(spacing: 12) {
                        ProgressView()
                            .controlSize(.large)
                        Text(store.scanProgressMessage ?? "Scanning…")
                            .font(.system(size: 12.5, weight: .semibold))
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                        Button("Cancel Scan", role: .destructive) {
                            Task { await store.cancelActiveScan() }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                    .padding(22)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Color.primary.opacity(0.1)))
                }
            }
            .padding(.horizontal, 18)

            // Multi-Page Filmstrip (appears once 1+ pages scanned)
            if !store.scannedPages.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        ForEach(store.scannedPages) { page in
                            let isSelected = page.id == selectedPage?.id
                            Button {
                                store.selectedScannedPageID = page.id
                            } label: {
                                VStack(spacing: 4) {
                                    if let cg = ScanImageProcessor.renderProcessedCGImage(for: page) {
                                        Image(nsImage: NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height)))
                                            .resizable()
                                            .scaledToFill()
                                            .frame(width: 54, height: 70)
                                            .clipped()
                                            .clipShape(RoundedRectangle(cornerRadius: 5))
                                    }
                                    Text("P\(page.pageNumber)")
                                        .font(.system(size: 10, weight: isSelected ? .bold : .medium))
                                        .foregroundStyle(isSelected ? Color.accentColor : .secondary)
                                }
                                .padding(4)
                                .background(
                                    RoundedRectangle(cornerRadius: 8)
                                        .fill(isSelected ? Color.accentColor.opacity(0.14) : Color.clear)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 8)
                                        .strokeBorder(isSelected ? Color.accentColor : Color.primary.opacity(0.1), lineWidth: isSelected ? 1.5 : 0.75)
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 18)
                }
                .frame(height: 98)
            }

            // Status footer
            if let msg = exportBanner ?? store.scanProgressMessage {
                HStack {
                    Text(msg)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                }
                .padding(.horizontal, 18)
                .padding(.bottom, 10)
            } else {
                Spacer().frame(height: 10)
            }
        }
    }

    private func scanPageHeaderText(_ page: ScannedPage) -> some View {
        HStack(spacing: 6) {
            Text("Page \(page.pageNumber) of \(store.scannedPages.count)")
                .font(.system(size: 13, weight: .semibold))
                .lineLimit(1)
            Text("· \(page.dpi) DPI · \(page.postColorMode.rawValue)")
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
        }
    }

    @ViewBuilder
    private func scanPageActionButtons(_ page: ScannedPage) -> some View {
        Button {
            store.updateSelectedScannedPage { $0.rotationDegrees = ($0.rotationDegrees + 270) % 360 }
        } label: { Image(systemName: "rotate.left") }
            .help("Rotate Left 90°")

        Button {
            store.updateSelectedScannedPage { $0.rotationDegrees = ($0.rotationDegrees + 90) % 360 }
        } label: { Image(systemName: "rotate.right") }
            .help("Rotate Right 90°")

        Button {
            copySelectedPageToClipboard()
        } label: { Label("Copy", systemImage: "doc.on.doc") }

        Button {
            store.sendScannedPageToPrintStudio(page)
        } label: { Label("Print", systemImage: "printer") }

        Button(role: .destructive) {
            store.deleteScannedPage(id: page.id)
        } label: { Image(systemName: "trash") }
    }

    // MARK: - Right: Scan Settings, CoreImage Adjustments & Export

    private func shortToneLabel(_ mode: ScanPostColorMode) -> String {
        switch mode {
        case .color: return "Color"
        case .grayscale: return "Gray"
        case .documentBW: return "Doc B&W"
        }
    }

    private var controlsContent: some View {
        VStack(alignment: .leading, spacing: 14) {
            GlassCard(padding: 14) {
                VStack(alignment: .leading, spacing: 12) {
                    Text("SCANNER SETTINGS")
                        .font(.system(size: 10.5, weight: .bold))
                        .tracking(0.7)
                        .foregroundStyle(.secondary)

                    LabeledControl("Source") {
                        Picker("Source", selection: $store.scanSettings.source) {
                            Text("Flatbed").tag(ScanInputSource.platen)
                            Text("Feeder (ADF)").tag(ScanInputSource.adf)
                        }
                        .pickerStyle(.segmented)
                    }

                    if store.scanSettings.source == .adf {
                        Toggle(isOn: $store.scanSettings.scanAllADFPages) {
                            Text("Scan All Sheets in Feeder")
                                .font(.system(size: 12))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }

                    LabeledControl("Resolution") {
                        Picker("Resolution", selection: $store.scanSettings.dpi) {
                            ForEach(ScanResolutionDPI.allCases) { r in
                                Text(r.displayName).tag(r)
                            }
                        }
                    }

                    LabeledControl("Document Size") {
                        Picker("Document Size", selection: $store.scanSettings.regionPreset) {
                            ForEach(ScanRegionPreset.allCases) { preset in
                                if preset == .custom && !store.showAdvancedFeatures {
                                    EmptyView()
                                } else {
                                    Text(preset.rawValue).tag(preset)
                                }
                            }
                        }
                    }

                    LabeledControl("Output Tone") {
                        Picker("Output Tone", selection: $store.scanSettings.postColorMode) {
                            ForEach(ScanPostColorMode.allCases) { m in
                                Text(shortToneLabel(m)).tag(m)
                            }
                        }
                        .pickerStyle(.segmented)
                    }

                    LabeledControl("Content Type") {
                        Picker("Content Type", selection: $store.scanSettings.contentType) {
                            ForEach(ScanContentType.allCases) { ct in
                                Text(ct.displayName).tag(ct)
                            }
                        }
                    }
                }
            }

            // Live CoreImage Adjustments for currently selected scanned page
            if let page = selectedPage {
                GlassCard(padding: 14) {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text("PAGE \(page.pageNumber) ENHANCEMENT")
                                .font(.system(size: 10.5, weight: .bold))
                                .tracking(0.7)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                            Spacer(minLength: 4)
                            Button("Reset") {
                                store.updateSelectedScannedPage {
                                    $0.brightness = 0
                                    $0.contrast = 1.0
                                    $0.rotationDegrees = 0
                                    $0.postColorMode = .color
                                }
                            }
                            .buttonStyle(.link)
                            .font(.system(size: 11))
                            .fixedSize(horizontal: true, vertical: false)
                        }

                        LabeledControl("Tone") {
                            Picker("Tone", selection: Binding(
                                get: { page.postColorMode },
                                set: { v in store.updateSelectedScannedPage { $0.postColorMode = v } }
                            )) {
                                ForEach(ScanPostColorMode.allCases) { m in
                                    Text(shortToneLabel(m)).tag(m)
                                }
                            }
                            .pickerStyle(.segmented)
                        }

                        VStack(alignment: .leading, spacing: 2) {
                            HStack {
                                Text("Brightness").font(.system(size: 11.5))
                                Spacer()
                                Text(String(format: "%+.2f", page.brightness)).font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary)
                            }
                            Slider(value: Binding(
                                get: { page.brightness },
                                set: { v in store.updateSelectedScannedPage { $0.brightness = v } }
                            ), in: -0.35...0.35)
                        }

                        VStack(alignment: .leading, spacing: 2) {
                            HStack {
                                Text("Contrast").font(.system(size: 11.5))
                                Spacer()
                                Text(String(format: "%.2fx", page.contrast)).font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary)
                            }
                            Slider(value: Binding(
                                get: { page.contrast },
                                set: { v in store.updateSelectedScannedPage { $0.contrast = v } }
                            ), in: 0.6...1.8)
                        }
                    }
                }
            }

            // ADVANCED SCAN CONTROLS (Hidden behind global Advanced Mode toggle!)
            if store.showAdvancedFeatures {
                GlassCard(padding: 14) {
                    VStack(alignment: .leading, spacing: 10) {
                        Label("ADVANCED WSD SCAN", systemImage: "crop")
                            .font(.system(size: 10.5, weight: .bold))
                            .tracking(0.6)
                            .foregroundStyle(Color.accentColor)

                        if store.scanSettings.regionPreset == .custom {
                            Grid(alignment: .leading, horizontalSpacing: 6, verticalSpacing: 6) {
                                GridRow {
                                    Text("X (mil)").font(.system(size: 11))
                                    TextField("0", value: $store.scanSettings.xOffsetThousandths, format: .number)
                                        .textFieldStyle(.roundedBorder)
                                        .frame(minWidth: 50)
                                    Text("Y (mil)").font(.system(size: 11))
                                    TextField("0", value: $store.scanSettings.yOffsetThousandths, format: .number)
                                        .textFieldStyle(.roundedBorder)
                                        .frame(minWidth: 50)
                                }
                                GridRow {
                                    Text("W (mil)").font(.system(size: 11))
                                    TextField("8500", value: $store.scanSettings.widthThousandths, format: .number)
                                        .textFieldStyle(.roundedBorder)
                                        .frame(minWidth: 50)
                                    Text("H (mil)").font(.system(size: 11))
                                    TextField("11000", value: $store.scanSettings.heightThousandths, format: .number)
                                        .textFieldStyle(.roundedBorder)
                                        .frame(minWidth: 50)
                                }
                            }
                        }

                        Button {
                            Task { await store.validateCurrentScanTicket() }
                        } label: {
                            Text("Validate Scan Ticket (Dry-Run)")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)

                        if let v = store.scanValidationResult {
                            Text("WSD Valid=\(v.validTicket ? "true" : "false") · \(v.pixelsPerLine) × \(v.numberOfLines) px")
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }

            // Primary Scan Button
            Button {
                Task { await store.startScan() }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "scanner.fill")
                    Text(store.scanSettings.source == .adf ? "Scan from Feeder (ADF)" : "Scan Flatbed Page")
                        .fontWeight(.semibold)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(store.selectedPrinter == nil || store.isScanning)

            // Export Section
            if !store.scannedPages.isEmpty {
                GlassCard(padding: 14) {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("EXPORT (\(store.scannedPages.count) PAGE\(store.scannedPages.count == 1 ? "" : "S"))")
                            .font(.system(size: 10.5, weight: .bold))
                            .tracking(0.7)
                            .foregroundStyle(.secondary)

                        LabeledControl("Format") {
                            Picker("Format", selection: $exportFormat) {
                                ForEach(ScanExportFormat.allCases) { f in
                                    Text(f.rawValue).tag(f)
                                }
                            }
                        }

                        HStack(spacing: 8) {
                            Button("Clear All", role: .destructive) {
                                store.scannedPages.removeAll()
                                store.selectedScannedPageID = nil
                            }
                            .buttonStyle(.bordered)
                            .fixedSize(horizontal: true, vertical: false)

                            Button {
                                saveScannedDocument()
                            } label: {
                                Text("Save As…")
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.borderedProminent)
                        }
                    }
                }
            }
        }
    }

    private func copySelectedPageToClipboard() {
        guard let page = selectedPage, let cg = ScanImageProcessor.renderProcessedCGImage(for: page) else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.writeObjects([NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))])
        exportBanner = "Copied Page \(page.pageNumber) to clipboard."
    }

    private func saveScannedDocument() {
        let panel = NSSavePanel()
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd_HHmm"
        panel.nameFieldStringValue = "Canon_MX490_Scan_\(formatter.string(from: Date())).\(exportFormat.fileExtension)"
        if panel.runModal() == .OK, let url = panel.url {
            do {
                try ScanImageProcessor.exportPages(store.scannedPages, format: exportFormat, to: url)
                exportBanner = "Saved \(url.lastPathComponent)."
            } catch {
                exportBanner = "Export failed: \(error.localizedDescription)"
            }
        }
    }
}
