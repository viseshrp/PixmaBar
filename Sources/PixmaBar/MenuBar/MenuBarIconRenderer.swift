import AppKit
import CoreGraphics
import PixmaCore

/// Programmatic Retina-crisp macOS menu bar icon renderer inspired by `steipete/CodexBar/IconRenderer.swift`.
/// Draws a clean printer glyph alongside either two stacked real-time ink level micro-bars (Color + Black)
/// or a single crisp Black bar when Black & White Only Mode is active, plus an optional attention dot.
public enum MenuBarIconRenderer {
    public static func render(
        telemetry: PrinterTelemetry,
        style: MenuBarDisplayStyle,
        bwOnly: Bool = false,
        hasAttentionWarning: Bool? = nil
    ) -> NSImage {
        let isOffline = telemetry.operationalState == .offline
        let isStopped = telemetry.operationalState == .stopped || (telemetry.bjnpStatus?.activeSupportCode != nil && telemetry.operationalState != .idle)
        let isPrinting = !isStopped && (telemetry.operationalState == .processing || !telemetry.activeJobs.isEmpty)
        let colorLevel = telemetry.colorCartridge?.levelPercent ?? 0
        let blackCart = telemetry.blackCartridge
        let blackLevel = blackCart?.levelPercent ?? 0
        let isBlackLow = blackCart?.isLow ?? (blackLevel <= 15)
        let hasLowWarning = (hasAttentionWarning ?? telemetry.hasAttentionWarning) && !isOffline

        if style == .iconOnly {
            let symbol = NSImage(systemSymbolName: isPrinting ? "printer.dotmatrix.filled.and.paper" : "printer.fill", accessibilityDescription: "PixmaBar")
                ?? NSImage(size: NSSize(width: 18, height: 18))
            symbol.isTemplate = true
            return symbol
        }

        let width: CGFloat = 34
        let height: CGFloat = 18

        let image = NSImage(size: NSSize(width: width, height: height), flipped: false) { rect in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            ctx.setShouldAntialias(true)

            let inkForeground = NSColor.labelColor.withAlphaComponent(isOffline ? 0.35 : 0.92)
            let trackColor = NSColor.labelColor.withAlphaComponent(0.18)

            // 1. Left: Minimal crisp printer glyph (13×12 centered vertically)
            let px: CGFloat = 1.5
            let py: CGFloat = 3.0
            inkForeground.setFill()
            inkForeground.setStroke()

            // Top paper tray
            let topPaper = NSBezierPath(roundedRect: NSRect(x: px + 2.5, y: py + 8.5, width: 8, height: 3.5), xRadius: 1, yRadius: 1)
            topPaper.fill()

            // Printer body
            let body = NSBezierPath(roundedRect: NSRect(x: px, y: py + 2.5, width: 13, height: 6.5), xRadius: 1.8, yRadius: 1.8)
            body.fill()

            // Output paper slot cutout (white/clear slit)
            ctx.saveGState()
            ctx.setBlendMode(.clear)
            let slit = CGRect(x: px + 2.5, y: py + 2.5, width: 8, height: 2.2)
            ctx.fill(slit)
            ctx.restoreGState()

            // Bottom emerging sheet outline
            let outPaper = NSBezierPath(roundedRect: NSRect(x: px + 2.8, y: py, width: 7.4, height: 3.4), xRadius: 0.7, yRadius: 0.7)
            outPaper.lineWidth = 1.0
            outPaper.stroke()

            // 2. Right: CodexBar-style micro usage bar(s)
            let barX: CGFloat = 17.5
            let barW: CGFloat = 14.5

            if bwOnly {
                // Single crisp centered Black (PG-245) ink bar in B&W Only Mode
                let barH: CGFloat = 5.4
                let singleBarRect = NSRect(x: barX, y: (height - barH) / 2.0, width: barW, height: barH)
                trackColor.setFill()
                NSBezierPath(roundedRect: singleBarRect, xRadius: 2.5, yRadius: 2.5).fill()

                if !isOffline && blackLevel > 0 {
                    let fillW = max(1.8, barW * CGFloat(blackLevel) / 100.0)
                    let fillRect = CGRect(x: barX, y: (height - barH) / 2.0, width: fillW, height: barH)
                    (isBlackLow ? NSColor.systemOrange : inkForeground).setFill()
                    NSBezierPath(roundedRect: fillRect, xRadius: 2.5, yRadius: 2.5).fill()
                } else if !isOffline && blackLevel == 0 {
                    NSColor.systemRed.withAlphaComponent(0.85).setStroke()
                    let outline = NSBezierPath(roundedRect: singleBarRect.insetBy(dx: 0.4, dy: 0.4), xRadius: 2.2, yRadius: 2.2)
                    outline.lineWidth = 0.9
                    outline.stroke()
                }
            } else {
                let barH: CGFloat = 4.2

                // Top bar: Color (CL-246)
                let topBarRect = NSRect(x: barX, y: 10.6, width: barW, height: barH)
                trackColor.setFill()
                NSBezierPath(roundedRect: topBarRect, xRadius: 2.0, yRadius: 2.0).fill()

                if !isOffline && colorLevel > 0 {
                    let fillW = max(3.0, barW * CGFloat(colorLevel) / 100.0)
                    let fillRect = CGRect(x: barX, y: 10.6, width: fillW, height: barH)
                    ctx.saveGState()
                    let clip = CGPath(roundedRect: fillRect, cornerWidth: 2.0, cornerHeight: 2.0, transform: nil)
                    ctx.addPath(clip)
                    ctx.clip()
                    let colors = [
                        NSColor(calibratedRed: 0.224, green: 0.824, blue: 0.906, alpha: 1).cgColor,
                        NSColor(calibratedRed: 0.851, green: 0.271, blue: 0.867, alpha: 1).cgColor,
                        NSColor(calibratedRed: 0.875, green: 0.827, blue: 0.114, alpha: 1).cgColor,
                    ] as CFArray
                    if let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 0.5, 1]) {
                        ctx.drawLinearGradient(grad, start: CGPoint(x: barX, y: 12.7), end: CGPoint(x: barX + barW, y: 12.7), options: [])
                    }
                    ctx.restoreGState()
                } else if !isOffline && colorLevel == 0 {
                    // Thin crimson border indicates empty color cartridge at a glance
                    NSColor.systemRed.withAlphaComponent(0.75).setStroke()
                    let outline = NSBezierPath(roundedRect: topBarRect.insetBy(dx: 0.4, dy: 0.4), xRadius: 1.8, yRadius: 1.8)
                    outline.lineWidth = 0.8
                    outline.stroke()
                }

                // Bottom bar: Black (PG-245)
                let botBarRect = NSRect(x: barX, y: 3.4, width: barW, height: barH)
                trackColor.setFill()
                NSBezierPath(roundedRect: botBarRect, xRadius: 2.0, yRadius: 2.0).fill()

                if !isOffline && blackLevel > 0 {
                    let fillW = max(1.8, barW * CGFloat(blackLevel) / 100.0)
                    let fillRect = CGRect(x: barX, y: 3.4, width: fillW, height: barH)
                    (isBlackLow ? NSColor.systemOrange : inkForeground).setFill()
                    NSBezierPath(roundedRect: fillRect, xRadius: 2.0, yRadius: 2.0).fill()
                } else if !isOffline && blackLevel == 0 {
                    NSColor.systemRed.withAlphaComponent(0.85).setStroke()
                    let outline = NSBezierPath(roundedRect: botBarRect.insetBy(dx: 0.4, dy: 0.4), xRadius: 1.8, yRadius: 1.8)
                    outline.lineWidth = 0.9
                    outline.stroke()
                }
            }

            // 3. Optional subtle badge dot (red if stopped/error, green if printing, amber if attention)
            if isStopped && !isOffline {
                NSColor.systemRed.setFill()
                NSBezierPath(ovalIn: NSRect(x: 11.5, y: 12.5, width: 4.5, height: 4.5)).fill()
            } else if isPrinting {
                NSColor.systemGreen.setFill()
                NSBezierPath(ovalIn: NSRect(x: 11.5, y: 12.5, width: 4.5, height: 4.5)).fill()
            } else if hasLowWarning {
                NSColor.systemOrange.setFill()
                NSBezierPath(ovalIn: NSRect(x: 11.5, y: 12.5, width: 4.0, height: 4.0)).fill()
            }

            return true
        }

        image.isTemplate = false
        return image
    }

    public static func statusTitle(telemetry: PrinterTelemetry, style: MenuBarDisplayStyle) -> String {
        guard style == .barsAndPercent else { return "" }
        guard telemetry.operationalState != .offline else { return " Off" }
        if let bk = telemetry.blackCartridge {
            return " \(bk.levelPercent)%"
        }
        return ""
    }
}
