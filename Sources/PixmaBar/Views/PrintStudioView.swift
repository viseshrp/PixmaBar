import SwiftUI
import AppKit
import UniformTypeIdentifiers
import PixmaCore

/// Full-fledged Print Studio with live WYSIWYG page/margin preview, non-destructive Preflight Dry-Run,
/// mandatory explicit Print Confirmation Sheet (zero accidental printing!), and Advanced Print controls hidden behind toggle.
public struct PrintStudioView: View {
    @Bindable public var store: PrinterStore
    @State private var isDropTargeted: Bool = false
    @State private var zoomScale: CGFloat = 1.0
    @State private var panOffset: CGSize = .zero
    @State private var panDragStart: CGSize? = nil
    @State private var lastFittedRect: CGRect = .zero
    @State private var lastViewportSize: CGSize = .zero
    @FocusState private var isCustomPagesFocused: Bool

    public init(store: PrinterStore) {
        self.store = store
    }

    public var body: some View {
        GeometryReader { geo in
            if geo.size.width >= 640 {
                HSplitView {
                    previewPane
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
                        previewPane
                            .frame(height: max(300, min(420, geo.size.height * 0.50)))
                        Divider()
                        controlsContent
                            .padding(16)
                    }
                }
            }
        }
        .sheet(isPresented: $store.showPrintConfirmSheet) {
            printConfirmationSheet
        }
        .onChange(of: store.printSettings) { oldSettings, newSettings in
            store.handlePrintSettingsChanged(from: oldSettings, to: newSettings)
        }
        .onChange(of: store.blackAndWhiteOnlyMode) { _, _ in
            store.preflightResult = nil
            store.updatePrintPreview()
        }
        .onChange(of: store.printPreviewPageIndex) { _, _ in
            resetZoom()
        }
        .onChange(of: store.printSource?.displayName) { _, _ in
            resetZoom()
        }
    }

    // MARK: - Left: WYSIWYG Paper Preview & Drop Zone

    private var previewPane: some View {
        VStack(spacing: 12) {
            // Document Header Bar
            Group {
                if let src = store.printSource {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 10) {
                            previewTitle(src.displayName)
                            Spacer(minLength: 6)
                            previewPaginationAndPicker
                        }
                        VStack(alignment: .leading, spacing: 8) {
                            previewTitle(src.displayName)
                            FlowLayout(horizontalSpacing: 8, verticalSpacing: 6) {
                                previewPaginationAndPicker
                            }
                        }
                    }
                } else {
                    HStack(spacing: 10) {
                        Text("Print Preview")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Spacer(minLength: 6)
                        Button("Open File…") { openFilePicker() }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                }
            }
            .padding(.horizontal, 18)
            .padding(.top, 14)

            // Canvas / Drop Zone
            ZStack {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Color.primary.opacity(isDropTargeted ? 0.08 : 0.035))
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .strokeBorder(
                                isDropTargeted ? Color.accentColor : Color.primary.opacity(0.08),
                                style: StrokeStyle(lineWidth: isDropTargeted ? 2 : 1, dash: store.printSource == nil ? [6, 5] : [])
                            )
                    )

                if let img = store.printPreviewImage {
                    let ptSize = store.printSettings.mediaSize.sizeInPoints
                    GeometryReader { canvasGeo in
                        let inset: CGFloat = 20
                        let availableRect = CGRect(
                            x: inset,
                            y: inset,
                            width: max(40, canvasGeo.size.width - inset * 2),
                            height: max(40, canvasGeo.size.height - inset * 2)
                        )
                        let fittedRect = Self.aspectFitRect(imageSize: ptSize, in: availableRect)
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
                            Image(nsImage: img)
                                .interpolation(.high)
                                .antialiased(true)
                                .resizable()
                                .frame(width: displayRect.width, height: displayRect.height)
                                .background(Color.white)
                                .clipShape(RoundedRectangle(cornerRadius: 3))
                                .shadow(color: .black.opacity(0.18), radius: 14, y: 6)
                                .overlay {
                                    if !store.printSettings.effectiveBorderless {
                                        let d = store.printSettings.mediaSize.dimensionsHundredthsMM
                                        let m = store.printSettings.mediaSize.standardMarginsHundredthsMM
                                        let l = displayRect.width * CGFloat(m.left) / CGFloat(d.x)
                                        let r = displayRect.width * CGFloat(m.right) / CGFloat(d.x)
                                        let t = displayRect.height * CGFloat(m.top) / CGFloat(d.y)
                                        let b = displayRect.height * CGFloat(m.bottom) / CGFloat(d.y)
                                        Rectangle()
                                            .strokeBorder(Color.accentColor.opacity(0.38), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                                            .padding(EdgeInsets(top: t, leading: l, bottom: b, trailing: r))
                                    }
                                }
                                .position(x: displayRect.midX, y: displayRect.midY)
                                .onTapGesture(count: 2) {
                                    withAnimation(.easeInOut(duration: 0.16)) {
                                        if abs(zoomScale - 1.0) < 0.05 {
                                            applyZoom(to: 2.0, around: nil, fittedRect: fittedRect, viewportSize: availableRect.size)
                                        } else {
                                            resetZoom()
                                        }
                                    }
                                }
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .contentShape(Rectangle())
                        .gesture(
                            DragGesture(minimumDistance: 2)
                                .onChanged { value in
                                    guard zoomScale > 1.01 else { return }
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
                            CanvasZoomEventMonitor(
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
                                }
                            )
                        )
                        .onAppear {
                            lastFittedRect = fittedRect
                            lastViewportSize = availableRect.size
                        }
                        .onChange(of: fittedRect) { _, newRect in
                            lastFittedRect = newRect
                            lastViewportSize = availableRect.size
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))

                    if store.isRenderingPreview {
                        ProgressView()
                            .controlSize(.regular)
                            .padding(12)
                            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
                    }

                    // Floating Zoom Controls Pill (Bottom-Right of Print Preview)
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
                                            fittedRect: lastFittedRect,
                                            viewportSize: lastViewportSize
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
                                            fittedRect: lastFittedRect,
                                            viewportSize: lastViewportSize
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
                } else {
                    VStack(spacing: 10) {
                        Image(systemName: "arrow.down.doc")
                            .font(.system(size: 34, weight: .light))
                            .foregroundStyle(.secondary)
                        Text("Drop a PDF, Image, or Text File Here")
                            .font(.system(size: 14.5, weight: .semibold))
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                        Text("Supports PDF, PNG, JPEG, HEIC, TIFF, and plain text.\nEverything rasterizes locally at 600 DPI — nothing prints until you confirm.")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                        Button("Choose File…") { openFilePicker() }
                            .buttonStyle(.borderedProminent)
                            .padding(.top, 4)
                    }
                    .padding(20)
                }
            }
            .padding(.horizontal, 18)
            .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
                guard let first = providers.first else { return false }
                _ = first.loadObject(ofClass: URL.self) { url, _ in
                    if let url {
                        Task { @MainActor in
                            store.loadPrintDocument(url: url)
                        }
                    }
                }
                return true
            }

            // Status / Preflight Footer Bar
            if let banner = store.printStatusBanner {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: banner.contains("error") || banner.contains("failed") ? "exclamationmark.triangle.fill" : "checkmark.seal.fill")
                        .foregroundStyle(banner.contains("error") || banner.contains("failed") ? PixmaTheme.dangerRed : PixmaTheme.okGreen)
                        .padding(.top, 1)
                    Text(banner)
                        .font(.system(size: 11.5, weight: .medium))
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                }
                .padding(.horizontal, 18)
                .padding(.bottom, 12)
            } else {
                Spacer().frame(height: 10)
            }
        }
    }

    private func previewTitle(_ name: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "doc.fill")
                .foregroundStyle(Color.accentColor)
            Text(name)
                .font(.system(size: 13, weight: .semibold))
                .lineLimit(1)
                .truncationMode(.middle)
        }
    }

    @ViewBuilder
    private var previewPaginationAndPicker: some View {
        if let err = store.printSelectionError {
            let isEmptyCustom = (err == .emptyCustomInput)
            HStack(spacing: 5) {
                Image(systemName: isEmptyCustom ? "info.circle.fill" : "exclamationmark.triangle.fill")
                    .font(.system(size: 10.5))
                Text(isEmptyCustom ? "Enter pages" : "Invalid pages")
                    .font(.system(size: 11, weight: .semibold))
                    .lineLimit(1)
            }
            .foregroundStyle(isEmptyCustom ? PixmaTheme.warnAmber : PixmaTheme.dangerRed)
            .padding(.horizontal, 8)
            .padding(.vertical, 3.5)
            .background(
                (isEmptyCustom ? PixmaTheme.warnAmber : PixmaTheme.dangerRed).opacity(0.12),
                in: Capsule()
            )
            .fixedSize(horizontal: true, vertical: false)
        } else if !store.selectedPrintPages.isEmpty {
            let pages = store.selectedPrintPages
            let total = max(1, store.printTotalPages)
            let seqIdx = max(0, min(store.printPreviewSequenceIndex, pages.count - 1))
            let currentSourcePage = pages[seqIdx]
            let isFiltered = store.printSettings.pageSelectionMode != .all || pages.count != total

            if pages.count > 1 {
                HStack(spacing: 6) {
                    Button {
                        store.stepPrintPreviewSequence(by: -1)
                    } label: {
                        Image(systemName: "chevron.left")
                    }
                    .disabled(seqIdx <= 0)

                    Text(
                        isFiltered
                            ? "Page \(currentSourcePage) · \(seqIdx + 1) of \(pages.count) selected"
                            : "Page \(currentSourcePage) of \(total)"
                    )
                    .font(.system(size: 11.5, weight: .medium))
                    .monospacedDigit()
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)

                    Button {
                        store.stepPrintPreviewSequence(by: 1)
                    } label: {
                        Image(systemName: "chevron.right")
                    }
                    .disabled(seqIdx >= pages.count - 1)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .fixedSize(horizontal: true, vertical: false)
            } else if total > 1 {
                Text("Page \(currentSourcePage) · 1 of 1 selected")
                    .font(.system(size: 11.5, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3.5)
                    .background(Color.primary.opacity(0.06), in: Capsule())
            }
        }
        Button("Choose Another…") { openFilePicker() }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .fixedSize(horizontal: true, vertical: false)
    }

    // MARK: - Right: Print Controls & Safety Confirmation

    private var controlsContent: some View {
        VStack(alignment: .leading, spacing: 14) {
            // Essential Settings Card
            GlassCard(padding: 14) {
                VStack(alignment: .leading, spacing: 12) {
                    Text("PRINT SETTINGS")
                        .font(.system(size: 10.5, weight: .bold))
                        .tracking(0.7)
                        .foregroundStyle(.secondary)

                    if store.blackAndWhiteOnlyMode {
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: "circle.lefthalf.filled")
                                .font(.system(size: 11.5))
                                .foregroundStyle(PixmaTheme.okGreen)
                                .padding(.top, 1)
                            Text("B&W Only Mode active — locked to PG-245 Black, Plain Paper, standard margins.")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 4)
                            Button("Unlock") {
                                store.blackAndWhiteOnlyMode = false
                            }
                            .buttonStyle(.link)
                            .font(.system(size: 11, weight: .semibold))
                            .fixedSize(horizontal: true, vertical: false)
                        }
                        .padding(8)
                        .background(PixmaTheme.okGreen.opacity(0.09), in: RoundedRectangle(cornerRadius: 8))
                    }

                    LabeledControl("Paper Size") {
                        Picker("Paper Size", selection: $store.printSettings.mediaSize) {
                            ForEach(MediaSizePreset.allCases) { size in
                                Text(size.displayName).tag(size)
                            }
                        }
                    }

                    Toggle(isOn: $store.printSettings.borderless) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text("Borderless Printing")
                                .font(.system(size: 12.5))
                                .fixedSize(horizontal: false, vertical: true)
                            if store.blackAndWhiteOnlyMode {
                                Text("Disabled in B&W Only Mode (borderless pulls color ink)")
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            } else if !store.printSettings.mediaSize.supportsBorderless {
                                Text("Available on Letter, A4, 4×6, 5×7, 8×10")
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                    .disabled(store.blackAndWhiteOnlyMode || !store.printSettings.mediaSize.supportsBorderless)

                    LabeledControl("Color Mode") {
                        Picker("Color Mode", selection: $store.printSettings.colorMode) {
                            ForEach(PrintColorMode.allCases) { mode in
                                Text(mode.displayName).tag(mode)
                            }
                        }
                        .disabled(store.blackAndWhiteOnlyMode)
                    }

                    if !store.blackAndWhiteOnlyMode,
                       !store.printSettings.colorMode.rendersGrayscale,
                       let colorInk = store.telemetry.colorCartridge, colorInk.isLow {
                        HStack(alignment: .top, spacing: 6) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.system(size: 11))
                                .padding(.top, 1)
                            Text("Color (\(colorInk.modelPartNumber ?? "CL-246")) is at \(colorInk.levelPercent)%.")
                                .font(.system(size: 11))
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 4)
                            Button("Use B&W") {
                                store.printSettings.colorMode = .monochrome
                            }
                            .buttonStyle(.link)
                            .font(.system(size: 11, weight: .semibold))
                            .fixedSize(horizontal: true, vertical: false)
                        }
                        .foregroundStyle(PixmaTheme.warnAmber)
                        .padding(8)
                        .background(PixmaTheme.warnAmber.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
                    }

                    LabeledControl("Quality") {
                        Picker("Quality", selection: $store.printSettings.quality) {
                            ForEach(PrintQuality.allCases) { q in
                                Text(q.displayName).tag(q)
                            }
                        }
                        .pickerStyle(.segmented)
                    }

                    LabeledControl("Media Type") {
                        Picker("Media Type", selection: $store.printSettings.mediaType) {
                            ForEach(PrintMediaType.allCases) { mt in
                                if store.blackAndWhiteOnlyMode && mt == .photographic {
                                    EmptyView()
                                } else {
                                    Text(mt.displayName).tag(mt)
                                }
                            }
                        }
                    }

                    LabeledControl("Scaling") {
                        Picker("Scaling", selection: $store.printSettings.scaling) {
                            ForEach(PrintScalingMode.allCases) { sc in
                                Text(sc.displayName).tag(sc)
                            }
                        }
                    }

                    LabeledControl("Pages") {
                        VStack(alignment: .leading, spacing: 6) {
                            Picker("Pages", selection: Binding(
                                get: { store.printSettings.pageSelectionMode },
                                set: { newMode in
                                    store.printSettings.pageSelectionMode = newMode
                                    store.printSettings.pageRangeStart = nil
                                    store.printSettings.pageRangeEnd = nil
                                    if newMode == .custom {
                                        Task { @MainActor in
                                            isCustomPagesFocused = true
                                        }
                                    }
                                }
                            )) {
                                ForEach(PrintPageSelectionMode.allCases) { mode in
                                    Text(mode.displayName).tag(mode)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)

                            if store.printSettings.pageSelectionMode == .custom {
                                let hasHardError: Bool = {
                                    guard store.printSource != nil, let err = store.printSelectionError else { return false }
                                    return err != .emptyCustomInput
                                }()
                                TextField("", text: $store.printSettings.customPageRange, prompt: Text("e.g. 1-5, 8, 11-13"))
                                    .textFieldStyle(.roundedBorder)
                                    .font(.system(size: 12, design: .monospaced))
                                    .focused($isCustomPagesFocused)
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                                            .strokeBorder(
                                                hasHardError ? PixmaTheme.dangerRed.opacity(0.75) : Color.clear,
                                                lineWidth: 1.25
                                            )
                                    )
                            }

                            pageSelectionFeedbackView
                        }
                    }
                    .disabled(store.printSource == nil)

                    HStack {
                        Text("Copies")
                            .font(.system(size: 12.5))
                        Spacer(minLength: 6)
                        Stepper(
                            "\(store.printSettings.clampedCopies)",
                            value: $store.printSettings.copies,
                            in: 1...99
                        )
                        .monospacedDigit()
                        .fixedSize(horizontal: true, vertical: false)
                    }
                }
            }

            // ADVANCED PRINT SETTINGS (Hidden behind global Advanced Mode toggle!)
            if store.showAdvancedFeatures {
                GlassCard(padding: 14) {
                    VStack(alignment: .leading, spacing: 11) {
                        Label("ADVANCED PRINT PIPELINE", systemImage: "slider.horizontal.3")
                            .font(.system(size: 10.5, weight: .bold))
                            .tracking(0.6)
                            .foregroundStyle(Color.accentColor)

                        Toggle(isOn: $store.printSettings.reversePageOrder) {
                            VStack(alignment: .leading, spacing: 1.5) {
                                Text("Reverse Page Order (Face-Up Stack)")
                                    .font(.system(size: 12))
                                    .fixedSize(horizontal: false, vertical: true)
                                Text("Sends pages last-to-first so face-up output matches your sequence.")
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }

                        Toggle(isOn: $store.printSettings.useIPPS) {
                            Text("Use Encrypted IPPS (:443 TLSv1.2)")
                                .font(.system(size: 12))
                                .fixedSize(horizontal: false, vertical: true)
                        }

                        LabeledControl("Raster Wire Format") {
                            Picker("Raster Wire Format", selection: $store.printSettings.rasterFormat) {
                                ForEach(RasterTransportFormat.allCases) { fmt in
                                    Text(fmt.displayName).tag(fmt)
                                }
                            }
                        }

                        if let pre = store.preflightResult {
                            Divider()
                            VStack(alignment: .leading, spacing: 4) {
                                Text("Preflight Verified (No Ink Used)")
                                    .font(.system(size: 11.5, weight: .semibold))
                                    .foregroundStyle(PixmaTheme.okGreen)
                                Text("Format: \(pre.formatUsed) · \(pre.pixelWidth)×\(pre.pixelHeight) px")
                                    .font(.system(size: 11, design: .monospaced))
                                    .fixedSize(horizontal: false, vertical: true)
                                Text("Payload: \(ByteCountFormatter.string(fromByteCount: Int64(pre.payloadBytes), countStyle: .file)) (\(pre.pageCount)p)")
                                    .font(.system(size: 11, design: .monospaced))
                                    .fixedSize(horizontal: false, vertical: true)
                                if !pre.selectedPages.isEmpty {
                                    Text("Sequence: \(ResolvedPrintPages.formatCompact(pre.selectedPages, maxItems: 10))")
                                        .font(.system(size: 11, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                if pre.printOrderPages.count > 1 && pre.printOrderPages != pre.selectedPages {
                                    Text("Send order: \(ResolvedPrintPages.formatCompact(pre.printOrderPages, maxItems: 10)) (Reverse)")
                                        .font(.system(size: 11, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                Text("IPP Validate-Job: \(String(format: "0x%04x", pre.ippValidationStatus)) (\(pre.ippValidationMessage))")
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                }
            }

            // Action Buttons: Preflight Dry-Run + Consent-Gated Print
            VStack(spacing: 8) {
                Button {
                    Task { await store.runPrintPreflight() }
                } label: {
                    HStack(spacing: 6) {
                        if store.isPreflightingPrint {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: "checkmark.shield")
                        }
                        Text("Dry-Run Preflight (Validate Only)")
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
                .disabled(store.printSource == nil || store.selectedPrinter == nil || store.isPreflightingPrint || store.isSubmittingPrint || store.printSelectionErrorMessage != nil)

                Button {
                    store.showPrintConfirmSheet = true
                } label: {
                    HStack(spacing: 6) {
                        if store.isSubmittingPrint {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: "printer.fill")
                        }
                        Text("Review & Print…")
                            .fontWeight(.semibold)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(store.printSource == nil || store.selectedPrinter == nil || store.isSubmittingPrint || store.printSelectionErrorMessage != nil)
            }
        }
    }

    // MARK: - Mandatory Explicit Print Confirmation Modal

    private var printConfirmationSheet: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "printer.filled.and.paper")
                    .font(.system(size: 28))
                    .foregroundStyle(Color.accentColor)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Confirm Print Job")
                        .font(.system(size: 17, weight: .bold))
                    Text("Verify settings before sending ink to \(store.selectedPrinter?.model ?? "Canon MX490").")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            GlassCard(padding: 12) {
                let pages = store.selectedPrintPages
                let total = max(1, store.printTotalPages)
                let copies = store.printSettings.clampedCopies
                let totalSheets = pages.count * copies
                let seqCompact = ResolvedPrintPages.formatCompact(pages, maxItems: 10)
                let sendOrder = store.selectedPrintOrderPages
                let orderCompact = ResolvedPrintPages.formatCompact(sendOrder, maxItems: 10)

                let pagesLabel: String = {
                    guard !pages.isEmpty else { return "—" }
                    let plural = pages.count == 1 ? "" : "s"
                    switch store.printSettings.pageSelectionMode {
                    case .all:
                        return "All (\(pages.count) page\(plural))"
                    case .odd:
                        return "Odd · \(pages.count) of \(total) (\(seqCompact))"
                    case .even:
                        return "Even · \(pages.count) of \(total) (\(seqCompact))"
                    case .custom:
                        return "Custom · \(pages.count) page\(plural) (\(seqCompact))"
                    }
                }()

                let orderLabel: String = {
                    if pages.count <= 1 { return "Single page" }
                    if store.printSettings.reversePageOrder {
                        return "Reverse (Face-Up: \(orderCompact))"
                    }
                    return "Standard (\(seqCompact))"
                }()

                VStack(alignment: .leading, spacing: 7) {
                    confirmRow("Document", store.printSource?.displayName ?? "—")
                    confirmRow("Printer", "\(store.selectedPrinter?.model ?? "—") (\(store.selectedPrinter?.preferredAddress ?? ""))")
                    confirmRow("Pages", pagesLabel, lineLimit: 2)
                    confirmRow("Paper", "\(store.printSettings.mediaSize.displayName)\(store.printSettings.effectiveBorderless ? " · Borderless" : "")")
                    confirmRow("Color & Quality", "\(store.printSettings.colorMode.displayName) · \(store.printSettings.quality.displayName) (600 DPI)")
                    confirmRow("Copies & Sheets", "\(copies) cop\(copies == 1 ? "y" : "ies") · \(totalSheets) sheet\(totalSheets == 1 ? "" : "s") total")
                    confirmRow("Print Order", orderLabel, lineLimit: 2)
                }
            }

            if !store.printSettings.colorMode.rendersGrayscale,
               let colorInk = store.telemetry.colorCartridge, colorInk.isLow {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(PixmaTheme.warnAmber)
                        .padding(.top, 1)
                    Text("Color cartridge (\(colorInk.modelPartNumber ?? "CL-246")) is at \(colorInk.levelPercent)%. Consider switching to Black & White before printing.")
                        .font(.system(size: 11.5))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(PixmaTheme.warnAmber.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
            }

            HStack(alignment: .center, spacing: 10) {
                Button("Cancel") {
                    store.showPrintConfirmSheet = false
                }
                .keyboardShortcut(.cancelAction)
                .fixedSize(horizontal: true, vertical: false)

                Spacer(minLength: 8)

                FlowLayout(horizontalSpacing: 8, verticalSpacing: 8, alignment: .trailing) {
                    if !store.printSettings.colorMode.rendersGrayscale,
                       store.telemetry.colorCartridge?.isLow == true {
                        Button("Switch to B&W & Print") {
                            store.printSettings.colorMode = .monochrome
                            Task { await store.executeConfirmedPrint() }
                        }
                        .buttonStyle(.bordered)
                        .disabled(store.printSelectionErrorMessage != nil)
                    }
                    Button("Confirm & Print") {
                        Task { await store.executeConfirmedPrint() }
                    }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(store.printSelectionErrorMessage != nil)
                }
            }
        }
        .padding(22)
        .frame(minWidth: 460, idealWidth: 500, maxWidth: 560)
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder
    private var pageSelectionFeedbackView: some View {
        if store.printSource == nil {
            Text("Open a document to select pages.")
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            switch store.resolvedPrintPagesResult {
            case .failure(let error):
                let isEmptyCustom = (error == .emptyCustomInput)
                HStack(alignment: .top, spacing: 5) {
                    Image(systemName: isEmptyCustom ? "info.circle.fill" : "exclamationmark.circle.fill")
                        .font(.system(size: 10.5))
                        .padding(.top, 1)
                    Text(error.localizedDescription)
                        .font(.system(size: 10.5, weight: isEmptyCustom ? .regular : .medium))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .foregroundStyle(isEmptyCustom ? Color.secondary : PixmaTheme.dangerRed)

            case .success(let resolved):
                let total = max(1, store.printTotalPages)
                let seq = ResolvedPrintPages.formatCompact(resolved.oneBasedPages, maxItems: 10)
                VStack(alignment: .leading, spacing: 2) {
                    if store.printSettings.pageSelectionMode == .all {
                        Text(total == 1 ? "1 page" : "\(resolved.count) pages")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                    } else {
                        Text("\(resolved.count) page\(resolved.count == 1 ? "" : "s") (of \(total)) · \(seq)")
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    if resolved.count > 1 && store.printSettings.reversePageOrder {
                        let sendOrder = ResolvedPrintPages.formatCompact(resolved.printOrderPages(reverse: true), maxItems: 10)
                        Text("Face-up send order: \(sendOrder)")
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(.tertiary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }

    private func confirmRow(_ label: String, _ value: String, lineLimit: Int = 1) -> some View {
        HStack(alignment: lineLimit > 1 ? .top : .center, spacing: 10) {
            Text(label)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: true, vertical: false)
            Spacer(minLength: 8)
            Text(value)
                .font(.system(size: 12, weight: .semibold))
                .multilineTextAlignment(.trailing)
                .lineLimit(lineLimit)
                .truncationMode(.middle)
        }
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
        store.ensurePrintPreviewResolution(forZoomScale: result.scale)
    }

    private static func aspectFitRect(imageSize: CGSize, in bounds: CGRect) -> CGRect {
        guard imageSize.width > 0, imageSize.height > 0, bounds.width > 0, bounds.height > 0 else {
            return bounds
        }
        let scale = min(bounds.width / imageSize.width, bounds.height / imageSize.height)
        let w = imageSize.width * scale
        let h = imageSize.height * scale
        return CGRect(x: bounds.midX - w / 2, y: bounds.midY - h / 2, width: w, height: h)
    }

    private func openFilePicker() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.pdf, .image, .plainText]
        if panel.runModal() == .OK, let url = panel.url {
            store.loadPrintDocument(url: url)
        }
    }
}
