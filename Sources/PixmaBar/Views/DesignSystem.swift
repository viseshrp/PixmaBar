import SwiftUI
import PixmaCore

/// CodexBar-inspired design tokens and reusable native macOS chrome.
public enum PixmaTheme {
    public static let cyan = Color(red: 0.224, green: 0.824, blue: 0.906)      // #39D2E7 (exact MX490 IPP color!)
    public static let magenta = Color(red: 0.851, green: 0.271, blue: 0.867)   // #D945DD
    public static let yellow = Color(red: 0.875, green: 0.827, blue: 0.114)    // #DFD31D
    public static let canonRed = Color(red: 0.80, green: 0.08, blue: 0.12)
    public static let okGreen = Color(red: 0.16, green: 0.72, blue: 0.42)
    public static let warnAmber = Color(red: 0.95, green: 0.62, blue: 0.12)
    public static let dangerRed = Color(red: 0.90, green: 0.26, blue: 0.26)

    public static let triColorGradient = LinearGradient(
        colors: [cyan, magenta, yellow],
        startPoint: .leading,
        endPoint: .trailing
    )

    public static let blackInkGradient = LinearGradient(
        colors: [Color(white: 0.20), Color(white: 0.42)],
        startPoint: .leading,
        endPoint: .trailing
    )
}

public struct GlassCard<Content: View>: View {
    private let padding: CGFloat
    private let fullWidth: Bool
    private let content: Content

    public init(padding: CGFloat = 14, fullWidth: Bool = true, @ViewBuilder content: () -> Content) {
        self.padding = padding
        self.fullWidth = fullWidth
        self.content = content()
    }

    public var body: some View {
        content
            .frame(maxWidth: fullWidth ? .infinity : nil, alignment: .leading)
            .padding(padding)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(.regularMaterial)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.75)
            )
    }
}

public struct StatusPill: View {
    public let title: String
    public let color: Color
    public var pulsing: Bool = false
    public var interactive: Bool = false
    @State private var isHovered: Bool = false

    public init(title: String, color: Color, pulsing: Bool = false, interactive: Bool = false) {
        self.title = title
        self.color = color
        self.pulsing = pulsing
        self.interactive = interactive
    }

    public var body: some View {
        HStack(spacing: 5) {
            Circle()
                .fill(color)
                .frame(width: 6.5, height: 6.5)
                .shadow(color: color.opacity(0.6), radius: pulsing ? 3 : 0)
            Text(title)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(color)
                .lineLimit(1)
            if interactive {
                Image(systemName: "chevron.down")
                    .font(.system(size: 8.5, weight: .bold))
                    .foregroundStyle(color.opacity(0.8))
            }
        }
        .fixedSize(horizontal: true, vertical: false)
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(
            Capsule(style: .continuous)
                .fill(color.opacity(isHovered && interactive ? 0.22 : 0.13))
        )
        .overlay(
            Capsule(style: .continuous)
                .strokeBorder(color.opacity(isHovered && interactive ? 0.45 : 0.24), lineWidth: 0.7)
        )
        .onHover { hovering in
            guard interactive else { return }
            if hovering != isHovered {
                isHovered = hovering
                if hovering { NSCursor.pointingHand.push() } else { NSCursor.pop() }
            }
        }
        .onDisappear {
            if isHovered {
                isHovered = false
                NSCursor.pop()
            }
        }
    }
}

/// CodexBar-inspired ink meter row with physical Canon cartridge model badge,
/// tabular percentage readout, 15% low-ink notch marker, and health pill.
public struct CartridgeMeterRow: View {
    public let cartridge: InkCartridge
    public var compact: Bool = false

    public var body: some View {
        VStack(alignment: .leading, spacing: compact ? 5 : 7) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                // Color swatch dot(s)
                if cartridge.isColor {
                    HStack(spacing: -2.5) {
                        Circle().fill(PixmaTheme.cyan).frame(width: 8, height: 8)
                        Circle().fill(PixmaTheme.magenta).frame(width: 8, height: 8)
                        Circle().fill(PixmaTheme.yellow).frame(width: 8, height: 8)
                    }
                    .fixedSize()
                } else {
                    Circle()
                        .fill(Color.primary.opacity(0.85))
                        .frame(width: 8, height: 8)
                }

                Text(cartridge.name)
                    .font(.system(size: compact ? 12.5 : 13.5, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.tail)

                if let model = cartridge.modelPartNumber, !model.isEmpty {
                    Text(model)
                        .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background(
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .fill(Color.primary.opacity(0.06))
                        )
                }

                Spacer(minLength: 4)

                if cartridge.isLow {
                    let badgeColor = cartridge.isCriticallyLow ? PixmaTheme.dangerRed : PixmaTheme.warnAmber
                    Text(cartridge.effectiveHealth.displayLabel)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(badgeColor)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, 5.5)
                        .padding(.vertical, 1.5)
                        .background(
                            Capsule().fill(badgeColor.opacity(0.14))
                        )
                }

                Text("\(cartridge.levelPercent)%")
                    .font(.system(size: compact ? 12.5 : 14, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .layoutPriority(1)
                    .foregroundStyle(cartridge.isLow ? (cartridge.isCriticallyLow ? PixmaTheme.dangerRed : PixmaTheme.warnAmber) : .primary)
            }

            // Progress Track with 15% low-threshold tick (CodexBar signature gauge)
            GeometryReader { geo in
                let trackWidth = max(0, geo.size.width)
                let fraction = CGFloat(max(0, min(100, cartridge.levelPercent))) / 100.0
                let lowFraction = CGFloat(max(0, min(100, cartridge.lowThreshold))) / 100.0
                let fillWidth = min(trackWidth, max(fraction > 0 ? 5 : 0, trackWidth * fraction))
                let notchOffset = min(max(0, trackWidth - 1), trackWidth * lowFraction)

                ZStack(alignment: .leading) {
                    Capsule(style: .continuous)
                        .fill(Color.primary.opacity(0.09))

                    if fillWidth > 0 {
                        let fillStyle: AnyShapeStyle = cartridge.isColor
                            ? AnyShapeStyle(PixmaTheme.triColorGradient)
                            : (cartridge.isLow ? AnyShapeStyle(PixmaTheme.warnAmber) : AnyShapeStyle(PixmaTheme.blackInkGradient))
                        Capsule(style: .continuous)
                            .fill(fillStyle)
                            .frame(width: fillWidth)
                    } else {
                        // Subtle empty-state warning pulse outline
                        Capsule(style: .continuous)
                            .strokeBorder(PixmaTheme.dangerRed.opacity(0.45), lineWidth: 1)
                    }

                    // 15% low-ink notch indicator
                    Rectangle()
                        .fill(Color.primary.opacity(0.28))
                        .frame(width: 1, height: geo.size.height + 2)
                        .offset(x: notchOffset)
                }
            }
            .frame(height: compact ? 7 : 9)

            if !compact && !cartridge.isColor && cartridge.isLow && cartridge.levelPercent > 0 && cartridge.levelPercent <= 10 {
                Text("Canon estimates ink in 10% steps — cartridge may run dry before reaching 0%.")
                    .font(.system(size: 10.5))
                    .foregroundStyle(PixmaTheme.warnAmber)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

// MARK: - Responsive Layout Primitives

/// Native SwiftUI wrapping flow layout for metadata chips, action button rows, and badge groups.
/// Guarantees zero horizontal overflow at any window or popover width.
public struct FlowLayout: Layout {
    public var horizontalSpacing: CGFloat
    public var verticalSpacing: CGFloat
    public var alignment: HorizontalAlignment

    public init(
        horizontalSpacing: CGFloat = 8,
        verticalSpacing: CGFloat = 8,
        alignment: HorizontalAlignment = .leading
    ) {
        self.horizontalSpacing = horizontalSpacing
        self.verticalSpacing = verticalSpacing
        self.alignment = alignment
    }

    private struct Row {
        var items: [(index: Int, size: CGSize)] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func computeRows(maxWidth: CGFloat, subviews: Subviews) -> [Row] {
        var rows: [Row] = []
        var current = Row()

        for (idx, subview) in subviews.enumerated() {
            var measured = subview.sizeThatFits(.unspecified)
            if maxWidth.isFinite && measured.width > maxWidth {
                measured = subview.sizeThatFits(ProposedViewSize(width: maxWidth, height: nil))
                measured.width = min(measured.width, maxWidth)
            }

            let candidateWidth = current.items.isEmpty
                ? measured.width
                : current.width + horizontalSpacing + measured.width

            if !current.items.isEmpty && maxWidth.isFinite && candidateWidth > maxWidth {
                rows.append(current)
                current = Row(items: [(idx, measured)], width: measured.width, height: measured.height)
            } else {
                current.items.append((idx, measured))
                current.width = candidateWidth
                current.height = max(current.height, measured.height)
            }
        }
        if !current.items.isEmpty {
            rows.append(current)
        }
        return rows
    }

    public func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        let rows = computeRows(maxWidth: maxWidth, subviews: subviews)
        guard !rows.isEmpty else { return .zero }

        let totalHeight = rows.reduce(CGFloat(0)) { $0 + $1.height }
            + CGFloat(max(0, rows.count - 1)) * verticalSpacing
        let maxRowWidth = rows.map(\.width).max() ?? 0
        let finalWidth = maxWidth.isFinite ? maxWidth : maxRowWidth
        return CGSize(width: finalWidth, height: totalHeight)
    }

    public func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let rows = computeRows(maxWidth: bounds.width, subviews: subviews)
        var y = bounds.minY

        for row in rows {
            var x: CGFloat
            switch alignment {
            case .trailing:
                x = bounds.maxX - row.width
            case .center:
                x = bounds.minX + (bounds.width - row.width) / 2.0
            default:
                x = bounds.minX
            }

            for item in row.items {
                let itemY = y + (row.height - item.size.height) / 2.0
                subviews[item.index].place(
                    at: CGPoint(x: x, y: itemY),
                    anchor: .topLeading,
                    proposal: ProposedViewSize(width: item.size.width, height: item.size.height)
                )
                x += item.size.width + horizontalSpacing
            }
            y += row.height + verticalSpacing
        }
    }
}

/// Single-pass SwiftUI `Layout` that arranges cards in 2 equal-width columns when width >= `minTwoColumnWidth`
/// and seamlessly collapses into a single full-width column below `minTwoColumnWidth`.
/// Works cleanly inside `ScrollView` and `ScrollViewReader` with zero GeometryReader height glitches.
public struct AdaptiveTwoColumnLayout: Layout {
    public var minTwoColumnWidth: CGFloat
    public var horizontalSpacing: CGFloat
    public var verticalSpacing: CGFloat

    public init(
        minTwoColumnWidth: CGFloat = 680,
        horizontalSpacing: CGFloat = 16,
        verticalSpacing: CGFloat = 16
    ) {
        self.minTwoColumnWidth = minTwoColumnWidth
        self.horizontalSpacing = horizontalSpacing
        self.verticalSpacing = verticalSpacing
    }

    public func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard !subviews.isEmpty else { return .zero }
        let width = max(1, proposal.width ?? minTwoColumnWidth)

        if width >= minTwoColumnWidth && subviews.count >= 2 {
            let colWidth = max(1, (width - horizontalSpacing) / 2.0)
            var totalHeight: CGFloat = 0
            var i = 0
            while i < subviews.count {
                if i > 0 { totalHeight += verticalSpacing }
                if i + 1 < subviews.count {
                    let h1 = subviews[i].sizeThatFits(ProposedViewSize(width: colWidth, height: nil)).height
                    let h2 = subviews[i + 1].sizeThatFits(ProposedViewSize(width: colWidth, height: nil)).height
                    totalHeight += max(h1, h2)
                    i += 2
                } else {
                    totalHeight += subviews[i].sizeThatFits(ProposedViewSize(width: width, height: nil)).height
                    i += 1
                }
            }
            return CGSize(width: width, height: totalHeight)
        } else {
            var totalHeight: CGFloat = 0
            for (idx, subview) in subviews.enumerated() {
                if idx > 0 { totalHeight += verticalSpacing }
                totalHeight += subview.sizeThatFits(ProposedViewSize(width: width, height: nil)).height
            }
            return CGSize(width: width, height: totalHeight)
        }
    }

    public func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard !subviews.isEmpty else { return }
        let width = max(1, bounds.width)
        var y = bounds.minY

        if width >= minTwoColumnWidth && subviews.count >= 2 {
            let colWidth = max(1, (width - horizontalSpacing) / 2.0)
            var i = 0
            while i < subviews.count {
                if i > 0 { y += verticalSpacing }
                if i + 1 < subviews.count {
                    let s1 = subviews[i].sizeThatFits(ProposedViewSize(width: colWidth, height: nil))
                    let s2 = subviews[i + 1].sizeThatFits(ProposedViewSize(width: colWidth, height: nil))
                    let rowHeight = max(s1.height, s2.height)
                    subviews[i].place(
                        at: CGPoint(x: bounds.minX, y: y),
                        anchor: .topLeading,
                        proposal: ProposedViewSize(width: colWidth, height: s1.height)
                    )
                    subviews[i + 1].place(
                        at: CGPoint(x: bounds.minX + colWidth + horizontalSpacing, y: y),
                        anchor: .topLeading,
                        proposal: ProposedViewSize(width: colWidth, height: s2.height)
                    )
                    y += rowHeight
                    i += 2
                } else {
                    let s = subviews[i].sizeThatFits(ProposedViewSize(width: width, height: nil))
                    subviews[i].place(
                        at: CGPoint(x: bounds.minX, y: y),
                        anchor: .topLeading,
                        proposal: ProposedViewSize(width: width, height: s.height)
                    )
                    y += s.height
                    i += 1
                }
            }
        } else {
            for (idx, subview) in subviews.enumerated() {
                if idx > 0 { y += verticalSpacing }
                let s = subview.sizeThatFits(ProposedViewSize(width: width, height: nil))
                subview.place(
                    at: CGPoint(x: bounds.minX, y: y),
                    anchor: .topLeading,
                    proposal: ProposedViewSize(width: width, height: s.height)
                )
                y += s.height
            }
        }
    }
}

/// Single-pass wrapping header layout: puts leading (title) and trailing (controls) side-by-side
/// on one row when they fit horizontally, and stacks them vertically without duplicating subviews
/// (avoiding `ViewThatFits` double-instantiation and AppKit segmented-control layout loops on macOS 26).
public struct HeaderWrapLayout: Layout {
    public var horizontalSpacing: CGFloat
    public var verticalSpacing: CGFloat

    public init(horizontalSpacing: CGFloat = 12, verticalSpacing: CGFloat = 10) {
        self.horizontalSpacing = horizontalSpacing
        self.verticalSpacing = verticalSpacing
    }

    public func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard !subviews.isEmpty else { return .zero }
        let maxWidth = proposal.width ?? .infinity
        if subviews.count == 1 {
            let s = subviews[0].sizeThatFits(ProposedViewSize(width: maxWidth.isFinite ? maxWidth : nil, height: nil))
            return CGSize(width: maxWidth.isFinite ? maxWidth : s.width, height: s.height)
        }

        let leadingNatural = subviews[0].sizeThatFits(.unspecified)
        let trailingNatural = subviews[1].sizeThatFits(.unspecified)

        if !maxWidth.isFinite || leadingNatural.width + horizontalSpacing + trailingNatural.width <= maxWidth {
            let height = max(leadingNatural.height, trailingNatural.height)
            let width = maxWidth.isFinite ? maxWidth : (leadingNatural.width + horizontalSpacing + trailingNatural.width)
            return CGSize(width: width, height: height)
        } else {
            let leadingFit = subviews[0].sizeThatFits(ProposedViewSize(width: maxWidth, height: nil))
            let trailingFit = subviews[1].sizeThatFits(ProposedViewSize(width: maxWidth, height: nil))
            return CGSize(width: maxWidth, height: leadingFit.height + verticalSpacing + trailingFit.height)
        }
    }

    public func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard !subviews.isEmpty else { return }
        if subviews.count == 1 {
            subviews[0].place(
                at: CGPoint(x: bounds.minX, y: bounds.minY),
                anchor: .topLeading,
                proposal: ProposedViewSize(width: bounds.width, height: bounds.height)
            )
            return
        }

        let leadingNatural = subviews[0].sizeThatFits(.unspecified)
        let trailingNatural = subviews[1].sizeThatFits(.unspecified)

        if leadingNatural.width + horizontalSpacing + trailingNatural.width <= bounds.width {
            let rowH = max(leadingNatural.height, trailingNatural.height)
            let leadY = bounds.minY + (rowH - leadingNatural.height) / 2.0
            let trailY = bounds.minY + (rowH - trailingNatural.height) / 2.0
            subviews[0].place(
                at: CGPoint(x: bounds.minX, y: leadY),
                anchor: .topLeading,
                proposal: ProposedViewSize(width: leadingNatural.width, height: leadingNatural.height)
            )
            subviews[1].place(
                at: CGPoint(x: bounds.maxX - trailingNatural.width, y: trailY),
                anchor: .topLeading,
                proposal: ProposedViewSize(width: trailingNatural.width, height: trailingNatural.height)
            )
        } else {
            let leadingFit = subviews[0].sizeThatFits(ProposedViewSize(width: bounds.width, height: nil))
            let trailingFit = subviews[1].sizeThatFits(ProposedViewSize(width: bounds.width, height: nil))
            subviews[0].place(
                at: CGPoint(x: bounds.minX, y: bounds.minY),
                anchor: .topLeading,
                proposal: ProposedViewSize(width: bounds.width, height: leadingFit.height)
            )
            subviews[1].place(
                at: CGPoint(x: bounds.minX, y: bounds.minY + leadingFit.height + verticalSpacing),
                anchor: .topLeading,
                proposal: ProposedViewSize(width: bounds.width, height: trailingFit.height)
            )
        }
    }
}

/// Pure-SwiftUI segmented control safe to place inside `FlowLayout` and responsive wrapping headers.
/// Eliminates AppKit `NSSegmentedControl` / `SystemSegmentedControl._overrideSizeThatFits` recursive
/// ViewGraph invalidation loops observed on macOS 26.
public struct CompactSegmentedControl<Option: Identifiable & Hashable>: View {
    public let options: [Option]
    @Binding public var selection: Option
    public let title: (Option) -> String

    public init(
        options: [Option],
        selection: Binding<Option>,
        title: @escaping (Option) -> String
    ) {
        self.options = options
        self._selection = selection
        self.title = title
    }

    public var body: some View {
        HStack(spacing: 2) {
            ForEach(options) { option in
                let isSelected = (option == selection)
                Button {
                    if selection != option {
                        selection = option
                    }
                } label: {
                    Text(title(option))
                        .font(.system(size: 11.5, weight: isSelected ? .semibold : .medium))
                        .foregroundStyle(isSelected ? .primary : .secondary)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background {
                            if isSelected {
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(Color(nsColor: .controlBackgroundColor))
                                    .shadow(color: Color.black.opacity(0.08), radius: 1, y: 0.5)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .padding(2)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.primary.opacity(0.06))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
        )
        .fixedSize(horizontal: true, vertical: true)
    }
}

/// Stacked label + full-width macOS control so `Picker` pop-up buttons and segmented controls
/// never push card widths past narrow sidebars or split panes.
public struct LabeledControl<Content: View>: View {
    public let label: String
    private let content: Content

    public init(_ label: String, @ViewBuilder content: () -> Content) {
        self.label = label
        self.content = content()
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            content
                .labelsHidden()
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Intrinsic-height-hugging scroll container for `NSPopover` views: expands naturally up to `maxHeight`
/// with zero wasted whitespace when compact, and scrolls smoothly once content exceeds `maxHeight`.
public struct PopoverScrollContainer<Content: View>: View {
    public let maxHeight: CGFloat
    private let content: Content
    @State private var measuredHeight: CGFloat = 0

    public init(maxHeight: CGFloat, @ViewBuilder content: () -> Content) {
        self.maxHeight = maxHeight
        self.content = content()
    }

    public var body: some View {
        let clampedHeight = measuredHeight > 0 ? min(ceil(measuredHeight), maxHeight) : nil
        ScrollView(.vertical, showsIndicators: true) {
            content
                .frame(maxWidth: .infinity, alignment: .leading)
                .onGeometryChange(for: CGFloat.self) { proxy in
                    proxy.size.height
                } action: { newHeight in
                    if newHeight > 0 && abs(newHeight - measuredHeight) > 0.5 {
                        measuredHeight = newHeight
                    }
                }
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(height: clampedHeight)
        .frame(maxHeight: maxHeight)
    }
}

/// Bounded monospace viewer for raw XML / JSON protocol dumps so long lines never widen parent cards.
public struct CodeScrollBlock: View {
    public let text: String
    public var fontSize: CGFloat = 10.5
    public var maxHeight: CGFloat = 260
    @State private var contentHeight: CGFloat = 0

    public init(_ text: String, fontSize: CGFloat = 10.5, maxHeight: CGFloat = 260) {
        self.text = text
        self.fontSize = fontSize
        self.maxHeight = maxHeight
    }

    public var body: some View {
        let clamped = contentHeight > 0 ? min(max(60, ceil(contentHeight) + 16), maxHeight) : min(180, maxHeight)
        ScrollView([.horizontal, .vertical], showsIndicators: true) {
            Text(text)
                .font(.system(size: fontSize, design: .monospaced))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(8)
                .onGeometryChange(for: CGFloat.self) { proxy in
                    proxy.size.height
                } action: { newHeight in
                    if newHeight > 0 && abs(newHeight - contentHeight) > 0.5 {
                        contentHeight = newHeight
                    }
                }
        }
        .frame(maxWidth: .infinity)
        .frame(height: clamped)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.6)
        )
    }
}

public func formatRelativeAge(seconds: Int?) -> String {
    guard let s = seconds else { return "" }
    if s < 60 { return "Just now" }
    if s < 3600 { return "\(s / 60)m ago" }
    if s < 86400 { return "\(s / 3600)h ago" }
    return "\(s / 86400)d ago"
}

/// Shared native AppKit scroll-wheel, trackpad pinch, and keyboard shortcut monitor
/// for interactive Zoom/Pan canvases (Scan Studio & Print Studio).
struct CanvasZoomEventMonitor: NSViewRepresentable {
    var isActive: Bool
    var onScrollZoom: (CGFloat, CGPoint) -> Void
    var onZoomIn: () -> Void
    var onZoomOut: () -> Void
    var onZoomReset: () -> Void
    var onSaveAs: (() -> Void)? = nil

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
        var parent: CanvasZoomEventMonitor
        private weak var hostView: NSView?
        private nonisolated(unsafe) var monitorToken: Any?

        init(parent: CanvasZoomEventMonitor) {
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

                if isCommandOnly && (chars == "s" || chars == "S"), let onSaveAs = parent.onSaveAs {
                    onSaveAs()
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
