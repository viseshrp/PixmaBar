import SwiftUI
import AppKit
import UniformTypeIdentifiers
import PixmaCore

/// End-to-End Zero-Driver WSD Scan Studio (Platen & Multi-Page ADF) with Genius Scan-style
/// adaptive B/W / Color / Gray / Photo filters, 5-level tonal intensity swatches, interactive
/// drag-handle & Vision auto-cropping, fine straighten & sharpness sliders, multi-page filmstrip,
/// and PDF/JPEG/PNG/TIFF export.
public struct ScanStudioView: View {
    @Bindable public var store: PrinterStore
    @AppStorage("pixmabar.scanExportFormat") private var exportFormatRaw: String = ScanExportFormat.pdf.rawValue
    @AppStorage("pixmabar.scanStitchSingleDoc") private var stitchAsSingleDocument: Bool = true
    @State private var exportBanner: String?
    @State private var isCropping: Bool = false
    @State private var isAutoCropping: Bool = false
    @State private var zoomScale: CGFloat = 1.0
    @State private var panOffset: CGSize = .zero
    @State private var panDragStart: CGSize? = nil
    @State private var lastCanvasFittedRect: CGRect = .zero
    @State private var lastCanvasViewportSize: CGSize = .zero

    private var exportFormat: ScanExportFormat {
        ScanExportFormat(rawValue: exportFormatRaw) ?? .pdf
    }

    private var exportFormatBinding: Binding<ScanExportFormat> {
        Binding(
            get: { ScanExportFormat(rawValue: exportFormatRaw) ?? .pdf },
            set: { exportFormatRaw = $0.rawValue }
        )
    }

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
                            minWidth: 340,
                            idealWidth: max(380, geo.size.width - 330),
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
                            .frame(height: max(380, min(520, geo.size.height * 0.58)))
                        Divider()
                        controlsContent
                            .padding(16)
                    }
                }
            }
        }
        .onChange(of: store.selectedScannedPageID) { _, _ in
            isCropping = false
            resetZoom()
        }
    }

    // MARK: - Left: Live Scanned Page Canvas + Genius-Style Filter Bar + Filmstrip

    private var canvasAndFilmstrip: some View {
        VStack(spacing: 10) {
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
                        Button {
                            openImageImportPanel()
                        } label: {
                            Label("Import Image…", systemImage: "photo.badge.plus")
                        }
                        .help("Import an image to apply document filters, crop, or combine into a PDF")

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

            // Main Canvas (with live interactive crop overlay when Crop is active)
            ZStack {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Color.primary.opacity(0.035))
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
                    )

                if let page = selectedPage,
                   let cg = ScanImageProcessor.renderProcessedCGImage(
                       for: page,
                       maxDimension: previewMaxDimension,
                       applyCrop: !isCropping
                   ) {
                    GeometryReader { canvasGeo in
                        let inset: CGFloat = isCropping ? 22 : 16
                        let availableRect = CGRect(
                            x: inset,
                            y: isCropping ? 48 : inset,
                            width: max(40, canvasGeo.size.width - inset * 2),
                            height: max(40, canvasGeo.size.height - (isCropping ? 66 : inset * 2))
                        )
                        let fittedRect = Self.aspectFitRect(
                            imageSize: CGSize(width: cg.width, height: cg.height),
                            in: availableRect
                        )
                        let clampedPan = ScanCanvasZoom.clampPan(
                            panOffset,
                            fittedSize: fittedRect.size,
                            scale: zoomScale,
                            viewportSize: availableRect.size
                        )
                        let scaledW = fittedRect.width * zoomScale
                        let scaledH = fittedRect.height * zoomScale
                        let displayRect = CGRect(
                            x: fittedRect.midX - scaledW / 2 + clampedPan.width,
                            y: fittedRect.midY - scaledH / 2 + clampedPan.height,
                            width: scaledW,
                            height: scaledH
                        )

                        ZStack(alignment: .topLeading) {
                            Image(nsImage: NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height)))
                                .resizable()
                                .frame(width: displayRect.width, height: displayRect.height)
                                .clipShape(RoundedRectangle(cornerRadius: isCropping ? 2 : 4))
                                .shadow(color: .black.opacity(0.18), radius: 14, y: 6)
                                .position(x: displayRect.midX, y: displayRect.midY)
                                .onTapGesture(count: 2) {
                                    guard !isCropping else { return }
                                    withAnimation(.easeInOut(duration: 0.16)) {
                                        if abs(zoomScale - 1.0) < 0.05 {
                                            applyZoom(to: 2.0, around: nil, fittedRect: fittedRect, viewportSize: availableRect.size)
                                        } else {
                                            resetZoom()
                                        }
                                    }
                                }

                            if isCropping {
                                InteractiveCropOverlay(
                                    imageRect: displayRect,
                                    cropRect: Binding(
                                        get: { page.cropRect },
                                        set: { newCrop in
                                            store.updateSelectedScannedPage { $0.cropRect = newCrop }
                                        }
                                    )
                                )
                            }
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .contentShape(Rectangle())
                        .gesture(
                            DragGesture(minimumDistance: 2)
                                .onChanged { value in
                                    guard !isCropping, zoomScale > 1.01 else { return }
                                    let start = panDragStart ?? clampedPan
                                    if panDragStart == nil { panDragStart = start }
                                    let proposed = CGSize(
                                        width: start.width + value.translation.width,
                                        height: start.height + value.translation.height
                                    )
                                    panOffset = ScanCanvasZoom.clampPan(
                                        proposed,
                                        fittedSize: fittedRect.size,
                                        scale: zoomScale,
                                        viewportSize: availableRect.size
                                    )
                                }
                                .onEnded { _ in
                                    panDragStart = nil
                                }
                        )
                        .background(
                            ScanCanvasEventMonitor(
                                isActive: true,
                                onScrollZoom: { factor, cursorPt in
                                    applyZoom(
                                        to: zoomScale * factor,
                                        around: cursorPt,
                                        fittedRect: fittedRect,
                                        viewportSize: availableRect.size
                                    )
                                },
                                onZoomIn: {
                                    withAnimation(.easeOut(duration: 0.12)) {
                                        applyZoom(
                                            to: ScanCanvasZoom.zoomIn(from: zoomScale),
                                            around: nil,
                                            fittedRect: fittedRect,
                                            viewportSize: availableRect.size
                                        )
                                    }
                                },
                                onZoomOut: {
                                    withAnimation(.easeOut(duration: 0.12)) {
                                        applyZoom(
                                            to: ScanCanvasZoom.zoomOut(from: zoomScale),
                                            around: nil,
                                            fittedRect: fittedRect,
                                            viewportSize: availableRect.size
                                        )
                                    }
                                },
                                onZoomReset: {
                                    withAnimation(.easeOut(duration: 0.14)) {
                                        resetZoom()
                                    }
                                },
                                onSaveAs: {
                                    saveScannedDocument()
                                }
                            )
                        )
                        .onAppear {
                            lastCanvasFittedRect = fittedRect
                            lastCanvasViewportSize = availableRect.size
                        }
                        .onChange(of: fittedRect) { _, newRect in
                            lastCanvasFittedRect = newRect
                            lastCanvasViewportSize = availableRect.size
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))

                    // Floating Zoom Controls Pill (Bottom-Right of Canvas)
                    VStack {
                        Spacer()
                        HStack {
                            Spacer()
                            HStack(spacing: 4) {
                                Button {
                                    withAnimation(.easeOut(duration: 0.12)) {
                                        applyZoom(
                                            to: ScanCanvasZoom.zoomOut(from: zoomScale),
                                            around: nil,
                                            fittedRect: lastCanvasFittedRect,
                                            viewportSize: lastCanvasViewportSize
                                        )
                                    }
                                } label: {
                                    Image(systemName: "minus.magnifyingglass")
                                        .font(.system(size: 12, weight: .medium))
                                        .frame(width: 24, height: 22)
                                }
                                .buttonStyle(.plain)
                                .disabled(zoomScale <= ScanCanvasZoom.minScale + 0.001)
                                .help("Zoom Out (⌘- or Scroll Down)")

                                Button {
                                    withAnimation(.easeOut(duration: 0.14)) {
                                        resetZoom()
                                    }
                                } label: {
                                    Text("\(Int((zoomScale * 100).rounded()))%")
                                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                        .monospacedDigit()
                                        .frame(minWidth: 42, minHeight: 22)
                                }
                                .buttonStyle(.plain)
                                .help("Reset Zoom to Fit (⌘0 or Double-Click)")

                                Button {
                                    withAnimation(.easeOut(duration: 0.12)) {
                                        applyZoom(
                                            to: ScanCanvasZoom.zoomIn(from: zoomScale),
                                            around: nil,
                                            fittedRect: lastCanvasFittedRect,
                                            viewportSize: lastCanvasViewportSize
                                        )
                                    }
                                } label: {
                                    Image(systemName: "plus.magnifyingglass")
                                        .font(.system(size: 12, weight: .medium))
                                        .frame(width: 24, height: 22)
                                }
                                .buttonStyle(.plain)
                                .disabled(zoomScale >= ScanCanvasZoom.maxScale - 0.001)
                                .help("Zoom In (⌘+ or Scroll Up)")
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(.regularMaterial, in: Capsule())
                            .overlay(Capsule().strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.75))
                            .shadow(color: .black.opacity(0.16), radius: 6, y: 2)
                            .padding(12)
                        }
                    }

                    // Floating crop helper pill while Crop mode is active
                    if isCropping {
                        VStack {
                            HStack(spacing: 8) {
                                Label("Drag corners or edges to crop", systemImage: "crop")
                                    .font(.system(size: 11.5, weight: .medium))
                                    .foregroundStyle(.secondary)
                                Spacer(minLength: 4)
                                Button {
                                    isAutoCropping = true
                                    Task {
                                        _ = await store.autoCropSelectedScannedPage()
                                        isAutoCropping = false
                                    }
                                } label: {
                                    Label(isAutoCropping ? "Detecting…" : "Auto-Detect", systemImage: "sparkles.rectangle.stack")
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .disabled(isAutoCropping)

                                Button("Reset") {
                                    store.updateSelectedScannedPage { $0.cropRect = .full }
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .disabled(page.cropRect.isFullImage)

                                Button("Done") {
                                    withAnimation(.easeInOut(duration: 0.16)) {
                                        isCropping = false
                                    }
                                }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .background(.regularMaterial, in: Capsule())
                            .overlay(Capsule().strokeBorder(Color.primary.opacity(0.1)))
                            .padding(.top, 10)
                            .padding(.horizontal, 14)

                            Spacer()
                        }
                    }
                } else {
                    VStack(spacing: 10) {
                        Image(systemName: "scanner")
                            .font(.system(size: 36, weight: .light))
                            .foregroundStyle(.secondary)
                        Text("Driverless Canon MX490 Scanning")
                            .font(.system(size: 14.5, weight: .semibold))
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                        Text("Place a page on the Flatbed or load sheets into the Top Feeder (ADF),\nchoose your resolution and filter, and click Scan.")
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

            // Genius Scan-Style 5-Swatch Intensity & Quick Filter Bar (when a page is active)
            if let page = selectedPage {
                quickFilterDock(page)
                    .padding(.horizontal, 18)
            }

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
                                    if let cg = ScanImageProcessor.renderProcessedCGImage(for: page, maxDimension: 180) {
                                        Image(nsImage: NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height)))
                                            .resizable()
                                            .scaledToFill()
                                            .frame(width: 50, height: 64)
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
                .frame(height: 90)
            }

            // Status footer
            if let msg = exportBanner ?? store.scanProgressMessage {
                let isErr = exportBanner == nil && store.scanProgressIsError
                HStack(alignment: .top, spacing: 6) {
                    if isErr {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 11.5))
                            .foregroundStyle(PixmaTheme.dangerRed)
                            .padding(.top, 1)
                    }
                    Text(msg)
                        .font(.system(size: 11.5, weight: isErr ? .medium : .regular))
                        .foregroundStyle(isErr ? PixmaTheme.dangerRed : .secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                }
                .padding(.horizontal, 18)
                .padding(.bottom, 10)
            } else {
                Spacer().frame(height: 8)
            }
        }
    }

    // MARK: - Genius Scan-Style 5-Swatch Intensity + Filter Mode Bar

    private func quickFilterDock(_ page: ScannedPage) -> some View {
        VStack(spacing: 8) {
            // Row 1: 5 Tonal Intensity Swatches (Darkest -> Lightest) + Quick "+ Scan" button
            HStack(spacing: 12) {
                Spacer(minLength: 0)

                IntensitySwatchStrip(
                    selection: Binding(
                        get: { page.filterIntensity },
                        set: { v in store.updateSelectedScannedPage { $0.filterIntensity = v } }
                    ),
                    swatchSize: 28,
                    spacing: 10
                )

                Spacer(minLength: 0)

                Button {
                    exportBanner = nil
                    Task { await store.startScan() }
                } label: {
                    Image(systemName: "plus.viewfinder")
                        .font(.system(size: 14, weight: .semibold))
                        .frame(width: 30, height: 30)
                }
                .buttonStyle(.borderedProminent)
                .clipShape(Circle())
                .disabled(store.selectedPrinter == nil || store.isScanning)
                .help("Scan another page into this document")
            }

            // Row 2: Rotate | [B/W | Color | Gray | Photo] | Crop & Delete
            HStack(spacing: 10) {
                Button {
                    store.updateSelectedScannedPage { $0.rotationDegrees = ($0.rotationDegrees + 90) % 360 }
                } label: {
                    Image(systemName: "rotate.right")
                        .font(.system(size: 13, weight: .medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("Rotate Page 90° Clockwise")

                Button {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        isCropping.toggle()
                    }
                } label: {
                    Image(systemName: "crop")
                        .font(.system(size: 13, weight: .medium))
                }
                .buttonStyle(.bordered)
                .tint(isCropping || !page.cropRect.isFullImage ? Color.accentColor : nil)
                .controlSize(.small)
                .help(isCropping ? "Finish Cropping" : "Crop Page")

                Picker("Filter", selection: Binding(
                    get: { page.postColorMode },
                    set: { v in store.updateSelectedScannedPage { $0.postColorMode = v } }
                )) {
                    ForEach(ScanPostColorMode.allCases) { mode in
                        Text(mode.shortLabel).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(maxWidth: 320)

                if store.scannedPages.count > 1 {
                    Button {
                        store.applySelectedPageFilterToAllPages()
                    } label: {
                        Image(systemName: "square.stack.3d.up")
                            .font(.system(size: 13, weight: .medium))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help("Apply current filter & intensity to all \(store.scannedPages.count) pages")
                }

                Button(role: .destructive) {
                    isCropping = false
                    store.deleteScannedPage(id: page.id)
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 13, weight: .medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("Delete Page \(page.pageNumber)")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }

    private func scanPageHeaderText(_ page: ScannedPage) -> some View {
        HStack(spacing: 6) {
            Text("Page \(page.pageNumber) of \(store.scannedPages.count)")
                .font(.system(size: 13, weight: .semibold))
                .lineLimit(1)
            let cropSuffix = page.cropRect.isFullImage ? "" : " · Cropped"
            Text("· \(page.dpi) DPI · \(page.postColorMode.shortLabel) (\(Self.intensityLabel(page.filterIntensity)))\(cropSuffix)")
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
        }
    }

    @ViewBuilder
    private func scanPageActionButtons(_ page: ScannedPage) -> some View {
        Button {
            withAnimation(.easeInOut(duration: 0.16)) {
                isCropping.toggle()
            }
        } label: {
            Label(isCropping ? "Done" : "Crop", systemImage: "crop")
        }
        .tint(isCropping ? Color.accentColor : nil)
        .help("Toggle interactive page crop")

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

        Button {
            saveScannedDocument()
        } label: { Label("Save As…", systemImage: "square.and.arrow.down") }
            .buttonStyle(.borderedProminent)
            .help("Save scanned document (⌘S)")

        Button {
            openImageImportPanel()
        } label: { Image(systemName: "photo.badge.plus") }
            .help("Import another image into this scan batch")
    }

    // MARK: - Right: Scan Settings, CoreImage Adjustments & Export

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

                    LabeledControl("Default Filter") {
                        Picker("Default Filter", selection: $store.scanSettings.postColorMode) {
                            ForEach(ScanPostColorMode.allCases) { m in
                                Text(m.shortLabel).tag(m)
                            }
                        }
                        .pickerStyle(.segmented)
                    }

                    HStack(spacing: 8) {
                        Text("Intensity")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                        Spacer(minLength: 4)
                        IntensitySwatchStrip(
                            selection: $store.scanSettings.filterIntensity,
                            swatchSize: 20,
                            spacing: 6
                        )
                    }

                    Toggle(isOn: $store.scanSettings.autoCropOnScan) {
                        Text("Auto-Crop Page Edges")
                            .font(.system(size: 12))
                            .fixedSize(horizontal: false, vertical: true)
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
                                isCropping = false
                                store.updateSelectedScannedPage { $0.resetEnhancements() }
                            }
                            .buttonStyle(.link)
                            .font(.system(size: 11))
                            .fixedSize(horizontal: true, vertical: false)
                        }

                        LabeledControl("Filter") {
                            Picker("Filter", selection: Binding(
                                get: { page.postColorMode },
                                set: { v in store.updateSelectedScannedPage { $0.postColorMode = v } }
                            )) {
                                ForEach(ScanPostColorMode.allCases) { m in
                                    Text(m.shortLabel).tag(m)
                                }
                            }
                            .pickerStyle(.segmented)
                        }

                        HStack(spacing: 8) {
                            VStack(alignment: .leading, spacing: 1) {
                                Text("Tone Level")
                                    .font(.system(size: 11.5))
                                Text(Self.intensityLabel(page.filterIntensity))
                                    .font(.system(size: 10, design: .monospaced))
                                    .foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 4)
                            IntensitySwatchStrip(
                                selection: Binding(
                                    get: { page.filterIntensity },
                                    set: { v in store.updateSelectedScannedPage { $0.filterIntensity = v } }
                                ),
                                swatchSize: 22,
                                spacing: 6
                            )
                        }

                        // Crop Quick Controls
                        HStack(spacing: 6) {
                            Text("Crop")
                                .font(.system(size: 11.5))
                            Spacer(minLength: 4)
                            Button(isCropping ? "Done" : "Edit") {
                                withAnimation(.easeInOut(duration: 0.16)) {
                                    isCropping.toggle()
                                }
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)

                            Button(isAutoCropping ? "…" : "Auto") {
                                isAutoCropping = true
                                Task {
                                    _ = await store.autoCropSelectedScannedPage()
                                    isAutoCropping = false
                                }
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                            .disabled(isAutoCropping)

                            if !page.cropRect.isFullImage {
                                Button("Full") {
                                    store.updateSelectedScannedPage { $0.cropRect = .full }
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.mini)
                            }
                        }

                        Divider()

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

                        VStack(alignment: .leading, spacing: 2) {
                            HStack {
                                Text("Sharpness").font(.system(size: 11.5))
                                Spacer()
                                Text(String(format: "%.2f", page.sharpness)).font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary)
                            }
                            Slider(value: Binding(
                                get: { page.sharpness },
                                set: { v in store.updateSelectedScannedPage { $0.sharpness = v } }
                            ), in: 0.0...1.5)
                        }

                        VStack(alignment: .leading, spacing: 2) {
                            HStack {
                                Text("Straighten").font(.system(size: 11.5))
                                Spacer()
                                Text(String(format: "%+.1f°", page.straightenDegrees)).font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary)
                            }
                            Slider(value: Binding(
                                get: { page.straightenDegrees },
                                set: { v in store.updateSelectedScannedPage { $0.straightenDegrees = v } }
                            ), in: -15.0...15.0)
                        }

                        if store.scannedPages.count > 1 {
                            HStack(spacing: 6) {
                                Text("Page Order")
                                    .font(.system(size: 11.5))
                                Spacer(minLength: 4)
                                Button {
                                    store.moveScannedPage(id: page.id, direction: -1)
                                } label: {
                                    Image(systemName: "chevron.left")
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.mini)
                                .disabled(page.pageNumber <= 1)
                                .help("Move page earlier in document")

                                Text("\(page.pageNumber) / \(store.scannedPages.count)")
                                    .font(.system(size: 10.5, design: .monospaced))
                                    .foregroundStyle(.secondary)

                                Button {
                                    store.moveScannedPage(id: page.id, direction: 1)
                                } label: {
                                    Image(systemName: "chevron.right")
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.mini)
                                .disabled(page.pageNumber >= store.scannedPages.count)
                                .help("Move page later in document")
                            }

                            Button {
                                store.applySelectedPageFilterToAllPages()
                            } label: {
                                Label("Apply Filter to All \(store.scannedPages.count) Pages", systemImage: "square.stack.3d.up")
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .padding(.top, 2)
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
                exportBanner = nil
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
                            Picker("Format", selection: exportFormatBinding) {
                                ForEach(ScanExportFormat.allCases) { f in
                                    Text(f.rawValue).tag(f)
                                }
                            }
                        }

                        Toggle(isOn: $stitchAsSingleDocument) {
                            VStack(alignment: .leading, spacing: 1) {
                                Text("Stitch Pages as One Document")
                                    .font(.system(size: 12, weight: .medium))
                                Text(stitchModeDescription)
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .toggleStyle(.switch)
                        .controlSize(.small)

                        HStack(spacing: 8) {
                            Button("Clear All", role: .destructive) {
                                isCropping = false
                                resetZoom()
                                store.scannedPages.removeAll()
                                store.selectedScannedPageID = nil
                            }
                            .buttonStyle(.bordered)
                            .fixedSize(horizontal: true, vertical: false)

                            Button {
                                saveScannedDocument()
                            } label: {
                                Label("Save As…", systemImage: "square.and.arrow.down")
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.borderedProminent)
                        }
                    }
                }
            }
        }
    }

    // MARK: - Helpers & Panels

    private var previewMaxDimension: CGFloat? {
        if zoomScale <= 1.25 { return 1400 }
        if zoomScale <= 2.5 { return 2400 }
        return nil
    }

    private func resetZoom() {
        zoomScale = 1.0
        panOffset = .zero
        panDragStart = nil
    }

    private func applyZoom(
        to targetScale: CGFloat,
        around anchor: CGPoint?,
        fittedRect: CGRect,
        viewportSize: CGSize
    ) {
        let effectiveFitted = fittedRect.width > 1 ? fittedRect : CGRect(x: 0, y: 0, width: 400, height: 500)
        let effectiveViewport = viewportSize.width > 1 ? viewportSize : effectiveFitted.size
        let result = ScanCanvasZoom.zoomed(
            currentScale: zoomScale,
            currentPan: panOffset,
            to: targetScale,
            around: anchor,
            fittedRect: effectiveFitted,
            viewportSize: effectiveViewport
        )
        zoomScale = result.scale
        panOffset = result.pan
    }

    private static func intensityLabel(_ level: Int) -> String {
        switch level {
        case 1: return "Darkest"
        case 2: return "Dark"
        case 3: return "Balanced"
        case 4: return "Light"
        default: return "Lightest"
        }
    }

    private static func aspectFitRect(imageSize: CGSize, in bounds: CGRect) -> CGRect {
        guard imageSize.width > 0, imageSize.height > 0, bounds.width > 0, bounds.height > 0 else {
            return bounds
        }
        let scale = min(bounds.width / imageSize.width, bounds.height / imageSize.height)
        let w = imageSize.width * scale
        let h = imageSize.height * scale
        return CGRect(
            x: bounds.midX - w / 2,
            y: bounds.midY - h / 2,
            width: w,
            height: h
        )
    }

    private func copySelectedPageToClipboard() {
        guard let page = selectedPage, let cg = ScanImageProcessor.renderProcessedCGImage(for: page) else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.writeObjects([NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))])
        exportBanner = "Copied Page \(page.pageNumber) to clipboard."
    }

    private func openImageImportPanel() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.jpeg, .png, .tiff, .heic, .bmp, .webP]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.message = "Select image(s) to enhance, crop, or combine with scanned pages"
        if panel.runModal() == .OK {
            exportBanner = nil
            for url in panel.urls {
                store.importImageIntoScanStudio(url: url)
            }
        }
    }

    private var stitchModeDescription: String {
        if exportFormat == .pdf {
            return stitchAsSingleDocument
                ? "Combines all scanned pages into one multi-page PDF."
                : "Saves each page as its own numbered PDF file."
        } else {
            let ext = exportFormat.fileExtension.uppercased()
            return stitchAsSingleDocument
                ? "Stitches all pages vertically into one continuous \(ext) image."
                : "Saves each page as a separate numbered \(ext) file."
        }
    }

    private func saveScannedDocument() {
        guard !store.scannedPages.isEmpty else { return }
        let panel = NSSavePanel()
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd_HHmm"
        let currentFmt = exportFormat
        panel.nameFieldStringValue = "Canon_MX490_Scan_\(formatter.string(from: Date())).\(currentFmt.fileExtension)"
        panel.allowedContentTypes = [Self.utType(for: currentFmt)]
        panel.canCreateDirectories = true

        let accessory = SaveExportAccessoryController(
            panel: panel,
            pageCount: store.scannedPages.count,
            initialFormat: currentFmt,
            initialStitch: stitchAsSingleDocument,
            onFormatChanged: { newFmt in
                exportFormatRaw = newFmt.rawValue
            },
            onStitchChanged: { newStitch in
                stitchAsSingleDocument = newStitch
            }
        )
        panel.accessoryView = accessory.view

        let response = withExtendedLifetime(accessory) {
            panel.runModal()
        }
        if response == .OK, let url = panel.url {
            let chosenFormat = exportFormat
            let chosenStitch = stitchAsSingleDocument
            do {
                try ScanImageProcessor.exportPages(
                    store.scannedPages,
                    format: chosenFormat,
                    stitchAsSingleDocument: chosenStitch,
                    to: url
                )
                let n = store.scannedPages.count
                if n > 1 && !chosenStitch {
                    exportBanner = "Saved \(n) separate \(chosenFormat.fileExtension.uppercased()) files in \(url.deletingLastPathComponent().lastPathComponent)."
                } else if n > 1 && chosenFormat != .pdf {
                    exportBanner = "Saved stitched \(n)-page image as \(url.lastPathComponent)."
                } else if n > 1 {
                    exportBanner = "Saved \(n)-page PDF as \(url.lastPathComponent)."
                } else {
                    exportBanner = "Saved \(url.lastPathComponent)."
                }
            } catch {
                exportBanner = "Export failed: \(error.localizedDescription)"
            }
        }
    }

    private static func utType(for format: ScanExportFormat) -> UTType {
        switch format {
        case .pdf: return .pdf
        case .jpeg: return .jpeg
        case .png: return .png
        case .tiff: return .tiff
        }
    }
}

// MARK: - 5-Level Tonal Intensity Swatch Selector (Darkest -> Lightest)

private struct IntensitySwatchStrip: View {
    @Binding var selection: Int
    var swatchSize: CGFloat = 28
    var spacing: CGFloat = 10

    private static let levels: [(level: Int, gray: Double, label: String)] = [
        (1, 0.13, "Level 1 — Darkest / Bold"),
        (2, 0.34, "Level 2 — Dark"),
        (3, 0.56, "Level 3 — Balanced"),
        (4, 0.78, "Level 4 — Light"),
        (5, 0.94, "Level 5 — Lightest / Clean"),
    ]

    var body: some View {
        HStack(spacing: spacing) {
            ForEach(Self.levels, id: \.level) { item in
                let isSelected = selection == item.level
                Button {
                    selection = item.level
                } label: {
                    RoundedRectangle(cornerRadius: max(4, swatchSize * 0.22), style: .continuous)
                        .fill(Color(white: item.gray))
                        .frame(width: swatchSize, height: swatchSize)
                        .overlay(
                            RoundedRectangle(cornerRadius: max(4, swatchSize * 0.22), style: .continuous)
                                .strokeBorder(
                                    isSelected ? Color.accentColor : Color.primary.opacity(0.22),
                                    lineWidth: isSelected ? 2.4 : 1
                                )
                        )
                        .shadow(color: isSelected ? Color.accentColor.opacity(0.32) : .black.opacity(0.12), radius: isSelected ? 4 : 1.5, y: 1)
                        .scaleEffect(isSelected ? 1.07 : 1.0)
                        .animation(.easeOut(duration: 0.12), value: isSelected)
                }
                .buttonStyle(.plain)
                .help(item.label)
            }
        }
    }
}

// MARK: - Interactive Draggable Corner & Edge Crop Overlay

private struct InteractiveCropOverlay: View {
    let imageRect: CGRect
    @Binding var cropRect: ScanCropRect

    @State private var dragStartCrop: ScanCropRect?

    private enum Handle {
        case topLeft, topRight, bottomLeft, bottomRight
        case top, bottom, left, right
        case move
    }

    private var pixelBox: CGRect {
        let c = cropRect.clamped()
        return CGRect(
            x: imageRect.minX + c.x * imageRect.width,
            y: imageRect.minY + c.y * imageRect.height,
            width: c.width * imageRect.width,
            height: c.height * imageRect.height
        )
    }

    var body: some View {
        let box = pixelBox
        ZStack(alignment: .topLeading) {
            // Dimmed mask outside the selected crop box
            Path { path in
                path.addRect(imageRect)
                path.addRect(box)
            }
            .fill(Color.black.opacity(0.48), style: FillStyle(eoFill: true))
            .allowsHitTesting(false)

            // Interior drag-to-move region + rule-of-thirds grid + border
            ZStack {
                Color.clear
                    .contentShape(Rectangle())
                    .gesture(dragGesture(for: .move))

                // Rule of thirds guides
                Path { p in
                    let w = box.width
                    let h = box.height
                    p.move(to: CGPoint(x: w / 3, y: 0))
                    p.addLine(to: CGPoint(x: w / 3, y: h))
                    p.move(to: CGPoint(x: 2 * w / 3, y: 0))
                    p.addLine(to: CGPoint(x: 2 * w / 3, y: h))
                    p.move(to: CGPoint(x: 0, y: h / 3))
                    p.addLine(to: CGPoint(x: w, y: h / 3))
                    p.move(to: CGPoint(x: 0, y: 2 * h / 3))
                    p.addLine(to: CGPoint(x: w, y: 2 * h / 3))
                }
                .stroke(Color.white.opacity(0.32), lineWidth: 0.75)
                .allowsHitTesting(false)

                Rectangle()
                    .strokeBorder(Color.white, lineWidth: 1.8)
                    .allowsHitTesting(false)
            }
            .frame(width: box.width, height: box.height)
            .position(x: box.midX, y: box.midY)

            // Edge midpoint handles
            edgeHandle(at: CGPoint(x: box.midX, y: box.minY), horizontal: true, handle: .top)
            edgeHandle(at: CGPoint(x: box.midX, y: box.maxY), horizontal: true, handle: .bottom)
            edgeHandle(at: CGPoint(x: box.minX, y: box.midY), horizontal: false, handle: .left)
            edgeHandle(at: CGPoint(x: box.maxX, y: box.midY), horizontal: false, handle: .right)

            // Corner handles
            cornerHandle(at: CGPoint(x: box.minX, y: box.minY), handle: .topLeft)
            cornerHandle(at: CGPoint(x: box.maxX, y: box.minY), handle: .topRight)
            cornerHandle(at: CGPoint(x: box.minX, y: box.maxY), handle: .bottomLeft)
            cornerHandle(at: CGPoint(x: box.maxX, y: box.maxY), handle: .bottomRight)
        }
        .coordinateSpace(name: "cropCanvas")
    }

    private func cornerHandle(at pt: CGPoint, handle: Handle) -> some View {
        Circle()
            .fill(Color.white)
            .overlay(Circle().strokeBorder(Color.accentColor, lineWidth: 2.2))
            .shadow(color: .black.opacity(0.35), radius: 3, y: 1)
            .frame(width: 15, height: 15)
            .padding(6)
            .contentShape(Rectangle())
            .position(pt)
            .gesture(dragGesture(for: handle))
    }

    private func edgeHandle(at pt: CGPoint, horizontal: Bool, handle: Handle) -> some View {
        Capsule()
            .fill(Color.white)
            .overlay(Capsule().strokeBorder(Color.black.opacity(0.35), lineWidth: 0.75))
            .frame(width: horizontal ? 24 : 5, height: horizontal ? 5 : 24)
            .padding(7)
            .contentShape(Rectangle())
            .position(pt)
            .gesture(dragGesture(for: handle))
    }

    private func dragGesture(for handle: Handle) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named("cropCanvas"))
            .onChanged { value in
                guard imageRect.width > 1, imageRect.height > 1 else { return }
                let start = dragStartCrop ?? cropRect.clamped()
                if dragStartCrop == nil { dragStartCrop = start }

                let dx = Double(value.translation.width / imageRect.width)
                let dy = Double(value.translation.height / imageRect.height)
                let minSpan = 0.08

                var x0 = start.x
                var y0 = start.y
                var x1 = start.x + start.width
                var y1 = start.y + start.height

                switch handle {
                case .move:
                    let nx = max(0, min(start.x + dx, 1.0 - start.width))
                    let ny = max(0, min(start.y + dy, 1.0 - start.height))
                    cropRect = ScanCropRect(x: nx, y: ny, width: start.width, height: start.height)
                    return
                case .topLeft:
                    x0 = max(0, min(x0 + dx, x1 - minSpan))
                    y0 = max(0, min(y0 + dy, y1 - minSpan))
                case .topRight:
                    x1 = min(1, max(x1 + dx, x0 + minSpan))
                    y0 = max(0, min(y0 + dy, y1 - minSpan))
                case .bottomLeft:
                    x0 = max(0, min(x0 + dx, x1 - minSpan))
                    y1 = min(1, max(y1 + dy, y0 + minSpan))
                case .bottomRight:
                    x1 = min(1, max(x1 + dx, x0 + minSpan))
                    y1 = min(1, max(y1 + dy, y0 + minSpan))
                case .top:
                    y0 = max(0, min(y0 + dy, y1 - minSpan))
                case .bottom:
                    y1 = min(1, max(y1 + dy, y0 + minSpan))
                case .left:
                    x0 = max(0, min(x0 + dx, x1 - minSpan))
                case .right:
                    x1 = min(1, max(x1 + dx, x0 + minSpan))
                }

                cropRect = ScanCropRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0).clamped()
            }
            .onEnded { _ in
                dragStartCrop = nil
            }
    }
}

// MARK: - Native AppKit Scroll-Wheel, Pinch & Keyboard Shortcut Monitor for Scan Canvas

private struct ScanCanvasEventMonitor: NSViewRepresentable {
    var isActive: Bool
    var onScrollZoom: (CGFloat, CGPoint) -> Void
    var onZoomIn: () -> Void
    var onZoomOut: () -> Void
    var onZoomReset: () -> Void
    var onSaveAs: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        context.coordinator.attach(to: view)
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.parent = self
        context.coordinator.attach(to: nsView)
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.detach()
    }

    @MainActor
    final class Coordinator {
        var parent: ScanCanvasEventMonitor
        private weak var hostView: NSView?
        private nonisolated(unsafe) var monitorToken: Any?

        init(parent: ScanCanvasEventMonitor) {
            self.parent = parent
        }

        func attach(to view: NSView) {
            hostView = view
            guard monitorToken == nil else { return }
            monitorToken = NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel, .magnify, .keyDown]) { [weak self] event in
                self?.handle(event) ?? event
            }
        }

        func detach() {
            if let token = monitorToken {
                NSEvent.removeMonitor(token)
                monitorToken = nil
            }
            hostView = nil
        }

        deinit {
            if let token = monitorToken {
                NSEvent.removeMonitor(token)
            }
        }

        private func handle(_ event: NSEvent) -> NSEvent? {
            guard parent.isActive,
                  let view = hostView,
                  let window = view.window,
                  !view.isHiddenOrHasHiddenAncestor,
                  window.isVisible,
                  window.attachedSheet == nil else {
                return event
            }

            switch event.type {
            case .scrollWheel:
                guard event.window === window else { return event }
                let localPt = view.convert(event.locationInWindow, from: nil)
                guard view.bounds.contains(localPt) else { return event }
                // Ignore trackpad coast/momentum tail to prevent zoom overshoot
                if !event.momentumPhase.isEmpty { return nil }
                let rawDelta = event.scrollingDeltaY
                guard abs(rawDelta) > 0.001 else { return event }
                let physicalDelta = event.isDirectionInvertedFromDevice ? -rawDelta : rawDelta
                let factor: CGFloat
                if event.hasPreciseScrollingDeltas {
                    factor = CGFloat(exp(max(-0.45, min(0.45, physicalDelta * 0.008))))
                } else {
                    let steps = max(-6.0, min(6.0, physicalDelta))
                    factor = CGFloat(pow(1.12, steps))
                }
                let swiftUIPoint = CGPoint(
                    x: localPt.x,
                    y: view.isFlipped ? localPt.y : (view.bounds.height - localPt.y)
                )
                parent.onScrollZoom(factor, swiftUIPoint)
                return nil

            case .magnify:
                guard event.window === window else { return event }
                let localPt = view.convert(event.locationInWindow, from: nil)
                guard view.bounds.contains(localPt) else { return event }
                let factor = max(0.5, 1.0 + event.magnification)
                let swiftUIPoint = CGPoint(
                    x: localPt.x,
                    y: view.isFlipped ? localPt.y : (view.bounds.height - localPt.y)
                )
                parent.onScrollZoom(factor, swiftUIPoint)
                return nil

            case .keyDown:
                guard window.isKeyWindow else { return event }
                let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
                let chars = event.charactersIgnoringModifiers ?? ""
                let isEditingText = (window.firstResponder is NSText)

                let isCommandOnly = mods.contains(.command) && !mods.contains(.control) && !mods.contains(.option)
                let isBareKey = mods.subtracting([.shift, .numericPad]).isEmpty && !isEditingText

                if isCommandOnly && (chars == "s" || chars == "S") {
                    parent.onSaveAs()
                    return nil
                }

                if isCommandOnly || isBareKey {
                    switch chars {
                    case "+", "=":
                        parent.onZoomIn()
                        return nil
                    case "-", "_":
                        parent.onZoomOut()
                        return nil
                    case "0":
                        parent.onZoomReset()
                        return nil
                    default:
                        break
                    }
                }
                return event

            default:
                return event
            }
        }
    }
}

// MARK: - Native NSSavePanel Format & Stitch Accessory View

@MainActor
private final class SaveExportAccessoryController: NSObject {
    let view: NSView
    private weak var panel: NSSavePanel?
    private let pageCount: Int
    private let formatPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let stitchCheckbox = NSButton(checkboxWithTitle: "", target: nil, action: nil)
    private let onFormatChanged: (ScanExportFormat) -> Void
    private let onStitchChanged: (Bool) -> Void
    private var selectedFormat: ScanExportFormat

    init(
        panel: NSSavePanel,
        pageCount: Int,
        initialFormat: ScanExportFormat,
        initialStitch: Bool,
        onFormatChanged: @escaping (ScanExportFormat) -> Void,
        onStitchChanged: @escaping (Bool) -> Void
    ) {
        self.panel = panel
        self.pageCount = pageCount
        self.selectedFormat = initialFormat
        self.onFormatChanged = onFormatChanged
        self.onStitchChanged = onStitchChanged

        let container = NSView(frame: NSRect(x: 0, y: 0, width: 380, height: pageCount > 1 ? 66 : 38))
        self.view = container
        super.init()

        let formatLabel = NSTextField(labelWithString: "Format:")
        formatLabel.font = .systemFont(ofSize: 12.5)
        formatLabel.translatesAutoresizingMaskIntoConstraints = false

        for fmt in ScanExportFormat.allCases {
            formatPopup.addItem(withTitle: fmt.rawValue)
        }
        formatPopup.selectItem(withTitle: initialFormat.rawValue)
        formatPopup.target = self
        formatPopup.action = #selector(formatDidChange)
        formatPopup.translatesAutoresizingMaskIntoConstraints = false

        container.addSubview(formatLabel)
        container.addSubview(formatPopup)

        var constraints: [NSLayoutConstraint] = [
            formatLabel.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 16),
            formatLabel.topAnchor.constraint(equalTo: container.topAnchor, constant: 10),
            formatPopup.leadingAnchor.constraint(equalTo: formatLabel.trailingAnchor, constant: 8),
            formatPopup.centerYAnchor.constraint(equalTo: formatLabel.centerYAnchor),
            formatPopup.widthAnchor.constraint(greaterThanOrEqualToConstant: 180),
        ]

        if pageCount > 1 {
            stitchCheckbox.state = initialStitch ? .on : .off
            stitchCheckbox.target = self
            stitchCheckbox.action = #selector(stitchDidChange)
            stitchCheckbox.translatesAutoresizingMaskIntoConstraints = false
            updateStitchTitle()
            container.addSubview(stitchCheckbox)
            constraints += [
                stitchCheckbox.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 16),
                stitchCheckbox.topAnchor.constraint(equalTo: formatLabel.bottomAnchor, constant: 10),
            ]
        }

        NSLayoutConstraint.activate(constraints)
    }

    private func updateStitchTitle() {
        if selectedFormat == .pdf {
            stitchCheckbox.title = "Stitch \(pageCount) pages into one multi-page PDF"
        } else {
            stitchCheckbox.title = "Stitch \(pageCount) pages vertically into one \(selectedFormat.fileExtension.uppercased()) image"
        }
    }

    @objc private func formatDidChange() {
        guard let title = formatPopup.selectedItem?.title,
              let fmt = ScanExportFormat(rawValue: title) else { return }
        selectedFormat = fmt
        onFormatChanged(fmt)
        updateStitchTitle()

        if let panel {
            let utType: UTType = switch fmt {
            case .pdf: .pdf
            case .jpeg: .jpeg
            case .png: .png
            case .tiff: .tiff
            }
            panel.allowedContentTypes = [utType]
            let current = panel.nameFieldStringValue
            let base = (current as NSString).deletingPathExtension
            if !base.isEmpty {
                panel.nameFieldStringValue = "\(base).\(fmt.fileExtension)"
            }
        }
    }

    @objc private func stitchDidChange() {
        onStitchChanged(stitchCheckbox.state == .on)
    }
}
