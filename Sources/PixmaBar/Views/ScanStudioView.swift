import SwiftUI
import AppKit
import UniformTypeIdentifiers
import PixmaCore

/// End-to-End Zero-Driver WSD Scan Studio (Platen & Multi-Page ADF) with Genius Scan-style
/// adaptive B/W / Color / Gray / Photo filters, 5-level tonal intensity swatches, interactive
/// drag-handle & Vision auto-cropping, fine straighten & sharpness sliders, multi-page filmstrip,
/// and PDF/JPEG/PNG/TIFF export.
public struct ScanStudioView: View {
    private enum ScanInspectorTab: String, CaseIterable, Identifiable {
        case scan = "New Scan"
        case page = "Page"
        case export = "Export"
        var id: String { rawValue }
    }

    @Bindable public var store: PrinterStore
    @AppStorage("pixmabar.scanExportFormat") private var exportFormatRaw: String = ScanExportFormat.pdf.rawValue
    @AppStorage("pixmabar.scanExportMode") private var exportModeRaw: String = ScanExportMode.combined.rawValue
    @AppStorage("pixmabar.scanExportScale") private var exportScaleRaw: Int = ScanExportScale.percent100.rawValue
    @AppStorage("pixmabar.scanApplyLiveZoom") private var applyLiveZoomOnExport: Bool = true
    @AppStorage("pixmabar.scanSeparateInSubfolder") private var separateFilesInSubfolder: Bool = true
    @State private var inspectorTab: ScanInspectorTab = .scan
    @State private var exportBanner: String?
    @State private var lastLocalExportURL: URL?
    @State private var showGoogleDriveSheet: Bool = false
    @State private var isCropping: Bool = false
    @State private var isAutoCropping: Bool = false
    @State private var panDragStart: CGSize? = nil
    @State private var lastCanvasFittedRect: CGRect = .zero
    @State private var lastCanvasAvailableRect: CGRect = .zero
    @State private var lastCanvasViewportSize: CGSize = .zero
    @State private var lastCanvasBounds: CGRect = .zero

    private var exportFormat: ScanExportFormat {
        ScanExportFormat(rawValue: exportFormatRaw) ?? .pdf
    }

    private var exportFormatBinding: Binding<ScanExportFormat> {
        Binding(
            get: { ScanExportFormat(rawValue: exportFormatRaw) ?? .pdf },
            set: { exportFormatRaw = $0.rawValue }
        )
    }

    private var exportMode: ScanExportMode {
        ScanExportMode(rawValue: exportModeRaw) ?? .combined
    }

    private var exportModeBinding: Binding<ScanExportMode> {
        Binding(
            get: { ScanExportMode(rawValue: exportModeRaw) ?? .combined },
            set: { exportModeRaw = $0.rawValue }
        )
    }

    private var exportScale: ScanExportScale {
        ScanExportScale(rawValue: exportScaleRaw) ?? .percent100
    }

    private var exportScaleBinding: Binding<ScanExportScale> {
        Binding(
            get: { ScanExportScale(rawValue: exportScaleRaw) ?? .percent100 },
            set: { exportScaleRaw = $0.rawValue }
        )
    }

    private var resolvedExportTarget: (pages: [ScannedPage], stitchAsSingleDocument: Bool) {
        ScanImageProcessor.resolveExportTarget(
            allPages: store.scannedPages,
            selectedPageID: selectedPage?.id,
            mode: exportMode
        )
    }

    private var currentViewport: ScanViewportState {
        selectedPage?.viewportState ?? .identity
    }

    private var zoomScale: CGFloat {
        CGFloat(currentViewport.zoomScale)
    }

    private var panOffset: CGSize {
        currentViewport.panOffset
    }

    private var zoomedPages: [ScannedPage] {
        store.scannedPages.filter(\.viewportState.isZoomed)
    }

    private var isZoomedFramingActive: Bool {
        !isCropping && currentViewport.isZoomed
    }

    private var hasAnyZoomedPage: Bool {
        !isCropping && !zoomedPages.isEmpty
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
                            idealWidth: max(380, geo.size.width - 335),
                            maxWidth: .infinity,
                            maxHeight: .infinity
                        )

                    inspectorSidebar(pinnedScroll: true)
                        .frame(minWidth: 290, idealWidth: 325, maxWidth: 400, maxHeight: .infinity)
                }
            } else {
                ScrollView {
                    VStack(spacing: 0) {
                        canvasAndFilmstrip
                            .frame(height: max(380, min(520, geo.size.height * 0.58)))
                        Divider()
                        inspectorSidebar(pinnedScroll: false)
                    }
                }
            }
        }
        .onAppear {
            if !store.scannedPages.isEmpty && inspectorTab == .scan {
                inspectorTab = .page
            }
        }
        .onChange(of: store.scannedPages.count) { oldCount, newCount in
            if oldCount == 0 && newCount > 0 && !store.timedScanState.isActive {
                inspectorTab = .page
            } else if newCount == 0 && !store.timedScanState.isActive {
                inspectorTab = .scan
            }
        }
        .onChange(of: store.selectedScannedPageID) { _, _ in
            isCropping = false
            panDragStart = nil
        }
        .sheet(isPresented: $showGoogleDriveSheet) {
            GoogleDriveUploadSheet(
                store: store,
                selectedPageID: selectedPage?.id,
                exportMode: exportModeBinding,
                exportFormat: exportFormatBinding,
                exportScale: exportScaleBinding,
                applyLiveZoom: $applyLiveZoomOnExport,
                separateFilesInSubfolder: $separateFilesInSubfolder,
                onUploaded: { summary in
                    lastLocalExportURL = nil
                    exportBanner = summary
                }
            )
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
                                .interpolation(.high)
                                .antialiased(true)
                                .resizable()
                                .frame(width: displayRect.width, height: displayRect.height)
                                .clipShape(RoundedRectangle(cornerRadius: isCropping ? 2 : 4))
                                .shadow(color: .black.opacity(0.18), radius: 14, y: 6)
                                .position(x: displayRect.midX, y: displayRect.midY)
                                .onTapGesture(count: 2) {
                                    guard !isCropping else { return }
                                    withAnimation(.easeInOut(duration: 0.16)) {
                                        if abs(zoomScale - 1.0) < 0.05 {
                                            applyZoom(
                                                to: 2.0,
                                                around: nil,
                                                fittedRect: fittedRect,
                                                availableRect: availableRect,
                                                canvasBounds: CGRect(origin: .zero, size: canvasGeo.size)
                                            )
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
                                    let clamped = ScanCanvasZoom.clampPan(
                                        proposed,
                                        fittedSize: fittedRect.size,
                                        scale: zoomScale,
                                        viewportSize: availableRect.size
                                    )
                                    updateSelectedPageViewport(
                                        scale: zoomScale,
                                        pan: clamped,
                                        fittedRect: fittedRect,
                                        availableRect: availableRect,
                                        canvasBounds: CGRect(origin: .zero, size: canvasGeo.size)
                                    )
                                }
                                .onEnded { _ in
                                    panDragStart = nil
                                }
                        )
                        .background(
                            CanvasZoomEventMonitor(
                                isActive: true,
                                onScrollZoom: { factor, cursorPt in
                                    applyZoom(
                                        to: zoomScale * factor,
                                        around: cursorPt,
                                        fittedRect: fittedRect,
                                        availableRect: availableRect,
                                        canvasBounds: CGRect(origin: .zero, size: canvasGeo.size)
                                    )
                                },
                                onZoomIn: {
                                    withAnimation(.easeOut(duration: 0.12)) {
                                        applyZoom(
                                            to: ScanCanvasZoom.zoomIn(from: zoomScale),
                                            around: nil,
                                            fittedRect: fittedRect,
                                            availableRect: availableRect,
                                            canvasBounds: CGRect(origin: .zero, size: canvasGeo.size)
                                        )
                                    }
                                },
                                onZoomOut: {
                                    withAnimation(.easeOut(duration: 0.12)) {
                                        applyZoom(
                                            to: ScanCanvasZoom.zoomOut(from: zoomScale),
                                            around: nil,
                                            fittedRect: fittedRect,
                                            availableRect: availableRect,
                                            canvasBounds: CGRect(origin: .zero, size: canvasGeo.size)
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
                            syncCanvasGeometry(
                                fittedRect: fittedRect,
                                availableRect: availableRect,
                                canvasBounds: CGRect(origin: .zero, size: canvasGeo.size)
                            )
                        }
                        .onChange(of: fittedRect) { _, newRect in
                            syncCanvasGeometry(
                                fittedRect: newRect,
                                availableRect: availableRect,
                                canvasBounds: CGRect(origin: .zero, size: canvasGeo.size)
                            )
                        }
                        .onChange(of: canvasGeo.size) { _, newSize in
                            syncCanvasGeometry(
                                fittedRect: fittedRect,
                                availableRect: availableRect,
                                canvasBounds: CGRect(origin: .zero, size: newSize)
                            )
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
                                            availableRect: lastCanvasAvailableRect,
                                            canvasBounds: lastCanvasBounds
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
                                            availableRect: lastCanvasAvailableRect,
                                            canvasBounds: lastCanvasBounds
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

                                if hasAnyZoomedPage {
                                    Rectangle()
                                        .fill(Color.primary.opacity(0.14))
                                        .frame(width: 1, height: 14)
                                        .padding(.horizontal, 2)

                                    if isZoomedFramingActive {
                                        Button {
                                            applyCurrentZoomToSelectedPage()
                                        } label: {
                                            Label("Apply", systemImage: zoomScale > 1.0 ? "crop" : "arrow.down.right.and.arrow.up.left")
                                                .font(.system(size: 11, weight: .medium))
                                                .padding(.horizontal, 6)
                                                .frame(height: 22)
                                        }
                                        .buttonStyle(.plain)
                                        .background(Color.primary.opacity(0.08), in: Capsule())
                                        .help(zoomScale > 1.0
                                            ? "Apply zoomed-in close-up framing to this page (Reset restores full scan)"
                                            : "Shrink this scan onto a white page with margins (Reset restores full size)")
                                    }

                                    if zoomedPages.count > 1 || (!isZoomedFramingActive && hasAnyZoomedPage) {
                                        Button {
                                            applyAllZoomedPages()
                                        } label: {
                                            Label("Apply All (\(zoomedPages.count))", systemImage: "checkmark.rectangle.stack")
                                                .font(.system(size: 11, weight: .medium))
                                                .padding(.horizontal, 6)
                                                .frame(height: 22)
                                        }
                                        .buttonStyle(.plain)
                                        .background(Color.primary.opacity(0.08), in: Capsule())
                                        .help("Apply saved zoom framing to all \(zoomedPages.count) zoomed pages at once")
                                    }

                                    Button {
                                        saveScannedDocument()
                                    } label: {
                                        Label(zoomedPages.count > 1 ? "Save Views…" : "Save View…", systemImage: "square.and.arrow.down")
                                            .font(.system(size: 11, weight: .semibold))
                                            .foregroundStyle(.white)
                                            .padding(.horizontal, 8)
                                            .frame(height: 22)
                                    }
                                    .buttonStyle(.plain)
                                    .background(Color.accentColor, in: Capsule())
                                    .help(zoomedPages.count > 1
                                        ? "Save all pages combining all \(zoomedPages.count) zoomed views and per-page settings"
                                        : "Save with the zoomed view and all page settings applied")
                                }
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(.regularMaterial, in: Capsule())
                            .overlay(Capsule().strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.75))
                            .shadow(color: .black.opacity(0.16), radius: 6, y: 2)
                            .animation(.easeOut(duration: 0.14), value: hasAnyZoomedPage)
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

                if store.timedScanState.phase == .countingDown || store.timedScanState.phase == .paused {
                    VStack {
                        timedSeriesCanvasHUD
                            .padding(.top, 12)
                            .padding(.horizontal, 14)
                        Spacer()
                    }
                    .transition(.move(edge: .top).combined(with: .opacity))
                }

                if store.isScanning {
                    VStack(spacing: 12) {
                        if store.timedScanState.isActive {
                            Text("TIMED SERIES · \(store.timedScanState.scanStepBadge.uppercased())")
                                .font(.system(size: 10, weight: .bold, design: .monospaced))
                                .tracking(0.6)
                                .foregroundStyle(Color.accentColor)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 3)
                                .background(Color.accentColor.opacity(0.14), in: Capsule())
                        }
                        ProgressView()
                            .controlSize(.large)
                        Text(store.scanProgressMessage ?? "Scanning…")
                            .font(.system(size: 12.5, weight: .semibold))
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                        if store.timedScanState.isActive {
                            Text(store.timedScanState.isOnFinalScan
                                ? "Final scan in this series"
                                : "Next \(store.timedScanConfig.clampedIntervalSeconds)s timer starts automatically when done")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Button(store.timedScanState.isActive ? "Stop Series" : "Cancel Scan", role: .destructive) {
                            Task {
                                if store.timedScanState.isActive {
                                    await store.stopTimedScanSeries()
                                } else {
                                    await store.cancelActiveScan()
                                }
                            }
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
                            filmstripThumbnail(for: page)
                        }
                    }
                    .padding(.horizontal, 18)
                }
                .frame(height: 90)
            }

            // Status footer
            if let msg = exportBanner ?? store.scanProgressMessage {
                let isErr = exportBanner == nil && store.scanProgressIsError
                HStack(alignment: .center, spacing: 6) {
                    if isErr {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 11.5))
                            .foregroundStyle(PixmaTheme.dangerRed)
                    }
                    Text(msg)
                        .font(.system(size: 11.5, weight: isErr ? .medium : .regular))
                        .foregroundStyle(isErr ? PixmaTheme.dangerRed : .secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    if let localURL = lastLocalExportURL, exportBanner != nil {
                        Button {
                            NSWorkspace.shared.activateFileViewerSelecting([localURL])
                        } label: {
                            Label("Reveal in Finder", systemImage: "folder")
                                .font(.system(size: 11, weight: .medium))
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                    }
                    if let driveLink = store.lastGoogleDriveUploadLink, exportBanner != nil {
                        Button {
                            NSWorkspace.shared.open(driveLink)
                        } label: {
                            Label("Open in Drive", systemImage: "arrow.up.right.square")
                                .font(.system(size: 11, weight: .medium))
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                    }
                }
                .padding(.horizontal, 18)
                .padding(.bottom, 10)
            } else {
                Spacer().frame(height: 8)
            }
        }
    }

    // MARK: - Filmstrip Thumbnail With Per-Page Export Toggle

    private func filmstripThumbnail(for page: ScannedPage) -> some View {
        let isSelected = page.id == selectedPage?.id
        let showCheck = store.scannedPages.count > 1 && exportMode != .currentPageOnly
        let isIncluded = !showCheck || page.includedInExport
        let labelColor: Color = isSelected ? .accentColor : (isIncluded ? .secondary : Color.secondary.opacity(0.55))

        return ZStack(alignment: .topLeading) {
            Button {
                store.selectedScannedPageID = page.id
            } label: {
                VStack(spacing: 4) {
                    ZStack(alignment: .topTrailing) {
                        if let cg = ScanImageProcessor.renderProcessedCGImage(for: page, maxDimension: 180) {
                            Image(nsImage: NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height)))
                                .resizable()
                                .scaledToFill()
                                .frame(width: 50, height: 64)
                                .clipped()
                                .clipShape(RoundedRectangle(cornerRadius: 5))
                                .opacity(isIncluded ? 1.0 : 0.42)
                        }
                        if page.viewportState.isZoomed {
                            Text("\(page.viewportState.zoomPercent)%")
                                .font(.system(size: 8, weight: .bold, design: .monospaced))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 3.5)
                                .padding(.vertical, 1)
                                .background(Color.accentColor, in: Capsule())
                                .padding(2)
                        }
                    }
                    Text("P\(page.pageNumber)")
                        .font(.system(size: 10, weight: isSelected ? .bold : .medium))
                        .foregroundStyle(labelColor)
                }
                .padding(4)
                .background(
                    RoundedRectangle(cornerRadius: 8)
                        .fill(isSelected ? Color.accentColor.opacity(0.14) : Color.clear)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .strokeBorder(
                            isSelected ? Color.accentColor : Color.primary.opacity(isIncluded ? 0.1 : 0.06),
                            lineWidth: isSelected ? 1.5 : 0.75
                        )
                )
            }
            .buttonStyle(.plain)

            if showCheck {
                Button {
                    store.toggleScannedPageIncludedInExport(id: page.id)
                } label: {
                    Image(systemName: page.includedInExport ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(page.includedInExport ? Color.accentColor : .white)
                        .background(
                            Circle()
                                .fill(page.includedInExport ? Color.white : Color.black.opacity(0.45))
                                .padding(1)
                        )
                }
                .buttonStyle(.plain)
                .offset(x: 3, y: 3)
                .help(page.includedInExport ? "Included in export — click to exclude Page \(page.pageNumber)" : "Excluded from export — click to include Page \(page.pageNumber)")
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
                .disabled(store.selectedPrinter == nil || store.isScanning || store.timedScanState.isActive)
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
            let scaleSuffix = page.contentScale < 0.999 ? " · \(Int((page.contentScale * 100).rounded()))% Scale" : ""
            Text("· \(page.dpi) DPI · \(page.postColorMode.shortLabel) (\(Self.intensityLabel(page.filterIntensity)))\(cropSuffix)\(scaleSuffix)")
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
            let target = resolvedExportTarget
            if target.pages.count > 1 {
                store.sendScannedPagesToPrintStudio(target.pages, applyLiveZoom: applyLiveZoomOnExport)
            } else {
                store.sendScannedPageToPrintStudio(target.pages.first ?? page)
            }
        } label: { Label("Print", systemImage: "printer") }
            .help(resolvedExportTarget.pages.count > 1
                ? "Send all \(resolvedExportTarget.pages.count) pages (with all edits & zooms) to Print Studio"
                : "Send Page \(page.pageNumber) to Print Studio")

        Button {
            showGoogleDriveSheet = true
        } label: { Label("Drive", systemImage: "icloud.and.arrow.up") }
            .help("Save directly to Google Drive")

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

    // MARK: - Right: Organized 3-Tab Inspector (New Scan | Page N | Export)

    @ViewBuilder
    private func inspectorSidebar(pinnedScroll: Bool) -> some View {
        VStack(spacing: 0) {
            // Pinned Inspector Mode Switcher — cleanly separates future-scan defaults, current-page edits, and export
            Picker("Inspector", selection: $inspectorTab) {
                Text("New Scan").tag(ScanInspectorTab.scan)
                Text(selectedPage.map { "Page \($0.pageNumber)" } ?? "Page").tag(ScanInspectorTab.page)
                Text(store.scannedPages.isEmpty ? "Export" : "Export (\(store.scannedPages.count))").tag(ScanInspectorTab.export)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(.horizontal, 14)
            .padding(.top, 12)
            .padding(.bottom, 10)

            Divider()

            if pinnedScroll {
                ScrollView {
                    activeInspectorTabContent
                        .padding(14)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                activeInspectorTabContent
                    .padding(14)
            }

            Divider()

            inspectorActionFooter
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
        }
    }

    @ViewBuilder
    private var activeInspectorTabContent: some View {
        switch inspectorTab {
        case .scan:
            newScanTabContent
        case .page:
            selectedPageTabContent
        case .export:
            exportTabContent
        }
    }

    // MARK: Tab 1 — New Scan (Scanner Defaults for Upcoming Scans Only)

    private var newScanTabContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 6) {
                Image(systemName: "info.circle")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                Text("Applies to upcoming scans — existing pages stay unchanged.")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 4)

            GlassCard(padding: 14) {
                VStack(alignment: .leading, spacing: 11) {
                    Text("HARDWARE & PAPER")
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

                    LabeledControl("Content Type") {
                        Picker("Content Type", selection: $store.scanSettings.contentType) {
                            ForEach(ScanContentType.allCases) { ct in
                                Text(ct.displayName).tag(ct)
                            }
                        }
                    }

                    let px = store.scanSettings.estimatedPixels
                    Text("Next scan: \(px.width) × \(px.height) px @ \(store.scanSettings.dpi.rawValue) DPI")
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
            }

            timedSeriesConfigCard

            GlassCard(padding: 14) {
                VStack(alignment: .leading, spacing: 11) {
                    Text("DEFAULT ENHANCEMENTS")
                        .font(.system(size: 10.5, weight: .bold))
                        .tracking(0.7)
                        .foregroundStyle(.secondary)

                    LabeledControl("Default Filter") {
                        Picker("Default Filter", selection: $store.scanSettings.postColorMode) {
                            ForEach(ScanPostColorMode.allCases) { m in
                                Text(m.shortLabel).tag(m)
                            }
                        }
                        .pickerStyle(.segmented)
                    }

                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text("Default Tone")
                                .font(.system(size: 11.5))
                            Text(Self.intensityLabel(store.scanSettings.filterIntensity))
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 4)
                        IntensitySwatchStrip(
                            selection: $store.scanSettings.filterIntensity,
                            swatchSize: 22,
                            spacing: 6
                        )
                    }

                    Toggle(isOn: $store.scanSettings.autoCropOnScan) {
                        Text("Auto-Crop Page Edges on Scan")
                            .font(.system(size: 12))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }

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
        }
    }

    // MARK: Tab 2 — Current Page (Per-Page Edits Only)

    @ViewBuilder
    private var selectedPageTabContent: some View {
        if let page = selectedPage {
            let currentIndex = store.scannedPages.firstIndex(where: { $0.id == page.id }) ?? 0

            VStack(alignment: .leading, spacing: 12) {
                // Page Switcher & Reset Header
                HStack(spacing: 6) {
                    if store.scannedPages.count > 1 {
                        Button {
                            if currentIndex > 0 {
                                store.selectedScannedPageID = store.scannedPages[currentIndex - 1].id
                            }
                        } label: {
                            Image(systemName: "chevron.left")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                        .disabled(currentIndex <= 0)
                        .help("Previous Page")
                    }

                    Text("Editing Page \(page.pageNumber) of \(store.scannedPages.count)")
                        .font(.system(size: 12, weight: .semibold))
                        .lineLimit(1)

                    if store.scannedPages.count > 1 {
                        Button {
                            if currentIndex + 1 < store.scannedPages.count {
                                store.selectedScannedPageID = store.scannedPages[currentIndex + 1].id
                            }
                        } label: {
                            Image(systemName: "chevron.right")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                        .disabled(currentIndex + 1 >= store.scannedPages.count)
                        .help("Next Page")
                    }

                    Spacer(minLength: 4)

                    Button("Reset Page") {
                        isCropping = false
                        store.updateSelectedScannedPage { $0.resetEnhancements() }
                    }
                    .buttonStyle(.link)
                    .font(.system(size: 11))
                    .fixedSize(horizontal: true, vertical: false)
                }
                .padding(.horizontal, 2)

                // Card 1: Look & Filter
                GlassCard(padding: 14) {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("LOOK & FILTER")
                            .font(.system(size: 10.5, weight: .bold))
                            .tracking(0.7)
                            .foregroundStyle(.secondary)

                        Picker("Filter", selection: Binding(
                            get: { page.postColorMode },
                            set: { v in store.updateSelectedScannedPage { $0.postColorMode = v } }
                        )) {
                            ForEach(ScanPostColorMode.allCases) { m in
                                Text(m.shortLabel).tag(m)
                            }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()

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

                        if store.scannedPages.count > 1 {
                            Button {
                                store.applySelectedPageFilterToAllPages()
                            } label: {
                                Label("Copy Look to All \(store.scannedPages.count) Pages", systemImage: "square.stack.3d.up")
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .padding(.top, 2)
                            .help("Copies filter, tone, brightness, contrast, and sharpness from Page \(page.pageNumber) to all pages")
                        }
                    }
                }

                // Card 2: Framing, Crop, Rotate, Straighten & Page Scale
                GlassCard(padding: 14) {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("FRAMING & SCALE")
                            .font(.system(size: 10.5, weight: .bold))
                            .tracking(0.7)
                            .foregroundStyle(.secondary)

                        // Rotate
                        HStack(spacing: 6) {
                            Text("Rotate")
                                .font(.system(size: 11.5))
                            Spacer(minLength: 4)
                            let normRot = ((page.rotationDegrees % 360) + 360) % 360
                            if normRot != 0 {
                                Text("\(normRot)°")
                                    .font(.system(size: 10.5, design: .monospaced))
                                    .foregroundStyle(.secondary)
                            }
                            Button {
                                store.updateSelectedScannedPage { $0.rotationDegrees = ($0.rotationDegrees + 270) % 360 }
                            } label: { Image(systemName: "rotate.left") }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                            .help("Rotate Left 90°")

                            Button {
                                store.updateSelectedScannedPage { $0.rotationDegrees = ($0.rotationDegrees + 90) % 360 }
                            } label: { Image(systemName: "rotate.right") }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                            .help("Rotate Right 90°")
                        }

                        // Crop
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
                            .tint(isCropping ? Color.accentColor : nil)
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

                        // Straighten
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text("Straighten").font(.system(size: 11.5))
                                Spacer()
                                Text(String(format: "%+.1f°", page.straightenDegrees))
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundStyle(.secondary)
                                if abs(page.straightenDegrees) > 0.05 {
                                    Button("0°") {
                                        store.updateSelectedScannedPage { $0.straightenDegrees = 0 }
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.mini)
                                }
                            }
                            Slider(value: Binding(
                                get: { page.straightenDegrees },
                                set: { v in store.updateSelectedScannedPage { $0.straightenDegrees = v } }
                            ), in: -15.0...15.0)
                        }

                        // Page Scale (centered on white page margins)
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text("Page Scale").font(.system(size: 11.5))
                                Spacer()
                                Text("\(Int((page.contentScale * 100).rounded()))%")
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundStyle(.secondary)
                                if page.contentScale < 0.999 {
                                    Button("100%") {
                                        store.updateSelectedScannedPage { $0.contentScale = 1.0 }
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.mini)
                                }
                            }
                            Slider(value: Binding(
                                get: { page.contentScale },
                                set: { v in store.updateSelectedScannedPage { $0.contentScale = v } }
                            ), in: 0.25...1.0, step: 0.05)
                            if page.contentScale < 0.999 {
                                Text("Centered on white page with margins")
                                    .font(.system(size: 10))
                                    .foregroundStyle(.secondary)
                            }
                        }

                        if page.viewportState.isZoomed {
                            Divider()
                            HStack(spacing: 6) {
                                VStack(alignment: .leading, spacing: 1) {
                                    Text("Canvas Zoom")
                                        .font(.system(size: 11.5))
                                    Text("\(page.viewportState.zoomPercent)% · saved on export")
                                        .font(.system(size: 10, design: .monospaced))
                                        .foregroundStyle(Color.accentColor)
                                }
                                Spacer(minLength: 4)
                                Button("Apply") {
                                    applyCurrentZoomToSelectedPage()
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.mini)
                                Button("100%") {
                                    withAnimation(.easeOut(duration: 0.14)) { resetZoom() }
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.mini)
                            }
                        }
                    }
                }

                // Card 3: Fine-Tune Adjustments
                GlassCard(padding: 14) {
                    VStack(alignment: .leading, spacing: 9) {
                        HStack {
                            Text("FINE-TUNE")
                                .font(.system(size: 10.5, weight: .bold))
                                .tracking(0.7)
                                .foregroundStyle(.secondary)
                            Spacer()
                            if abs(page.brightness) > 0.005 || abs(page.contrast - 1.0) > 0.01 || page.sharpness > 0.01 {
                                Button("Reset") {
                                    store.updateSelectedScannedPage {
                                        $0.brightness = 0.0
                                        $0.contrast = 1.0
                                        $0.sharpness = 0.0
                                    }
                                }
                                .buttonStyle(.link)
                                .font(.system(size: 10.5))
                            }
                        }

                        VStack(alignment: .leading, spacing: 2) {
                            HStack {
                                Text("Brightness").font(.system(size: 11.5))
                                Spacer()
                                Text(String(format: "%+.2f", page.brightness))
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundStyle(.secondary)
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
                                Text(String(format: "%.2fx", page.contrast))
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundStyle(.secondary)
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
                                Text(String(format: "%.2f", page.sharpness))
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundStyle(.secondary)
                            }
                            Slider(value: Binding(
                                get: { page.sharpness },
                                set: { v in store.updateSelectedScannedPage { $0.sharpness = v } }
                            ), in: 0.0...1.5)
                        }
                    }
                }

                // Card 4: Page Order (Multi-Page only)
                if store.scannedPages.count > 1 {
                    GlassCard(padding: 12) {
                        HStack(spacing: 8) {
                            Text("PAGE ORDER")
                                .font(.system(size: 10.5, weight: .bold))
                                .tracking(0.6)
                                .foregroundStyle(.secondary)
                            Spacer(minLength: 4)
                            Button {
                                store.moveScannedPage(id: page.id, direction: -1)
                            } label: {
                                Image(systemName: "chevron.left")
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                            .disabled(page.pageNumber <= 1)
                            .help("Move Page \(page.pageNumber) earlier")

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
                            .help("Move Page \(page.pageNumber) later")

                            Button(role: .destructive) {
                                isCropping = false
                                store.deleteScannedPage(id: page.id)
                            } label: {
                                Image(systemName: "trash")
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                            .help("Delete Page \(page.pageNumber)")
                        }
                    }
                }
            }
        } else {
            GlassCard(padding: 16) {
                VStack(spacing: 10) {
                    Image(systemName: "slider.horizontal.3")
                        .font(.system(size: 26, weight: .light))
                        .foregroundStyle(.secondary)
                    Text("No Scanned Page Selected")
                        .font(.system(size: 13, weight: .semibold))
                    Text("Scan a page from your Canon MX490 or import an image to adjust its filter, crop, scale, and fine-tuning here.")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                    Button {
                        openImageImportPanel()
                    } label: {
                        Label("Import Image…", systemImage: "photo.badge.plus")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                .frame(maxWidth: .infinity)
            }
        }
    }

    // MARK: Tab 3 — Export (Unified Settings for Local Mac Save & Google Drive)

    @ViewBuilder
    private var exportTabContent: some View {
        if !store.scannedPages.isEmpty {
            let target = resolvedExportTarget
            let targetZoomed = target.pages.filter(\.viewportState.isZoomed)

            VStack(alignment: .leading, spacing: 12) {
                // Card 1: Shared Export Options (apply identically to Mac Save & Google Drive)
                GlassCard(padding: 14) {
                    VStack(alignment: .leading, spacing: 11) {
                        HStack {
                            Text("EXPORT OPTIONS")
                                .font(.system(size: 10.5, weight: .bold))
                                .tracking(0.7)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Text("Mac & Drive")
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(.tertiary)
                        }

                        if store.scannedPages.count > 1 {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("Pages")
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(.secondary)
                                Picker("Pages", selection: exportModeBinding) {
                                    Text("Combined").tag(ScanExportMode.combined)
                                    Text("Separate").tag(ScanExportMode.separateFiles)
                                    Text(selectedPage.map { "Page \($0.pageNumber)" } ?? "Current").tag(ScanExportMode.currentPageOnly)
                                }
                                .pickerStyle(.segmented)
                                .labelsHidden()

                                Text(exportModeDescription)
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(target.pages.isEmpty ? PixmaTheme.warnAmber : .secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }

                            if exportMode == .separateFiles {
                                Toggle(isOn: $separateFilesInSubfolder) {
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text("Put in New Subfolder")
                                            .font(.system(size: 12, weight: .medium))
                                        Text(separateFilesInSubfolder
                                            ? "Creates a folder named after your file and puts all separate files inside it"
                                            : "Saves numbered files directly into the folder you choose")
                                            .font(.system(size: 10))
                                            .foregroundStyle(.secondary)
                                            .fixedSize(horizontal: false, vertical: true)
                                    }
                                }
                                .toggleStyle(.switch)
                                .controlSize(.small)
                            }

                            Divider()
                        }

                        LabeledControl("Format") {
                            Picker("Format", selection: exportFormatBinding) {
                                ForEach(ScanExportFormat.allCases) { f in
                                    Text(f.rawValue).tag(f)
                                }
                            }
                        }

                        LabeledControl("Output Size") {
                            Picker("Output Size", selection: exportScaleBinding) {
                                ForEach(ScanExportScale.allCases) { s in
                                    Text(s.displayName).tag(s)
                                }
                            }
                        }

                        if !targetZoomed.isEmpty {
                            Divider()
                            let list = targetZoomed.prefix(3).map { "P\($0.pageNumber): \($0.viewportState.zoomPercent)%" }.joined(separator: ", ")
                            let more = targetZoomed.count > 3 ? ", …" : ""
                            Toggle(isOn: $applyLiveZoomOnExport) {
                                VStack(alignment: .leading, spacing: 1) {
                                    Text("Include Zoomed Framing")
                                        .font(.system(size: 12, weight: .medium))
                                    Text(list + more)
                                        .font(.system(size: 10.5, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .toggleStyle(.switch)
                            .controlSize(.small)
                        }

                        let outputDesc = ScanImageProcessor.estimatedOutputDescription(
                            for: target.pages,
                            format: exportFormat,
                            stitchAsSingleDocument: target.stitchAsSingleDocument,
                            outputScale: exportScale.factor,
                            applyLiveZoom: applyLiveZoomOnExport
                        )
                        if !outputDesc.isEmpty {
                            let suffix = exportScale == .percent100 ? "" : " · resized"
                            Text("Output: \(outputDesc)\(suffix)")
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }

                // Card 2: Destination (Save to Mac or Save to Google Drive with identical options)
                GlassCard(padding: 14) {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text("SAVE DESTINATION")
                                .font(.system(size: 10.5, weight: .bold))
                                .tracking(0.7)
                                .foregroundStyle(.secondary)
                            Spacer()
                            StatusPill(
                                title: store.googleDriveSignedIn ? "Drive Ready" : (store.googleDriveClientConfigured ? "Drive Sign-In" : "Drive Setup"),
                                color: store.googleDriveSignedIn ? PixmaTheme.okGreen : (store.googleDriveClientConfigured ? PixmaTheme.warnAmber : .secondary)
                            )
                        }

                        Button {
                            saveScannedDocument()
                        } label: {
                            Label("Save to Mac… (⌘S)", systemImage: "square.and.arrow.down")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.regular)
                        .disabled(target.pages.isEmpty)

                        Button {
                            showGoogleDriveSheet = true
                        } label: {
                            Label(
                                store.googleDriveSignedIn ? "Save to Google Drive…" : "Connect & Save to Google Drive…",
                                systemImage: "icloud.and.arrow.up"
                            )
                            .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.regular)
                        .disabled(target.pages.isEmpty)

                        if target.pages.isEmpty {
                            Text("Check at least 1 page below to enable saving.")
                                .font(.system(size: 10.5))
                                .foregroundStyle(PixmaTheme.warnAmber)
                        } else if store.googleDriveSignedIn {
                            Text("Drive folder: \(store.selectedGoogleDriveFolderName) (\(store.googleDriveAccountEmail ?? "Connected"))")
                                .font(.system(size: 10.5))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    }
                }

                // Card 3: Per-Page Breakdown & Export Inclusion Checkboxes
                GlassCard(padding: 14) {
                    let allowPageChecks = store.scannedPages.count > 1 && exportMode != .currentPageOnly
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 6) {
                            Text("PAGES (\(target.pages.count) OF \(store.scannedPages.count) INCLUDED)")
                                .font(.system(size: 10.5, weight: .bold))
                                .tracking(0.7)
                                .foregroundStyle(.secondary)
                            Spacer(minLength: 4)
                            if allowPageChecks {
                                let allSelected = store.scannedPages.allSatisfy(\.includedInExport)
                                Button(allSelected ? "None" : "All") {
                                    store.setAllScannedPagesIncludedInExport(!allSelected)
                                }
                                .buttonStyle(.link)
                                .font(.system(size: 10.5))
                            }
                            if !zoomedPages.isEmpty {
                                Button("Bake (\(zoomedPages.count))") {
                                    applyAllZoomedPages()
                                }
                                .buttonStyle(.link)
                                .font(.system(size: 10.5))
                                .help("Bake all \(zoomedPages.count) zoomed views into pages")
                            }
                        }

                        let includedIDs = Set(target.pages.map(\.id))
                        ForEach(store.scannedPages) { page in
                            let isCurrent = page.id == selectedPage?.id
                            let isIncluded = includedIDs.contains(page.id)
                            HStack(spacing: 6) {
                                if allowPageChecks {
                                    Button {
                                        store.toggleScannedPageIncludedInExport(id: page.id)
                                    } label: {
                                        Image(systemName: page.includedInExport ? "checkmark.square.fill" : "square")
                                            .font(.system(size: 14))
                                            .foregroundStyle(page.includedInExport ? Color.accentColor : .secondary)
                                    }
                                    .buttonStyle(.plain)
                                    .help(page.includedInExport ? "Exclude Page \(page.pageNumber) from export" : "Include Page \(page.pageNumber) in export")
                                }

                                Button {
                                    store.selectedScannedPageID = page.id
                                    inspectorTab = .page
                                } label: {
                                    HStack(spacing: 8) {
                                        Text("P\(page.pageNumber)")
                                            .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                                            .foregroundStyle(isCurrent ? .white : (isIncluded ? Color.accentColor : .secondary))
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background(
                                                isCurrent ? Color.accentColor : (isIncluded ? Color.accentColor.opacity(0.14) : Color.primary.opacity(0.06)),
                                                in: Capsule()
                                            )

                                        VStack(alignment: .leading, spacing: 1) {
                                            Text(Self.pageDetailTags(for: page))
                                                .font(.system(size: 11))
                                                .foregroundStyle(isIncluded ? .primary : .secondary)
                                                .lineLimit(2)
                                                .multilineTextAlignment(.leading)
                                            if !isIncluded {
                                                Text(exportMode == .currentPageOnly ? "Not included (Current Page mode)" : "Excluded from export")
                                                    .font(.system(size: 9.5))
                                                    .foregroundStyle(.tertiary)
                                            }
                                        }

                                        Spacer(minLength: 4)

                                        Image(systemName: "chevron.right")
                                            .font(.system(size: 10, weight: .semibold))
                                            .foregroundStyle(.tertiary)
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .help("Click to edit Page \(page.pageNumber)")
                            }
                            .padding(.vertical, 5)
                            .padding(.horizontal, 7)
                            .opacity(isIncluded ? 1.0 : 0.6)
                            .background(
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .fill(isCurrent ? Color.accentColor.opacity(0.08) : Color.primary.opacity(0.03))
                            )
                        }
                    }
                }

                Button(role: .destructive) {
                    isCropping = false
                    resetZoom()
                    store.scannedPages.removeAll()
                    store.selectedScannedPageID = nil
                    inspectorTab = .scan
                } label: {
                    Label("Clear All \(store.scannedPages.count) Page\(store.scannedPages.count == 1 ? "" : "s")", systemImage: "trash")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        } else {
            GlassCard(padding: 16) {
                VStack(spacing: 10) {
                    Image(systemName: "square.and.arrow.up")
                        .font(.system(size: 26, weight: .light))
                        .foregroundStyle(.secondary)
                    Text("Nothing to Export Yet")
                        .font(.system(size: 13, weight: .semibold))
                    Text("Scan or import pages first to configure format, Output Size, combining/stitching, and saving to Mac or Google Drive.")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity)
            }
        }
    }

    // MARK: - Timed Series Scan Config Card & Live Canvas HUD

    private var timedSeriesConfigCard: some View {
        let isRunning = store.timedScanState.isActive
        let isExpanded = store.timedScanConfig.enabled || isRunning
        let minLiveScans = isRunning
            ? max(TimedScanSeriesConfig.minTotalScans, store.timedScanState.completedScans + 1)
            : TimedScanSeriesConfig.minTotalScans

        return GlassCard(padding: 14) {
            VStack(alignment: .leading, spacing: 11) {
                HStack(spacing: 8) {
                    Label("TIMED SERIES", systemImage: "timer")
                        .font(.system(size: 10.5, weight: .bold))
                        .tracking(0.7)
                        .foregroundStyle(isExpanded ? Color.accentColor : .secondary)

                    Spacer(minLength: 4)

                    if isRunning {
                        StatusPill(
                            title: store.timedScanState.phase == .paused ? "Paused" : "Active",
                            color: store.timedScanState.phase == .paused ? PixmaTheme.warnAmber : PixmaTheme.okGreen
                        )
                    } else {
                        Toggle("Enable Timed Series", isOn: $store.timedScanConfig.enabled)
                            .toggleStyle(.switch)
                            .controlSize(.small)
                            .labelsHidden()
                            .help("Scan multiple pages automatically with a configurable countdown between each")
                    }
                }

                if !isExpanded {
                    Text("Auto-scan a series of pages with a 10–60s countdown between each so you can swap paper at the scanner.")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    // 1. Timer Interval (10–60 seconds)
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("Timer Between Scans")
                                .font(.system(size: 11.5, weight: .medium))
                            Spacer()
                            Text("\(store.timedScanConfig.clampedIntervalSeconds) sec")
                                .font(.system(size: 12, weight: .bold, design: .monospaced))
                                .foregroundStyle(Color.accentColor)
                                .monospacedDigit()
                        }

                        Slider(
                            value: Binding(
                                get: { Double(store.timedScanConfig.clampedIntervalSeconds) },
                                set: { store.timedScanConfig.intervalSeconds = TimedScanSeriesConfig.clampInterval(Int($0.rounded())) }
                            ),
                            in: Double(TimedScanSeriesConfig.minIntervalSeconds)...Double(TimedScanSeriesConfig.maxIntervalSeconds),
                            step: 1
                        )

                        HStack(spacing: 5) {
                            ForEach(TimedScanSeriesConfig.presetIntervals, id: \.self) { sec in
                                let isSelected = store.timedScanConfig.clampedIntervalSeconds == sec
                                Button {
                                    store.timedScanConfig.intervalSeconds = sec
                                } label: {
                                    Text("\(sec)s")
                                        .font(.system(size: 10.5, weight: isSelected ? .bold : .medium, design: .monospaced))
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 3.5)
                                        .background(
                                            isSelected ? Color.accentColor : Color.primary.opacity(0.06),
                                            in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        )
                                        .foregroundStyle(isSelected ? .white : .primary)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }

                    Divider()

                    // 2. Total Number of Scans (Fixed Count vs. Until Stopped)
                    VStack(alignment: .leading, spacing: 7) {
                        HStack {
                            Text("Total Scans")
                                .font(.system(size: 11.5, weight: .medium))
                            Spacer()
                            if store.timedScanConfig.countMode == .fixed {
                                Text("\(store.timedScanConfig.clampedTotalScans) scans")
                                    .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                                    .foregroundStyle(.secondary)
                            } else {
                                Text("∞")
                                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                                    .foregroundStyle(.secondary)
                            }
                        }

                        Picker("Scan Count Mode", selection: $store.timedScanConfig.countMode) {
                            ForEach(TimedScanCountMode.allCases) { mode in
                                Text(mode.rawValue).tag(mode)
                            }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()

                        if store.timedScanConfig.countMode == .fixed {
                            HStack(spacing: 6) {
                                Text("Number of scans")
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(.secondary)
                                Spacer(minLength: 4)
                                Button {
                                    let next = max(minLiveScans, store.timedScanConfig.clampedTotalScans - 1)
                                    store.timedScanConfig.totalScans = next
                                } label: {
                                    Image(systemName: "minus")
                                        .font(.system(size: 10, weight: .bold))
                                        .frame(width: 22, height: 22)
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.mini)
                                .disabled(store.timedScanConfig.clampedTotalScans <= minLiveScans)

                                TextField(
                                    "Scans",
                                    value: Binding(
                                        get: { store.timedScanConfig.clampedTotalScans },
                                        set: { store.timedScanConfig.totalScans = max(minLiveScans, TimedScanSeriesConfig.clampTotalScans($0)) }
                                    ),
                                    format: .number
                                )
                                .textFieldStyle(.roundedBorder)
                                .font(.system(size: 12, weight: .semibold, design: .monospaced))
                                .multilineTextAlignment(.center)
                                .frame(width: 48)

                                Button {
                                    let next = min(TimedScanSeriesConfig.maxTotalScans, store.timedScanConfig.clampedTotalScans + 1)
                                    store.timedScanConfig.totalScans = next
                                } label: {
                                    Image(systemName: "plus")
                                        .font(.system(size: 10, weight: .bold))
                                        .frame(width: 22, height: 22)
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.mini)
                                .disabled(store.timedScanConfig.clampedTotalScans >= TimedScanSeriesConfig.maxTotalScans)
                            }

                            HStack(spacing: 5) {
                                ForEach(TimedScanSeriesConfig.presetTotalScans, id: \.self) { count in
                                    let isSelected = store.timedScanConfig.clampedTotalScans == count
                                    Button {
                                        store.timedScanConfig.totalScans = max(minLiveScans, count)
                                    } label: {
                                        Text("\(count)")
                                            .font(.system(size: 10.5, weight: isSelected ? .bold : .medium, design: .monospaced))
                                            .frame(maxWidth: .infinity)
                                            .padding(.vertical, 3.5)
                                            .background(
                                                isSelected ? Color.accentColor : Color.primary.opacity(0.06),
                                                in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                                            )
                                            .foregroundStyle(isSelected ? .white : .primary)
                                    }
                                    .buttonStyle(.plain)
                                    .disabled(count < minLiveScans)
                                }
                            }
                        } else {
                            Text("Runs continuously every \(store.timedScanConfig.clampedIntervalSeconds)s until you click Stop Series.")
                                .font(.system(size: 10.5))
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }

                    Divider()

                    // 3. Startup & Audio Cue Options
                    VStack(alignment: .leading, spacing: 8) {
                        Toggle(isOn: $store.timedScanConfig.delayBeforeFirstScan) {
                            VStack(alignment: .leading, spacing: 1) {
                                Text("Wait before Scan 1")
                                    .font(.system(size: 12))
                                Text("Start with a \(store.timedScanConfig.clampedIntervalSeconds)s countdown to place Page 1")
                                    .font(.system(size: 10))
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .disabled(isRunning)

                        Toggle(isOn: $store.timedScanConfig.playSoundCues) {
                            VStack(alignment: .leading, spacing: 1) {
                                Text("Audio cues")
                                    .font(.system(size: 12))
                                Text("Chime when page finishes & 3-2-1 countdown ticks")
                                    .font(.system(size: 10))
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }

                    Text(store.timedScanConfig.summaryDescription)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private var timedSeriesCanvasHUD: some View {
        let state = store.timedScanState
        let isError = state.phase == .paused && state.lastError != nil
        let isPaused = state.phase == .paused
        let isImminent = state.phase == .countingDown && state.remainingSeconds <= 3
        let ringTint: Color = isError ? PixmaTheme.dangerRed : (isPaused || isImminent ? PixmaTheme.warnAmber : Color.accentColor)

        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                timedSeriesRing(state: state, tint: ringTint, isError: isError, isPaused: isPaused)
                timedSeriesTextStack(state: state, isError: isError)
                Spacer(minLength: 6)
                timedSeriesHUDButtons(state: state, isError: isError, isPaused: isPaused)
            }
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 12) {
                    timedSeriesRing(state: state, tint: ringTint, isError: isError, isPaused: isPaused)
                    timedSeriesTextStack(state: state, isError: isError)
                    Spacer(minLength: 0)
                }
                HStack(spacing: 6) {
                    timedSeriesHUDButtons(state: state, isError: isError, isPaused: isPaused)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(ringTint.opacity(0.45), lineWidth: 1.25)
        )
        .shadow(color: .black.opacity(0.16), radius: 10, y: 4)
    }

    private func timedSeriesRing(state: TimedScanSeriesState, tint: Color, isError: Bool, isPaused: Bool) -> some View {
        ZStack {
            Circle()
                .stroke(Color.primary.opacity(0.12), lineWidth: 4)
            Circle()
                .trim(from: 0, to: CGFloat(state.countdownElapsedFraction))
                .stroke(tint, style: StrokeStyle(lineWidth: 4, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(.linear(duration: 0.35), value: state.remainingSeconds)

            if isError {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(PixmaTheme.dangerRed)
            } else if isPaused {
                Image(systemName: "pause.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(PixmaTheme.warnAmber)
            } else {
                Text(state.formattedCountdown)
                    .font(.system(size: 13, weight: .bold, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(tint)
            }
        }
        .frame(width: 46, height: 46)
    }

    private func timedSeriesTextStack(state: TimedScanSeriesState, isError: Bool) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(state.countdownHeadline)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)

            if isError, let err = state.lastError {
                Text(err)
                    .font(.system(size: 11))
                    .foregroundStyle(PixmaTheme.dangerRed)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                let donePart = state.completedScans == 0
                    ? "Starting series"
                    : "\(state.completedScans) completed"
                let targetPart = state.config.effectiveTargetScans.map { " of \($0)" } ?? ""
                Text("\(donePart)\(targetPart) · \(state.config.clampedIntervalSeconds)s timer")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder
    private func timedSeriesHUDButtons(state: TimedScanSeriesState, isError: Bool, isPaused: Bool) -> some View {
        HStack(spacing: 6) {
            Button {
                exportBanner = nil
                store.triggerTimedScanNow()
            } label: {
                Label(isError ? "Retry Now" : "Scan Now", systemImage: isError ? "arrow.clockwise" : "forward.fill")
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            .help(isError ? "Retry this scan immediately" : "Skip remaining wait and scan immediately")

            if !isError {
                Button("+10s") {
                    store.addTimeToTimedScan(seconds: 10)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("Add 10 extra seconds to this countdown")
            }

            Button {
                if isPaused {
                    store.resumeTimedScanSeries()
                } else {
                    store.pauseTimedScanSeries()
                }
            } label: {
                Label(isPaused ? "Resume" : "Pause", systemImage: isPaused ? "play.fill" : "pause.fill")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)

            Button(role: .destructive) {
                Task { await store.stopTimedScanSeries() }
            } label: {
                Label("Stop", systemImage: "stop.fill")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .help("Stop the timed scan series and keep all scanned pages")
        }
    }

    // MARK: Pinned Bottom Action Bar (Always Reachable Without Scrolling)

    @ViewBuilder
    private var inspectorActionFooter: some View {
        if store.timedScanState.isActive {
            HStack(spacing: 8) {
                switch store.timedScanState.phase {
                case .scanning:
                    Button {} label: {
                        HStack(spacing: 6) {
                            ProgressView()
                                .controlSize(.small)
                            Text(store.timedScanState.scanStepBadge)
                                .fontWeight(.semibold)
                                .lineLimit(1)
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                    .disabled(true)

                case .countingDown:
                    Button {
                        exportBanner = nil
                        store.triggerTimedScanNow()
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "forward.fill")
                            Text("Scan Now (\(store.timedScanState.formattedCountdown))")
                                .fontWeight(.semibold)
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)

                case .paused:
                    let hasErr = store.timedScanState.lastError != nil
                    Button {
                        exportBanner = nil
                        if hasErr {
                            store.triggerTimedScanNow()
                        } else {
                            store.resumeTimedScanSeries()
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: hasErr ? "arrow.clockwise" : "play.fill")
                            Text(hasErr ? "Retry Now" : "Resume")
                                .fontWeight(.semibold)
                                .lineLimit(1)
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)

                case .idle:
                    EmptyView()
                }

                Button(role: .destructive) {
                    Task { await store.stopTimedScanSeries() }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "stop.fill")
                        Text("Stop")
                            .fontWeight(.semibold)
                            .lineLimit(1)
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
                .help("Stop Timed Series and keep all scanned pages")
            }
        } else if store.scannedPages.isEmpty {
            HStack(spacing: 8) {
                if store.timedScanConfig.enabled {
                    Button {
                        exportBanner = nil
                        store.startTimedScanSeries()
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "timer")
                            Text(store.timedScanConfig.shortActionTitle)
                                .fontWeight(.semibold)
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .disabled(store.selectedPrinter == nil || store.isScanning)
                    .help(store.timedScanConfig.summaryDescription)

                    Button {
                        exportBanner = nil
                        Task { await store.startScan() }
                    } label: {
                        Image(systemName: "scanner.fill")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                    .disabled(store.selectedPrinter == nil || store.isScanning)
                    .help("Run a single one-off scan without timer")
                } else {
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

                    Button {
                        inspectorTab = .scan
                        store.timedScanConfig.enabled = true
                    } label: {
                        Image(systemName: "timer")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                    .help("Set up Timed Series Scan (10–60s timer & scan count)")
                }
            }
        } else {
            HStack(spacing: 8) {
                if store.timedScanConfig.enabled {
                    Button {
                        exportBanner = nil
                        store.startTimedScanSeries()
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "timer")
                            Text(store.timedScanConfig.effectiveTargetScans.map { "Series (\($0)×)" } ?? "Start Series")
                                .fontWeight(.medium)
                                .lineLimit(1)
                                .minimumScaleFactor(0.82)
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                    .disabled(store.selectedPrinter == nil || store.isScanning)
                    .help(store.timedScanConfig.summaryDescription)
                } else {
                    Button {
                        exportBanner = nil
                        Task { await store.startScan() }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "scanner.fill")
                            Text(store.scanSettings.source == .adf ? "Scan ADF" : "Scan Page")
                                .fontWeight(.medium)
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                    .disabled(store.selectedPrinter == nil || store.isScanning)
                    .help("Scan another page using your New Scan defaults")
                }

                Button {
                    saveScannedDocument()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "square.and.arrow.down")
                        Text("Save As…")
                            .fontWeight(.semibold)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .help("Save scanned document (⌘S)")
            }
        }
    }

    private static func pageDetailTags(for page: ScannedPage) -> String {
        var tags: [String] = ["\(page.postColorMode.shortLabel) (\(intensityLabel(page.filterIntensity)))"]
        let rot = ((page.rotationDegrees % 360) + 360) % 360
        if rot != 0 { tags.append("\(rot)°") }
        if abs(page.straightenDegrees) > 0.1 {
            tags.append(String(format: "%+.1f°", page.straightenDegrees))
        }
        if !page.cropRect.isFullImage { tags.append("Cropped") }
        if page.contentScale < 0.999 {
            tags.append("\(Int((page.contentScale * 100).rounded()))% scale")
        }
        if page.viewportState.isZoomed {
            tags.append("\(page.viewportState.zoomPercent)% zoom")
        }
        return tags.joined(separator: " · ")
    }

    // MARK: - Helpers & Panels

    private var previewMaxDimension: CGFloat? {
        if zoomScale <= 1.25 { return 1400 }
        if zoomScale <= 2.5 { return 2400 }
        return nil
    }

    private func resetZoom() {
        panDragStart = nil
        store.updateSelectedScannedPage { $0.viewportState = .identity }
    }

    private func updateSelectedPageViewport(
        scale: CGFloat,
        pan: CGSize,
        fittedRect: CGRect,
        availableRect: CGRect,
        canvasBounds: CGRect
    ) {
        let clampedScale = ScanCanvasZoom.clampScale(scale)
        let isIdentity = abs(clampedScale - 1.0) <= 0.005 && abs(pan.width) < 0.5 && abs(pan.height) < 0.5
        let effectiveFitted = fittedRect.width > 1 ? fittedRect : lastCanvasFittedRect
        let effectiveAvailable = availableRect.width > 1 ? availableRect : lastCanvasAvailableRect
        let effectiveBounds = canvasBounds.width > 1 ? canvasBounds : lastCanvasBounds
        store.updateSelectedScannedPage { page in
            if isIdentity {
                page.viewportState = .identity
            } else {
                page.viewportState = ScanViewportState(
                    zoomScale: Double(clampedScale),
                    panX: Double(pan.width),
                    panY: Double(pan.height),
                    fittedRect: effectiveFitted,
                    availableRect: effectiveAvailable,
                    canvasBounds: effectiveBounds
                )
            }
        }
    }

    private func syncCanvasGeometry(
        fittedRect: CGRect,
        availableRect: CGRect,
        canvasBounds: CGRect
    ) {
        lastCanvasFittedRect = fittedRect
        lastCanvasAvailableRect = availableRect
        lastCanvasViewportSize = availableRect.size
        lastCanvasBounds = canvasBounds

        guard !isCropping, let page = selectedPage, page.viewportState.isZoomed else { return }
        let vp = page.viewportState
        let changed = abs(vp.fittedW - Double(fittedRect.width)) > 0.5
            || abs(vp.fittedH - Double(fittedRect.height)) > 0.5
            || abs(vp.boundsW - Double(canvasBounds.width)) > 0.5
            || abs(vp.boundsH - Double(canvasBounds.height)) > 0.5
        guard changed else { return }
        updateSelectedPageViewport(
            scale: CGFloat(vp.zoomScale),
            pan: vp.panOffset,
            fittedRect: fittedRect,
            availableRect: availableRect,
            canvasBounds: canvasBounds
        )
    }

    private func applyZoom(
        to targetScale: CGFloat,
        around anchor: CGPoint?,
        fittedRect: CGRect,
        availableRect: CGRect,
        canvasBounds: CGRect
    ) {
        let effectiveFitted = fittedRect.width > 1 ? fittedRect : CGRect(x: 0, y: 0, width: 400, height: 500)
        let effectiveAvailable = availableRect.width > 1 ? availableRect : effectiveFitted
        let effectiveBounds = canvasBounds.width > 1 ? canvasBounds : effectiveAvailable
        let result = ScanCanvasZoom.zoomed(
            currentScale: zoomScale,
            currentPan: panOffset,
            to: targetScale,
            around: anchor,
            fittedRect: effectiveFitted,
            viewportSize: effectiveAvailable.size
        )
        updateSelectedPageViewport(
            scale: result.scale,
            pan: result.pan,
            fittedRect: effectiveFitted,
            availableRect: effectiveAvailable,
            canvasBounds: effectiveBounds
        )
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
        guard let page = selectedPage,
              let cg = ScanImageProcessor.renderProcessedCGImage(for: page.withLiveZoomApplied()) else { return }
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

    private var exportModeDescription: String {
        let total = store.scannedPages.count
        let selectedCount = resolvedExportTarget.pages.count
        let ext = exportFormat.fileExtension.uppercased()
        switch exportMode {
        case .combined:
            if selectedCount == 0 {
                return "Select at least 1 page below to combine and export."
            }
            let scope = selectedCount == total ? "all \(total)" : "\(selectedCount) selected"
            return exportFormat == .pdf
                ? "Stitches \(scope) pages into 1 multi-page PDF."
                : "Stitches \(scope) pages vertically into 1 continuous \(ext) image."
        case .separateFiles:
            if selectedCount == 0 {
                return "Select at least 1 page below to export separately."
            }
            let scope = selectedCount == total ? "all \(total)" : "\(selectedCount) selected"
            let folderSuffix = (selectedCount > 1 && separateFilesInSubfolder) ? " inside a new subfolder" : ""
            return "Exports \(scope) pages as individual numbered \(ext) files\(folderSuffix)."
        case .currentPageOnly:
            let pNum = selectedPage?.pageNumber ?? total
            return "Exports only Page \(pNum) as a single \(ext) file."
        }
    }

    private func applyCurrentZoomToSelectedPage() {
        guard let page = selectedPage, page.viewportState.isZoomed else { return }
        let pct = page.viewportState.zoomPercent
        let wasZoomedIn = page.viewportState.zoomScale > 1.0
        let framed = page.withLiveZoomApplied()
        withAnimation(.easeOut(duration: 0.14)) {
            panDragStart = nil
            store.updateSelectedScannedPage {
                $0.cropRect = framed.cropRect
                $0.contentScale = framed.contentScale
                $0.viewportState = .identity
            }
        }
        if wasZoomedIn {
            exportBanner = "Applied zoomed-in framing (\(pct)%) to Page \(page.pageNumber). Click Reset to restore full scan."
        } else {
            let scalePct = Int((framed.contentScale * 100).rounded())
            exportBanner = "Scaled Page \(page.pageNumber) to \(scalePct)% on a white page. Click Reset to restore full size."
        }
    }

    private func applyAllZoomedPages() {
        panDragStart = nil
        let count = withAnimation(.easeOut(duration: 0.14)) {
            store.applyAllZoomedPagesFraming()
        }
        if count > 0 {
            exportBanner = "Applied zoom framing to all \(count) zoomed page\(count == 1 ? "" : "s"). Click Reset on any page to restore."
        }
    }

    private func saveScannedDocument() {
        guard !store.scannedPages.isEmpty else { return }
        let panel = NSSavePanel()
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd_HHmm"
        let currentFmt = exportFormat
        let currentScale = exportScale
        let currentMode = exportMode
        let currentPageNum = selectedPage?.pageNumber ?? store.scannedPages.count
        panel.nameFieldStringValue = "Canon_MX490_Scan_\(formatter.string(from: Date())).\(currentFmt.fileExtension)"
        panel.allowedContentTypes = [Self.utType(for: currentFmt)]
        panel.canCreateDirectories = true

        let hasZoomAny = !isCropping && store.scannedPages.contains(where: \.viewportState.isZoomed)
        let pageStates = store.scannedPages.map { (id: $0.id, number: $0.pageNumber, included: $0.includedInExport) }

        let accessory = SaveExportAccessoryController(
            panel: panel,
            pages: pageStates,
            selectedPageNumber: currentPageNum,
            initialMode: currentMode,
            initialFormat: currentFmt,
            initialScale: currentScale,
            initialSeparateInSubfolder: separateFilesInSubfolder,
            showZoomCheckbox: hasZoomAny,
            initialApplyZoom: applyLiveZoomOnExport,
            zoomCheckboxTitle: { mode in
                let target = ScanImageProcessor.resolveExportTarget(
                    allPages: store.scannedPages,
                    selectedPageID: selectedPage?.id,
                    mode: mode
                )
                let zoomed = target.pages.filter(\.viewportState.isZoomed)
                guard !zoomed.isEmpty else { return "Include zoomed framing (none on selected pages)" }
                if zoomed.count == 1, let only = zoomed.first {
                    let hint = only.viewportState.zoomScale < 1.0 ? "shrunk on white page" : "close-up framing"
                    return target.pages.count > 1
                        ? "Apply Page \(only.pageNumber) zoom (\(only.viewportState.zoomPercent)% — \(hint)) to export"
                        : "Save zoomed view (\(only.viewportState.zoomPercent)% — \(hint))"
                }
                let list = zoomed.prefix(3).map { "P\($0.pageNumber): \($0.viewportState.zoomPercent)%" }.joined(separator: ", ")
                let more = zoomed.count > 3 ? ", …" : ""
                return "Apply zoomed framing for all \(zoomed.count) zoomed pages (\(list)\(more))"
            },
            estimateDimensions: { mode, fmt, scale, applyZoom in
                let target = ScanImageProcessor.resolveExportTarget(
                    allPages: store.scannedPages,
                    selectedPageID: selectedPage?.id,
                    mode: mode
                )
                return ScanImageProcessor.estimatedOutputDescription(
                    for: target.pages,
                    format: fmt,
                    stitchAsSingleDocument: target.stitchAsSingleDocument,
                    outputScale: scale.factor,
                    applyLiveZoom: applyZoom
                )
            },
            summarizeCombinedSettings: { mode, applyZoom in
                let target = ScanImageProcessor.resolveExportTarget(
                    allPages: store.scannedPages,
                    selectedPageID: selectedPage?.id,
                    mode: mode
                )
                if target.pages.isEmpty {
                    return "No pages checked — select at least 1 page above to save."
                }
                return "Included edits: " + ScanImageProcessor.combinedSettingsSummary(
                    for: target.pages,
                    includeLiveZoom: applyZoom
                )
            },
            onModeChanged: { newMode in
                exportModeRaw = newMode.rawValue
            },
            onFormatChanged: { newFmt in
                exportFormatRaw = newFmt.rawValue
            },
            onScaleChanged: { newScale in
                exportScaleRaw = newScale.rawValue
            },
            onZoomViewChanged: { enabled in
                applyLiveZoomOnExport = enabled
            },
            onSubfolderChanged: { enabled in
                separateFilesInSubfolder = enabled
            },
            onPageInclusionChanged: { pageID, included in
                store.setScannedPageIncludedInExport(id: pageID, included: included)
            },
            onAllPagesInclusionChanged: { included in
                store.setAllScannedPagesIncludedInExport(included)
            }
        )
        panel.accessoryView = accessory.view

        let response = withExtendedLifetime(accessory) {
            panel.runModal()
        }
        if response == .OK, let url = panel.url {
            let chosenFormat = exportFormat
            let chosenScale = exportScale
            let target = resolvedExportTarget
            guard !target.pages.isEmpty else {
                exportBanner = "No pages were checked for export — select at least 1 page and try again."
                inspectorTab = .export
                return
            }
            let useZoom = applyLiveZoomOnExport
            let useSubfolder = separateFilesInSubfolder
            do {
                try ScanImageProcessor.exportPages(
                    target.pages,
                    format: chosenFormat,
                    stitchAsSingleDocument: target.stitchAsSingleDocument,
                    createSubfolderForSeparateFiles: useSubfolder,
                    outputScale: chosenScale.factor,
                    applyLiveZoom: useZoom,
                    to: url
                )
                let n = target.pages.count
                let zoomedIncluded = target.pages.filter(\.viewportState.isZoomed)
                var details: [String] = []
                if chosenScale != .percent100 { details.append("\(chosenScale.rawValue)% size") }
                if useZoom && !zoomedIncluded.isEmpty {
                    if zoomedIncluded.count == 1 {
                        details.append("P\(zoomedIncluded[0].pageNumber) \(zoomedIncluded[0].viewportState.zoomPercent)% zoom")
                    } else {
                        details.append("all \(zoomedIncluded.count) page zooms")
                    }
                }
                let detailSuffix = details.isEmpty ? "" : " (\(details.joined(separator: ", ")))"

                store.lastGoogleDriveUploadLink = nil
                if n > 1 && !target.stitchAsSingleDocument {
                    let outputDir = ScanImageProcessor.separateExportDirectory(for: url, createSubfolder: useSubfolder)
                    lastLocalExportURL = outputDir
                    if useSubfolder {
                        exportBanner = "Saved \(n) separate \(chosenFormat.fileExtension.uppercased()) files into new folder “\(outputDir.lastPathComponent)”\(detailSuffix)."
                    } else {
                        exportBanner = "Saved \(n) separate \(chosenFormat.fileExtension.uppercased()) files in \(outputDir.lastPathComponent)\(detailSuffix)."
                    }
                } else if n > 1 && chosenFormat != .pdf {
                    lastLocalExportURL = url
                    exportBanner = "Saved stitched \(n)-page image as \(url.lastPathComponent)\(detailSuffix)."
                } else if n > 1 {
                    lastLocalExportURL = url
                    exportBanner = "Saved \(n)-page PDF as \(url.lastPathComponent)\(detailSuffix)."
                } else {
                    lastLocalExportURL = url
                    exportBanner = "Saved \(url.lastPathComponent)\(detailSuffix)."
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

// MARK: - Native NSSavePanel Unified Export Options Accessory View

@MainActor
private final class SaveExportAccessoryController: NSObject {
    let view: NSView
    private weak var panel: NSSavePanel?
    private var pages: [(id: UUID, number: Int, included: Bool)]
    private let selectedPageNumber: Int
    private let modePopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let formatPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let scalePopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let dimensionsLabel = NSTextField(labelWithString: "")
    private let subfolderCheckbox = NSButton(checkboxWithTitle: "Put separate files in a new subfolder (named after Save As)", target: nil, action: nil)
    private let zoomViewCheckbox = NSButton(checkboxWithTitle: "", target: nil, action: nil)
    private let combinedSummaryLabel = NSTextField(wrappingLabelWithString: "")
    private let allPagesButton = NSButton(title: "All", target: nil, action: nil)
    private var pageCheckboxes: [NSButton] = []
    private let showZoomCheckbox: Bool
    private let zoomCheckboxTitle: (ScanExportMode) -> String
    private let estimateDimensions: (ScanExportMode, ScanExportFormat, ScanExportScale, Bool) -> String
    private let summarizeCombinedSettings: (ScanExportMode, Bool) -> String
    private let onModeChanged: (ScanExportMode) -> Void
    private let onFormatChanged: (ScanExportFormat) -> Void
    private let onScaleChanged: (ScanExportScale) -> Void
    private let onZoomViewChanged: (Bool) -> Void
    private let onSubfolderChanged: (Bool) -> Void
    private let onPageInclusionChanged: (UUID, Bool) -> Void
    private let onAllPagesInclusionChanged: (Bool) -> Void
    private var selectedMode: ScanExportMode
    private var selectedFormat: ScanExportFormat
    private var selectedScale: ScanExportScale
    private var separateInSubfolder: Bool
    private var zoomViewEnabled: Bool

    private var pageCount: Int { pages.count }
    private var includedPageCount: Int { pages.filter(\.included).count }

    init(
        panel: NSSavePanel,
        pages: [(id: UUID, number: Int, included: Bool)],
        selectedPageNumber: Int,
        initialMode: ScanExportMode,
        initialFormat: ScanExportFormat,
        initialScale: ScanExportScale,
        initialSeparateInSubfolder: Bool,
        showZoomCheckbox: Bool,
        initialApplyZoom: Bool,
        zoomCheckboxTitle: @escaping (ScanExportMode) -> String,
        estimateDimensions: @escaping (ScanExportMode, ScanExportFormat, ScanExportScale, Bool) -> String,
        summarizeCombinedSettings: @escaping (ScanExportMode, Bool) -> String,
        onModeChanged: @escaping (ScanExportMode) -> Void,
        onFormatChanged: @escaping (ScanExportFormat) -> Void,
        onScaleChanged: @escaping (ScanExportScale) -> Void,
        onZoomViewChanged: @escaping (Bool) -> Void,
        onSubfolderChanged: @escaping (Bool) -> Void,
        onPageInclusionChanged: @escaping (UUID, Bool) -> Void,
        onAllPagesInclusionChanged: @escaping (Bool) -> Void
    ) {
        self.panel = panel
        self.pages = pages
        self.selectedPageNumber = selectedPageNumber
        self.selectedMode = initialMode
        self.selectedFormat = initialFormat
        self.selectedScale = initialScale
        self.separateInSubfolder = initialSeparateInSubfolder
        self.showZoomCheckbox = showZoomCheckbox
        self.zoomViewEnabled = initialApplyZoom
        self.zoomCheckboxTitle = zoomCheckboxTitle
        self.estimateDimensions = estimateDimensions
        self.summarizeCombinedSettings = summarizeCombinedSettings
        self.onModeChanged = onModeChanged
        self.onFormatChanged = onFormatChanged
        self.onScaleChanged = onScaleChanged
        self.onZoomViewChanged = onZoomViewChanged
        self.onSubfolderChanged = onSubfolderChanged
        self.onPageInclusionChanged = onPageInclusionChanged
        self.onAllPagesInclusionChanged = onAllPagesInclusionChanged

        var height: CGFloat = 72
        if pages.count > 1 { height += 32 + 30 + 26 + 28 }
        if showZoomCheckbox { height += 26 }
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 500, height: height))
        self.view = container
        super.init()

        var constraints: [NSLayoutConstraint] = []
        var topAnchor: NSLayoutYAxisAnchor = container.topAnchor
        var topOffset: CGFloat = 10

        if pageCount > 1 {
            let modeLabel = NSTextField(labelWithString: "Pages:")
            modeLabel.font = .systemFont(ofSize: 12.5)
            modeLabel.alignment = .right
            modeLabel.translatesAutoresizingMaskIntoConstraints = false

            modePopup.target = self
            modePopup.action = #selector(modeDidChange)
            modePopup.translatesAutoresizingMaskIntoConstraints = false
            rebuildModePopupItems()

            container.addSubview(modeLabel)
            container.addSubview(modePopup)
            constraints += [
                modeLabel.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 16),
                modeLabel.topAnchor.constraint(equalTo: topAnchor, constant: topOffset),
                modeLabel.widthAnchor.constraint(equalToConstant: 82),
                modePopup.leadingAnchor.constraint(equalTo: modeLabel.trailingAnchor, constant: 8),
                modePopup.centerYAnchor.constraint(equalTo: modeLabel.centerYAnchor),
                modePopup.trailingAnchor.constraint(lessThanOrEqualTo: container.trailingAnchor, constant: -16),
            ]

            // Per-page checkbox selector strip
            let includeLabel = NSTextField(labelWithString: "Include:")
            includeLabel.font = .systemFont(ofSize: 12)
            includeLabel.textColor = .secondaryLabelColor
            includeLabel.alignment = .right
            includeLabel.translatesAutoresizingMaskIntoConstraints = false

            allPagesButton.bezelStyle = .inline
            allPagesButton.controlSize = .small
            allPagesButton.font = .systemFont(ofSize: 11, weight: .medium)
            allPagesButton.target = self
            allPagesButton.action = #selector(toggleAllPages)
            allPagesButton.translatesAutoresizingMaskIntoConstraints = false

            let checkStack = NSStackView()
            checkStack.orientation = .horizontal
            checkStack.alignment = .centerY
            checkStack.spacing = 8
            checkStack.translatesAutoresizingMaskIntoConstraints = false

            for (idx, p) in pages.enumerated() {
                let cb = NSButton(checkboxWithTitle: "P\(p.number)", target: self, action: #selector(pageCheckboxDidChange(_:)))
                cb.controlSize = .small
                cb.font = .monospacedSystemFont(ofSize: 11, weight: .medium)
                cb.tag = idx
                cb.state = p.included ? .on : .off
                pageCheckboxes.append(cb)
                checkStack.addArrangedSubview(cb)
            }

            let scroll = NSScrollView()
            scroll.drawsBackground = false
            scroll.borderType = .noBorder
            scroll.hasHorizontalScroller = false
            scroll.hasVerticalScroller = false
            scroll.documentView = checkStack
            scroll.translatesAutoresizingMaskIntoConstraints = false

            container.addSubview(includeLabel)
            container.addSubview(allPagesButton)
            container.addSubview(scroll)

            constraints += [
                includeLabel.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 16),
                includeLabel.topAnchor.constraint(equalTo: modeLabel.bottomAnchor, constant: 11),
                includeLabel.widthAnchor.constraint(equalToConstant: 82),
                allPagesButton.leadingAnchor.constraint(equalTo: includeLabel.trailingAnchor, constant: 8),
                allPagesButton.centerYAnchor.constraint(equalTo: includeLabel.centerYAnchor),
                scroll.leadingAnchor.constraint(equalTo: allPagesButton.trailingAnchor, constant: 8),
                scroll.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -16),
                scroll.centerYAnchor.constraint(equalTo: includeLabel.centerYAnchor),
                scroll.heightAnchor.constraint(equalToConstant: 22),
                checkStack.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
                checkStack.bottomAnchor.constraint(equalTo: scroll.contentView.bottomAnchor),
                checkStack.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            ]

            topAnchor = includeLabel.bottomAnchor
            topOffset = 12
        }

        let formatLabel = NSTextField(labelWithString: "Format:")
        formatLabel.font = .systemFont(ofSize: 12.5)
        formatLabel.alignment = .right
        formatLabel.translatesAutoresizingMaskIntoConstraints = false

        for fmt in ScanExportFormat.allCases {
            formatPopup.addItem(withTitle: fmt.rawValue)
        }
        formatPopup.selectItem(withTitle: initialFormat.rawValue)
        formatPopup.target = self
        formatPopup.action = #selector(formatDidChange)
        formatPopup.translatesAutoresizingMaskIntoConstraints = false

        let scaleLabel = NSTextField(labelWithString: "Output Size:")
        scaleLabel.font = .systemFont(ofSize: 12.5)
        scaleLabel.alignment = .right
        scaleLabel.translatesAutoresizingMaskIntoConstraints = false

        for sc in ScanExportScale.allCases {
            scalePopup.addItem(withTitle: sc.displayName)
            scalePopup.lastItem?.tag = sc.rawValue
        }
        scalePopup.selectItem(withTag: initialScale.rawValue)
        scalePopup.target = self
        scalePopup.action = #selector(scaleDidChange)
        scalePopup.translatesAutoresizingMaskIntoConstraints = false

        dimensionsLabel.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        dimensionsLabel.textColor = .secondaryLabelColor
        dimensionsLabel.lineBreakMode = .byTruncatingTail
        dimensionsLabel.translatesAutoresizingMaskIntoConstraints = false

        container.addSubview(formatLabel)
        container.addSubview(formatPopup)
        container.addSubview(scaleLabel)
        container.addSubview(scalePopup)
        container.addSubview(dimensionsLabel)

        constraints += [
            formatLabel.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 16),
            formatLabel.topAnchor.constraint(equalTo: topAnchor, constant: topOffset),
            formatLabel.widthAnchor.constraint(equalToConstant: 82),
            formatPopup.leadingAnchor.constraint(equalTo: formatLabel.trailingAnchor, constant: 8),
            formatPopup.centerYAnchor.constraint(equalTo: formatLabel.centerYAnchor),
            formatPopup.widthAnchor.constraint(greaterThanOrEqualToConstant: 170),

            scaleLabel.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 16),
            scaleLabel.topAnchor.constraint(equalTo: formatLabel.bottomAnchor, constant: 12),
            scaleLabel.widthAnchor.constraint(equalToConstant: 82),
            scalePopup.leadingAnchor.constraint(equalTo: scaleLabel.trailingAnchor, constant: 8),
            scalePopup.centerYAnchor.constraint(equalTo: scaleLabel.centerYAnchor),
            scalePopup.widthAnchor.constraint(greaterThanOrEqualToConstant: 145),

            dimensionsLabel.leadingAnchor.constraint(equalTo: scalePopup.trailingAnchor, constant: 10),
            dimensionsLabel.trailingAnchor.constraint(lessThanOrEqualTo: container.trailingAnchor, constant: -14),
            dimensionsLabel.centerYAnchor.constraint(equalTo: scalePopup.centerYAnchor),
        ]

        var bottomAnchor = scaleLabel.bottomAnchor

        if pageCount > 1 {
            subfolderCheckbox.state = initialSeparateInSubfolder ? .on : .off
            subfolderCheckbox.target = self
            subfolderCheckbox.action = #selector(subfolderDidChange)
            subfolderCheckbox.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview(subfolderCheckbox)
            constraints += [
                subfolderCheckbox.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 16),
                subfolderCheckbox.topAnchor.constraint(equalTo: bottomAnchor, constant: 10),
            ]
            bottomAnchor = subfolderCheckbox.bottomAnchor
        }

        if showZoomCheckbox {
            zoomViewCheckbox.state = initialApplyZoom ? .on : .off
            zoomViewCheckbox.target = self
            zoomViewCheckbox.action = #selector(zoomViewDidChange)
            zoomViewCheckbox.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview(zoomViewCheckbox)
            constraints += [
                zoomViewCheckbox.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 16),
                zoomViewCheckbox.topAnchor.constraint(equalTo: bottomAnchor, constant: 10),
            ]
            bottomAnchor = zoomViewCheckbox.bottomAnchor
        }

        if pageCount > 1 {
            combinedSummaryLabel.font = .systemFont(ofSize: 11)
            combinedSummaryLabel.textColor = .secondaryLabelColor
            combinedSummaryLabel.maximumNumberOfLines = 2
            combinedSummaryLabel.lineBreakMode = .byTruncatingTail
            combinedSummaryLabel.preferredMaxLayoutWidth = 468
            combinedSummaryLabel.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview(combinedSummaryLabel)
            constraints += [
                combinedSummaryLabel.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 16),
                combinedSummaryLabel.trailingAnchor.constraint(lessThanOrEqualTo: container.trailingAnchor, constant: -16),
                combinedSummaryLabel.topAnchor.constraint(equalTo: bottomAnchor, constant: 7),
            ]
        }

        NSLayoutConstraint.activate(constraints)
        refreshDynamicLabels()
    }

    private func rebuildModePopupItems() {
        modePopup.removeAllItems()
        let selectedCount = includedPageCount
        let scope = selectedCount == pageCount ? "all \(pageCount)" : "\(selectedCount) of \(pageCount)"
        let combinedTitle = selectedFormat == .pdf
            ? "Combined — Stitch \(scope) pages into 1 multi-page PDF"
            : "Combined — Stitch \(scope) pages into 1 \(selectedFormat.fileExtension.uppercased())"
        let items: [(String, ScanExportMode)] = [
            (combinedTitle, .combined),
            ("Separate — Save \(selectedCount) individual file\(selectedCount == 1 ? "" : "s") (one per page)", .separateFiles),
            ("Page \(selectedPageNumber) Only — Save just the current page", .currentPageOnly),
        ]
        for (idx, item) in items.enumerated() {
            modePopup.addItem(withTitle: item.0)
            modePopup.item(at: idx)?.representedObject = item.1.rawValue
            if item.1 == selectedMode {
                modePopup.selectItem(at: idx)
            }
        }
    }

    private func refreshDynamicLabels() {
        dimensionsLabel.stringValue = estimateDimensions(selectedMode, selectedFormat, selectedScale, zoomViewEnabled)
        if showZoomCheckbox {
            zoomViewCheckbox.title = zoomCheckboxTitle(selectedMode)
        }
        if pageCount > 1 {
            let allowSubset = (selectedMode != .currentPageOnly)
            let allChecked = includedPageCount == pageCount
            allPagesButton.title = allChecked ? "None" : "All"
            allPagesButton.isEnabled = allowSubset
            for cb in pageCheckboxes {
                cb.isEnabled = allowSubset
            }
            subfolderCheckbox.isEnabled = (selectedMode == .separateFiles && includedPageCount > 1)
            let summary = summarizeCombinedSettings(selectedMode, zoomViewEnabled)
            combinedSummaryLabel.stringValue = summary
            combinedSummaryLabel.textColor = (allowSubset && includedPageCount == 0) ? .systemRed : .secondaryLabelColor
        }
    }

    @objc private func modeDidChange() {
        guard let raw = modePopup.selectedItem?.representedObject as? String,
              let mode = ScanExportMode(rawValue: raw) else { return }
        selectedMode = mode
        onModeChanged(mode)
        refreshDynamicLabels()
    }

    @objc private func pageCheckboxDidChange(_ sender: NSButton) {
        let idx = sender.tag
        guard pages.indices.contains(idx) else { return }
        let included = (sender.state == .on)
        pages[idx].included = included
        onPageInclusionChanged(pages[idx].id, included)
        rebuildModePopupItems()
        refreshDynamicLabels()
    }

    @objc private func toggleAllPages() {
        let targetState = includedPageCount < pageCount
        for i in pages.indices {
            pages[i].included = targetState
            if pageCheckboxes.indices.contains(i) {
                pageCheckboxes[i].state = targetState ? .on : .off
            }
        }
        onAllPagesInclusionChanged(targetState)
        rebuildModePopupItems()
        refreshDynamicLabels()
    }

    @objc private func subfolderDidChange() {
        separateInSubfolder = (subfolderCheckbox.state == .on)
        onSubfolderChanged(separateInSubfolder)
    }

    @objc private func formatDidChange() {
        guard let title = formatPopup.selectedItem?.title,
              let fmt = ScanExportFormat(rawValue: title) else { return }
        selectedFormat = fmt
        onFormatChanged(fmt)
        if pageCount > 1 {
            rebuildModePopupItems()
        }
        refreshDynamicLabels()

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

    @objc private func scaleDidChange() {
        let tag = scalePopup.selectedItem?.tag ?? 100
        let sc = ScanExportScale(rawValue: tag) ?? .percent100
        selectedScale = sc
        onScaleChanged(sc)
        refreshDynamicLabels()
    }

    @objc private func zoomViewDidChange() {
        zoomViewEnabled = (zoomViewCheckbox.state == .on)
        onZoomViewChanged(zoomViewEnabled)
        refreshDynamicLabels()
    }
}

// MARK: - Direct Save to Google Drive Sheet

private struct GoogleDriveUploadSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Bindable var store: PrinterStore
    let selectedPageID: UUID?
    @Binding var exportMode: ScanExportMode
    @Binding var exportFormat: ScanExportFormat
    @Binding var exportScale: ScanExportScale
    @Binding var applyLiveZoom: Bool
    @Binding var separateFilesInSubfolder: Bool
    var onUploaded: (String) -> Void

    @State private var fileName: String = ""
    @State private var breadcrumbStack: [GoogleDriveFolder] = [.myDriveRoot]
    @State private var visibleFolders: [GoogleDriveFolder] = []
    @State private var folderSearchText: String = ""
    @State private var searchDebounceTask: Task<Void, Never>?
    @State private var showNewFolderRow: Bool = false
    @State private var newFolderName: String = ""
    @State private var showManualClientFields: Bool = false
    @State private var manualClientID: String = ""
    @State private var manualClientSecret: String = ""

    private var currentBrowsedFolder: GoogleDriveFolder {
        breadcrumbStack.last ?? .myDriveRoot
    }

    private var resolvedTarget: (pages: [ScannedPage], stitchAsSingleDocument: Bool) {
        ScanImageProcessor.resolveExportTarget(
            allPages: store.scannedPages,
            selectedPageID: selectedPageID,
            mode: exportMode
        )
    }

    private var zoomedTargetPages: [ScannedPage] {
        resolvedTarget.pages.filter(\.viewportState.isZoomed)
    }

    private var selectedPageNumber: Int {
        if let id = selectedPageID, let p = store.scannedPages.first(where: { $0.id == id }) {
            return p.pageNumber
        }
        return store.scannedPages.last?.pageNumber ?? 1
    }

    private var uploadButtonLabel: String {
        if store.isUploadingToGoogleDrive { return "Uploading…" }
        let target = resolvedTarget
        if target.pages.count == 1 {
            return "Upload Page \(target.pages[0].pageNumber) to Drive"
        }
        if target.stitchAsSingleDocument {
            return exportFormat == .pdf
                ? "Upload Combined \(target.pages.count)-Page PDF"
                : "Upload Stitched \(exportFormat.fileExtension.uppercased())"
        }
        return "Upload \(target.pages.count) Separate Files"
    }

    private var destinationDisplayPath: String {
        let base: String
        if store.selectedGoogleDriveFolderID == GoogleDriveFolder.myDriveRoot.id {
            base = "My Drive"
        } else if let idx = breadcrumbStack.firstIndex(where: { $0.id == store.selectedGoogleDriveFolderID }) {
            base = breadcrumbStack[...idx].map(\.name).joined(separator: " / ")
        } else if visibleFolders.contains(where: { $0.id == store.selectedGoogleDriveFolderID }) && folderSearchText.trimmingCharacters(in: .whitespaces).isEmpty {
            let prefix = breadcrumbStack.map(\.name).joined(separator: " / ")
            base = "\(prefix) / \(store.selectedGoogleDriveFolderName)"
        } else {
            base = store.selectedGoogleDriveFolderName
        }

        let target = resolvedTarget
        if !target.stitchAsSingleDocument && target.pages.count > 1 && separateFilesInSubfolder {
            let stem = (fileName as NSString).deletingPathExtension.trimmingCharacters(in: .whitespacesAndNewlines)
            let sub = stem.isEmpty ? "Canon_MX490_Scans" : stem
            return "\(base) / \(sub) (new folder)"
        }
        return base
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            // Header
            HStack(spacing: 10) {
                Image(systemName: "icloud.and.arrow.up.fill")
                    .font(.system(size: 22))
                    .foregroundStyle(Color.accentColor)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Save to Google Drive")
                        .font(.system(size: 15, weight: .semibold))
                    if let email = store.googleDriveAccountEmail, store.googleDriveSignedIn {
                        Text("Signed in as \(email)")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                    } else {
                        Text("Direct upload via Google Drive API v3")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Button("Close") { dismiss() }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }

            Divider()

            if !store.googleDriveSignedIn {
                setupSection
            } else {
                uploadFormSection
            }

            if let msg = store.googleDriveStatusMessage {
                HStack(alignment: .top, spacing: 6) {
                    if store.googleDriveStatusIsError {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(PixmaTheme.dangerRed)
                    }
                    Text(msg)
                        .font(.system(size: 11.5))
                        .foregroundStyle(store.googleDriveStatusIsError ? PixmaTheme.dangerRed : .secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Divider()

            // Footer
            HStack {
                if store.googleDriveSignedIn {
                    Button("Sign Out", role: .destructive) {
                        store.signOutGoogleDrive()
                    }
                    .buttonStyle(.link)
                    .font(.system(size: 11.5))
                }
                Spacer()
                Button("Cancel") { dismiss() }
                    .buttonStyle(.bordered)

                if store.googleDriveSignedIn {
                    Button {
                        Task {
                            let target = resolvedTarget
                            let results = await store.uploadScannedPagesToGoogleDrive(
                                pages: target.pages,
                                fileName: fileName,
                                format: exportFormat,
                                stitchAsSingleDocument: target.stitchAsSingleDocument,
                                createSubfolderForSeparateFiles: separateFilesInSubfolder,
                                outputScale: exportScale.factor,
                                applyLiveZoom: applyLiveZoom,
                                folderID: store.selectedGoogleDriveFolderID
                            )
                            if !results.isEmpty, let msg = store.googleDriveStatusMessage {
                                onUploaded(msg)
                                dismiss()
                            }
                        }
                    } label: {
                        HStack(spacing: 6) {
                            if store.isUploadingToGoogleDrive {
                                ProgressView().controlSize(.small)
                            } else {
                                Image(systemName: "icloud.and.arrow.up")
                            }
                            Text(uploadButtonLabel)
                                .fontWeight(.semibold)
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(store.isUploadingToGoogleDrive || resolvedTarget.pages.isEmpty || fileName.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
        .padding(18)
        .frame(width: 520)
        .onAppear {
            store.reloadGoogleDriveKeychainState()
            let fmt = DateFormatter()
            fmt.dateFormat = "yyyy-MM-dd_HHmm"
            fileName = "Canon_MX490_Scan_\(fmt.string(from: Date())).\(exportFormat.fileExtension)"
            if store.googleDriveSignedIn {
                loadCurrentFolderChildren()
            }
        }
        .onChange(of: store.googleDriveSignedIn) { _, signedIn in
            if signedIn {
                breadcrumbStack = [.myDriveRoot]
                folderSearchText = ""
                loadCurrentFolderChildren()
            }
        }
        .onChange(of: exportFormat) { _, newFmt in
            let base = (fileName as NSString).deletingPathExtension
            if !base.isEmpty {
                fileName = "\(base).\(newFmt.fileExtension)"
            }
        }
        .onChange(of: folderSearchText) { _, newQuery in
            searchDebounceTask?.cancel()
            let trimmed = newQuery.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                loadCurrentFolderChildren()
            } else {
                searchDebounceTask = Task {
                    try? await Task.sleep(nanoseconds: 250_000_000)
                    guard !Task.isCancelled else { return }
                    let hits = await store.searchGoogleDriveFolders(matching: trimmed)
                    guard !Task.isCancelled else { return }
                    visibleFolders = hits
                }
            }
        }
    }

    private var setupSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            if store.googleDriveHasLegacyKeychainItems {
                GlassCard(padding: 12) {
                    VStack(alignment: .leading, spacing: 8) {
                        Label("ONE-TIME KEYCHAIN MIGRATION", systemImage: "key.fill")
                            .font(.system(size: 10.5, weight: .bold))
                            .tracking(0.6)
                            .foregroundStyle(PixmaTheme.warnAmber)
                        Text("PixmaBar now saves OAuth credentials in a private local 0600 file so updates never trigger macOS Keychain prompts again. Migrate your existing Keychain credentials once below:")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        HStack(spacing: 8) {
                            Button("Migrate Existing Credentials Once") {
                                _ = store.migrateGoogleDriveFromLegacyKeychain()
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)

                            Button("Clear Old Keychain Items") {
                                store.dismissLegacyGoogleDriveKeychainItems()
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                    }
                }
            }

            GlassCard(padding: 12) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("1. GOOGLE CLOUD OAUTH CLIENT")
                            .font(.system(size: 10.5, weight: .bold))
                            .tracking(0.6)
                            .foregroundStyle(.secondary)
                        Spacer()
                        if store.googleDriveClientConfigured {
                            Label("Configured", systemImage: "checkmark.circle.fill")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(PixmaTheme.okGreen)
                        }
                    }

                    if let preview = store.googleDriveClientIDPreview {
                        Text("Client ID: \(preview)")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.secondary)
                    } else {
                        Text("Import the Desktop OAuth JSON downloaded from Google Cloud Console (APIs & Services → Credentials).")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    HStack(spacing: 8) {
                        Button {
                            openClientJSONPanel()
                        } label: {
                            Label(store.googleDriveClientConfigured ? "Replace JSON…" : "Import client_secret.json…", systemImage: "key.horizontal")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)

                        Button(showManualClientFields ? "Hide Manual" : "Enter Manually") {
                            showManualClientFields.toggle()
                        }
                        .buttonStyle(.link)
                        .font(.system(size: 11))

                        Spacer()

                        Button("Cloud Console ↗") {
                            if let url = URL(string: "https://console.cloud.google.com/apis/credentials") {
                                NSWorkspace.shared.open(url)
                            }
                        }
                        .buttonStyle(.link)
                        .font(.system(size: 11))
                    }

                    if showManualClientFields {
                        VStack(alignment: .leading, spacing: 6) {
                            TextField("Client ID (…apps.googleusercontent.com)", text: $manualClientID)
                                .textFieldStyle(.roundedBorder)
                            SecureField("Client Secret", text: $manualClientSecret)
                                .textFieldStyle(.roundedBorder)
                            Button("Save Credentials") {
                                if store.saveGoogleDriveClientCredentials(clientID: manualClientID, clientSecret: manualClientSecret) {
                                    manualClientSecret = ""
                                    showManualClientFields = false
                                }
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                            .disabled(manualClientID.trimmingCharacters(in: .whitespaces).isEmpty)
                        }
                        .padding(.top, 4)
                    }
                }
            }

            GlassCard(padding: 12) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("2. SIGN IN WITH GOOGLE")
                        .font(.system(size: 10.5, weight: .bold))
                        .tracking(0.6)
                        .foregroundStyle(.secondary)
                    Text("Opens your browser to authorize PixmaBar and saves your refresh token in private local storage (0600) — no Keychain prompts on updates.")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)

                    Button {
                        Task { await store.connectGoogleDrive() }
                    } label: {
                        HStack(spacing: 6) {
                            if store.isAuthenticatingGoogleDrive {
                                ProgressView().controlSize(.small)
                            } else {
                                Image(systemName: "person.badge.key.fill")
                            }
                            Text(store.isAuthenticatingGoogleDrive ? "Waiting for Browser Sign-In…" : "Sign in with Google")
                                .fontWeight(.semibold)
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .disabled(!store.googleDriveClientConfigured || store.isAuthenticatingGoogleDrive)
                }
            }
        }
    }

    private var uploadFormSection: some View {
        VStack(alignment: .leading, spacing: 11) {
            if !store.googleDriveHasFullDriveScope {
                HStack(spacing: 8) {
                    Image(systemName: "folder.badge.questionmark")
                        .foregroundStyle(PixmaTheme.warnAmber)
                    Text("Re-authorize once to save into any existing Drive folder (not just PixmaBar Scans).")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    Button(store.isAuthenticatingGoogleDrive ? "Opening…" : "Grant Access") {
                        Task {
                            await store.connectGoogleDrive()
                            loadCurrentFolderChildren()
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.mini)
                    .disabled(store.isAuthenticatingGoogleDrive)
                }
                .padding(9)
                .background(PixmaTheme.warnAmber.opacity(0.12), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(PixmaTheme.warnAmber.opacity(0.35), lineWidth: 0.75))
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("File Name")
                    .font(.system(size: 11.5, weight: .medium))
                TextField("Canon_MX490_Scan.pdf", text: $fileName)
                    .textFieldStyle(.roundedBorder)
            }

            // Interactive Browsable & Searchable Google Drive Folder Picker
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Text("Choose Google Drive Folder")
                        .font(.system(size: 11.5, weight: .medium))
                    Spacer()
                    Button {
                        if folderSearchText.trimmingCharacters(in: .whitespaces).isEmpty {
                            loadCurrentFolderChildren()
                        } else {
                            let q = folderSearchText
                            Task { visibleFolders = await store.searchGoogleDriveFolders(matching: q) }
                        }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    .disabled(store.isLoadingGoogleDriveFolders)
                    .help("Refresh folders")

                    Button {
                        showNewFolderRow.toggle()
                    } label: {
                        Label("New Folder", systemImage: "folder.badge.plus")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                }

                // Search bar across all Drive folders
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    TextField("Search all Google Drive folders…", text: $folderSearchText)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12))
                    if !folderSearchText.isEmpty {
                        Button {
                            folderSearchText = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.75))

                if showNewFolderRow {
                    HStack(spacing: 6) {
                        TextField("New folder inside \(currentBrowsedFolder.name)", text: $newFolderName)
                            .textFieldStyle(.roundedBorder)
                        Button("Create") {
                            let name = newFolderName
                            newFolderName = ""
                            showNewFolderRow = false
                            Task {
                                if let created = await store.createGoogleDriveFolder(named: name, inParentID: currentBrowsedFolder.id) {
                                    if !visibleFolders.contains(where: { $0.id == created.id }) {
                                        visibleFolders.insert(created, at: 0)
                                    }
                                }
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .disabled(newFolderName.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }

                // Folder Browser Container (Breadcrumbs + Scrollable Subfolder List)
                VStack(spacing: 0) {
                    // Breadcrumbs bar (click any folder to jump up or select it)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 4) {
                            ForEach(Array(breadcrumbStack.enumerated()), id: \.element.id) { idx, crumb in
                                if idx > 0 {
                                    Image(systemName: "chevron.right")
                                        .font(.system(size: 9, weight: .semibold))
                                        .foregroundStyle(.tertiary)
                                }
                                let isSelectedCrumb = (crumb.id == store.selectedGoogleDriveFolderID)
                                Button {
                                    folderSearchText = ""
                                    breadcrumbStack = Array(breadcrumbStack.prefix(idx + 1))
                                    store.selectGoogleDriveFolder(crumb)
                                    loadCurrentFolderChildren()
                                } label: {
                                    HStack(spacing: 3) {
                                        Image(systemName: idx == 0 ? "internaldrive" : "folder")
                                            .font(.system(size: 10))
                                        Text(crumb.name)
                                            .font(.system(size: 11, weight: isSelectedCrumb ? .semibold : .regular))
                                    }
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 3)
                                    .background(isSelectedCrumb ? Color.accentColor.opacity(0.16) : Color.clear, in: Capsule())
                                    .foregroundStyle(isSelectedCrumb ? Color.accentColor : .primary)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                    }

                    Divider()

                    // Scrollable folder list
                    Group {
                        if store.isLoadingGoogleDriveFolders && visibleFolders.isEmpty {
                            HStack(spacing: 8) {
                                ProgressView().controlSize(.small)
                                Text("Loading Google Drive folders…")
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                        } else if visibleFolders.isEmpty {
                            VStack(spacing: 4) {
                                Text(folderSearchText.isEmpty
                                    ? "No subfolders inside “\(currentBrowsedFolder.name)”"
                                    : "No folders matching “\(folderSearchText)”")
                                    .font(.system(size: 11.5, weight: .medium))
                                    .foregroundStyle(.secondary)
                                if folderSearchText.isEmpty {
                                    Text("File will be saved directly in “\(currentBrowsedFolder.name)”.")
                                        .font(.system(size: 10.5))
                                        .foregroundStyle(.tertiary)
                                }
                            }
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .padding(8)
                        } else {
                            ScrollView {
                                LazyVStack(spacing: 2) {
                                    ForEach(visibleFolders) { folder in
                                        let isSelected = (folder.id == store.selectedGoogleDriveFolderID)
                                        HStack(spacing: 8) {
                                            Button {
                                                store.selectGoogleDriveFolder(folder)
                                            } label: {
                                                HStack(spacing: 7) {
                                                    Image(systemName: isSelected ? "folder.fill" : "folder")
                                                        .font(.system(size: 12.5))
                                                        .foregroundStyle(isSelected ? Color.accentColor : .secondary)
                                                    Text(folder.name)
                                                        .font(.system(size: 12, weight: isSelected ? .semibold : .regular))
                                                        .foregroundStyle(.primary)
                                                        .lineLimit(1)
                                                        .truncationMode(.tail)
                                                    Spacer(minLength: 4)
                                                    if isSelected {
                                                        Image(systemName: "checkmark")
                                                            .font(.system(size: 10.5, weight: .bold))
                                                            .foregroundStyle(Color.accentColor)
                                                    }
                                                }
                                                .contentShape(Rectangle())
                                            }
                                            .buttonStyle(.plain)

                                            Button {
                                                openFolder(folder)
                                            } label: {
                                                Image(systemName: "chevron.right")
                                                    .font(.system(size: 10, weight: .semibold))
                                                    .foregroundStyle(.secondary)
                                                    .frame(width: 22, height: 22)
                                            }
                                            .buttonStyle(.plain)
                                            .help("Open “\(folder.name)” to browse subfolders")
                                        }
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 5)
                                        .background(
                                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                                .fill(isSelected ? Color.accentColor.opacity(0.13) : Color.clear)
                                        )
                                        .onTapGesture(count: 2) {
                                            openFolder(folder)
                                        }
                                    }
                                }
                                .padding(5)
                            }
                        }
                    }
                    .frame(height: 150)
                }
                .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.75))

                HStack(spacing: 5) {
                    Image(systemName: "folder.fill")
                        .font(.system(size: 10.5))
                        .foregroundStyle(Color.accentColor)
                    Text("Saving into:")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    Text(destinationDisplayPath)
                        .font(.system(size: 11, weight: .semibold))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()
                }
            }

            GlassCard(padding: 11) {
                let target = resolvedTarget
                let checkedCount = store.scannedPages.filter(\.includedInExport).count
                VStack(alignment: .leading, spacing: 9) {
                    if store.scannedPages.count > 1 {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Pages")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(.secondary)
                            Picker("Pages", selection: $exportMode) {
                                Text("Combined (1 File)").tag(ScanExportMode.combined)
                                Text("Separate (\(checkedCount) File\(checkedCount == 1 ? "" : "s"))").tag(ScanExportMode.separateFiles)
                                Text("Page \(selectedPageNumber) Only").tag(ScanExportMode.currentPageOnly)
                            }
                            .pickerStyle(.segmented)
                            .labelsHidden()
                        }

                        if exportMode != .currentPageOnly {
                            VStack(alignment: .leading, spacing: 5) {
                                HStack(spacing: 6) {
                                    Text("Select pages (\(checkedCount) of \(store.scannedPages.count))")
                                        .font(.system(size: 11, weight: .medium))
                                        .foregroundStyle(checkedCount == 0 ? PixmaTheme.warnAmber : .secondary)
                                    Spacer()
                                    let allChecked = checkedCount == store.scannedPages.count
                                    Button(allChecked ? "Uncheck All" : "Select All") {
                                        store.setAllScannedPagesIncludedInExport(!allChecked)
                                    }
                                    .buttonStyle(.link)
                                    .font(.system(size: 10.5))
                                }

                                ScrollView(.horizontal, showsIndicators: false) {
                                    HStack(spacing: 5) {
                                        ForEach(store.scannedPages) { page in
                                            Button {
                                                store.toggleScannedPageIncludedInExport(id: page.id)
                                            } label: {
                                                HStack(spacing: 3.5) {
                                                    Image(systemName: page.includedInExport ? "checkmark.square.fill" : "square")
                                                        .font(.system(size: 10.5))
                                                    Text("P\(page.pageNumber)")
                                                        .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                                                }
                                                .padding(.horizontal, 7)
                                                .padding(.vertical, 3.5)
                                                .background(
                                                    page.includedInExport ? Color.accentColor.opacity(0.16) : Color.primary.opacity(0.05),
                                                    in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                                                )
                                                .foregroundStyle(page.includedInExport ? Color.accentColor : .secondary)
                                            }
                                            .buttonStyle(.plain)
                                        }
                                    }
                                }
                            }
                        }

                        if exportMode == .separateFiles && target.pages.count > 1 {
                            Toggle("Create a new Drive subfolder for these \(target.pages.count) files", isOn: $separateFilesInSubfolder)
                                .font(.system(size: 11.5))
                        }
                    }

                    HStack(spacing: 10) {
                        Picker("Format", selection: $exportFormat) {
                            ForEach(ScanExportFormat.allCases) { f in
                                Text(f.rawValue).tag(f)
                            }
                        }
                        Picker("Size", selection: $exportScale) {
                            ForEach(ScanExportScale.allCases) { s in
                                Text(s.displayName).tag(s)
                            }
                        }
                    }

                    if !zoomedTargetPages.isEmpty {
                        let list = zoomedTargetPages.prefix(3).map { "P\($0.pageNumber): \($0.viewportState.zoomPercent)%" }.joined(separator: ", ")
                        let more = zoomedTargetPages.count > 3 ? ", …" : ""
                        Toggle("Include zoomed framing (\(list)\(more))", isOn: $applyLiveZoom)
                            .font(.system(size: 11.5))
                    }

                    if target.pages.isEmpty {
                        Text("Check at least 1 page above to upload.")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(PixmaTheme.warnAmber)
                    } else {
                        let dims = ScanImageProcessor.estimatedOutputDescription(
                            for: target.pages,
                            format: exportFormat,
                            stitchAsSingleDocument: target.stitchAsSingleDocument,
                            outputScale: exportScale.factor,
                            applyLiveZoom: applyLiveZoom
                        )
                        let summary = ScanImageProcessor.combinedSettingsSummary(
                            for: target.pages,
                            includeLiveZoom: applyLiveZoom
                        )
                        Text("\(dims) · \(summary)")
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }

    private func loadCurrentFolderChildren() {
        let targetID = currentBrowsedFolder.id
        Task {
            let children = await store.listGoogleDriveChildFolders(in: targetID)
            visibleFolders = children
        }
    }

    private func openFolder(_ folder: GoogleDriveFolder) {
        if !folderSearchText.isEmpty {
            folderSearchText = ""
            breadcrumbStack = [.myDriveRoot, folder]
        } else if let existingIdx = breadcrumbStack.firstIndex(where: { $0.id == folder.id }) {
            breadcrumbStack = Array(breadcrumbStack.prefix(existingIdx + 1))
        } else {
            breadcrumbStack.append(folder)
        }
        store.selectGoogleDriveFolder(folder)
        loadCurrentFolderChildren()
    }

    private func openClientJSONPanel() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.message = "Select your Google Cloud Desktop OAuth client_secret_*.json"
        if panel.runModal() == .OK, let url = panel.url {
            _ = store.importGoogleDriveClientJSON(url: url)
        }
    }
}
