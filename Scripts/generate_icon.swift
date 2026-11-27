#!/usr/bin/env swift
import AppKit
import CoreGraphics

// Programmatically generates a crisp macOS squircle AppIcon.iconset (16..1024 px) for PixmaBar.
let outDir = CommandLine.arguments.dropFirst().first ?? "dist/AppIcon.iconset"
let fm = FileManager.default
try? fm.removeItem(atPath: outDir)
try fm.createDirectory(atPath: outDir, withIntermediateDirectories: true)

func renderIcon(pixelSize: Int) -> Data {
    let s = CGFloat(pixelSize)
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    let ctx = CGContext(
        data: nil, width: pixelSize, height: pixelSize,
        bitsPerComponent: 8, bytesPerRow: pixelSize * 4,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!

    ctx.setShouldAntialias(true)
    ctx.setAllowsAntialiasing(true)

    // macOS Squircle background with deep slate gradient
    let inset = s * 0.08
    let bgRect = CGRect(x: inset, y: inset, width: s - inset * 2, height: s - inset * 2)
    let corner = s * 0.22
    let bgPath = CGPath(roundedRect: bgRect, cornerWidth: corner, cornerHeight: corner, transform: nil)

    ctx.saveGState()
    ctx.addPath(bgPath)
    ctx.clip()
    let bgGrad = CGGradient(
        colorsSpace: colorSpace,
        colors: [
            CGColor(red: 0.14, green: 0.15, blue: 0.19, alpha: 1),
            CGColor(red: 0.07, green: 0.08, blue: 0.11, alpha: 1),
        ] as CFArray,
        locations: [0, 1]
    )!
    ctx.drawLinearGradient(bgGrad, start: CGPoint(x: s / 2, y: s), end: CGPoint(x: s / 2, y: 0), options: [])

    // Subtle specular top rim
    ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.14))
    ctx.setLineWidth(max(1, s * 0.012))
    ctx.addPath(bgPath)
    ctx.strokePath()
    ctx.restoreGState()

    // Stylized minimalist printer silhouette
    ctx.setFillColor(CGColor(red: 0.94, green: 0.95, blue: 0.98, alpha: 0.95))
    let bodyRect = CGRect(x: s * 0.21, y: s * 0.38, width: s * 0.58, height: s * 0.28)
    ctx.addPath(CGPath(roundedRect: bodyRect, cornerWidth: s * 0.06, cornerHeight: s * 0.06, transform: nil))
    ctx.fillPath()

    // Top paper sheet
    let topSheet = CGRect(x: s * 0.31, y: s * 0.63, width: s * 0.38, height: s * 0.17)
    ctx.setFillColor(CGColor(red: 0.85, green: 0.87, blue: 0.92, alpha: 0.9))
    ctx.addPath(CGPath(roundedRect: topSheet, cornerWidth: s * 0.03, cornerHeight: s * 0.03, transform: nil))
    ctx.fillPath()

    // Output tray cutout & printed page
    ctx.setFillColor(CGColor(red: 0.12, green: 0.13, blue: 0.17, alpha: 1))
    ctx.fill(CGRect(x: s * 0.29, y: s * 0.38, width: s * 0.42, height: s * 0.08))

    ctx.setFillColor(CGColor(red: 0.98, green: 0.98, blue: 1.0, alpha: 0.96))
    let outSheet = CGRect(x: s * 0.32, y: s * 0.20, width: s * 0.36, height: s * 0.21)
    ctx.addPath(CGPath(roundedRect: outSheet, cornerWidth: s * 0.025, cornerHeight: s * 0.025, transform: nil))
    ctx.fillPath()

    // Signature CodexBar-style CMY + Black ink bars right across the emerging page!
    let barX = s * 0.37
    let barW = s * 0.26
    let cmyRect = CGRect(x: barX, y: s * 0.31, width: barW, height: s * 0.042)
    ctx.saveGState()
    ctx.addPath(CGPath(roundedRect: cmyRect, cornerWidth: s * 0.02, cornerHeight: s * 0.02, transform: nil))
    ctx.clip()
    let cmyGrad = CGGradient(
        colorsSpace: colorSpace,
        colors: [
            CGColor(red: 0.224, green: 0.824, blue: 0.906, alpha: 1),
            CGColor(red: 0.851, green: 0.271, blue: 0.867, alpha: 1),
            CGColor(red: 0.875, green: 0.827, blue: 0.114, alpha: 1),
        ] as CFArray,
        locations: [0, 0.5, 1]
    )!
    ctx.drawLinearGradient(cmyGrad, start: CGPoint(x: barX, y: 0), end: CGPoint(x: barX + barW, y: 0), options: [])
    ctx.restoreGState()

    let bkRect = CGRect(x: barX, y: s * 0.245, width: barW * 0.72, height: s * 0.042)
    ctx.setFillColor(CGColor(red: 0.15, green: 0.16, blue: 0.20, alpha: 1))
    ctx.addPath(CGPath(roundedRect: bkRect, cornerWidth: s * 0.02, cornerHeight: s * 0.02, transform: nil))
    ctx.fillPath()

    // Subtle status LED dot on printer body
    ctx.setFillColor(CGColor(red: 0.18, green: 0.82, blue: 0.48, alpha: 1))
    ctx.fillEllipse(in: CGRect(x: s * 0.67, y: s * 0.56, width: s * 0.05, height: s * 0.05))

    let img = ctx.makeImage()!
    let rep = NSBitmapImageRep(cgImage: img)
    return rep.representation(using: .png, properties: [:])!
}

let sizes: [(String, Int)] = [
    ("icon_16x16.png", 16),
    ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32),
    ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128),
    ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256),
    ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512),
    ("icon_512x512@2x.png", 1024),
]

for (filename, px) in sizes {
    let data = renderIcon(pixelSize: px)
    try data.write(to: URL(fileURLWithPath: "\(outDir)/\(filename)"))
}
print("Generated iconset at \(outDir)")
