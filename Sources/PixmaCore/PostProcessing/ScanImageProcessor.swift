import Foundation
import CoreImage
import CoreGraphics
import ImageIO
import PDFKit
import AppKit
import UniformTypeIdentifiers

public enum ScanExportFormat: String, CaseIterable, Identifiable, Sendable {
    case pdf = "PDF Document"
    case jpeg = "JPEG Image"
    case png = "PNG Image"
    case tiff = "TIFF Image"

    public var id: String { rawValue }
    public var fileExtension: String {
        switch self {
        case .pdf: return "pdf"
        case .jpeg: return "jpg"
        case .png: return "png"
        case .tiff: return "tiff"
        }
    }
}

/// CoreImage + PDFKit post-processing pipeline for WSD-scanned EXIF/JPEG pages.
/// Since Canon MX490 WSD Scan hardware outputs fixed RGB24 EXIF/JPEG, this processor
/// performs high-quality Grayscale, Document B&W, exposure/contrast, rotation, and multi-page PDF assembly locally.
public enum ScanImageProcessor {
    // CIContext is documented by Apple as thread-safe; mark nonisolated(unsafe) for macOS 15 SDK compatibility under Swift 6.
    private nonisolated(unsafe) static let ciContext = CIContext(options: [.useSoftwareRenderer: false])

    public static func renderProcessedCGImage(for page: ScannedPage) -> CGImage? {
        guard var ciImage = CIImage(data: page.rawJPEGData) else { return nil }

        // 1. Rotation (90, 180, 270 degrees clockwise)
        let normalizedRot = ((page.rotationDegrees % 360) + 360) % 360
        switch normalizedRot {
        case 90:
            ciImage = ciImage.oriented(.right)
        case 180:
            ciImage = ciImage.oriented(.down)
        case 270:
            ciImage = ciImage.oriented(.left)
        default:
            break
        }

        // 2. Color mode (Color / Grayscale / Document B&W)
        switch page.postColorMode {
        case .color:
            break
        case .grayscale:
            if let f = CIFilter(name: "CIPhotoEffectMono") {
                f.setValue(ciImage, forKey: kCIInputImageKey)
                if let out = f.outputImage { ciImage = out }
            }
        case .documentBW:
            // Convert to mono + boost contrast + lift paper whites cleanly for crisp OCR/text docs
            if let f = CIFilter(name: "CIColorControls") {
                f.setValue(ciImage, forKey: kCIInputImageKey)
                f.setValue(0.0, forKey: kCIInputSaturationKey)
                f.setValue(1.55, forKey: kCIInputContrastKey)
                f.setValue(0.08, forKey: kCIInputBrightnessKey)
                if let out = f.outputImage { ciImage = out }
            }
        }

        // 3. User Brightness / Contrast adjustments
        if abs(page.brightness) > 0.001 || abs(page.contrast - 1.0) > 0.001 {
            if let f = CIFilter(name: "CIColorControls") {
                f.setValue(ciImage, forKey: kCIInputImageKey)
                f.setValue(page.brightness, forKey: kCIInputBrightnessKey)
                f.setValue(page.contrast, forKey: kCIInputContrastKey)
                if let out = f.outputImage { ciImage = out }
            }
        }

        return ciContext.createCGImage(ciImage, from: ciImage.extent)
    }

    public static func exportPages(
        _ pages: [ScannedPage],
        format: ScanExportFormat,
        to destinationURL: URL
    ) throws {
        guard !pages.isEmpty else { return }

        switch format {
        case .pdf:
            let pdfDoc = PDFDocument()
            for (idx, page) in pages.enumerated() {
                guard let cg = renderProcessedCGImage(for: page) else { continue }
                let widthPt = CGFloat(cg.width) / CGFloat(max(72, page.dpi)) * 72.0
                let heightPt = CGFloat(cg.height) / CGFloat(max(72, page.dpi)) * 72.0
                let nsImg = NSImage(cgImage: cg, size: NSSize(width: widthPt, height: heightPt))
                if let pdfPage = PDFPage(image: nsImg) {
                    pdfDoc.insert(pdfPage, at: idx)
                }
            }
            guard pdfDoc.write(to: destinationURL) else {
                throw RasterizerError.failedToLoadDocument("Could not write PDF to \(destinationURL.path)")
            }

        case .jpeg, .png, .tiff:
            let utType: UTType = switch format {
            case .jpeg: .jpeg
            case .png: .png
            case .tiff: .tiff
            case .pdf: .pdf
            }
            if pages.count == 1 {
                guard let cg = renderProcessedCGImage(for: pages[0]) else { return }
                try writeSingleImage(cg, dpi: pages[0].dpi, type: utType, to: destinationURL)
            } else {
                // Multi-page image export: write numbered siblings next to chosen base path
                let base = destinationURL.deletingPathExtension().lastPathComponent
                let dir = destinationURL.deletingLastPathComponent()
                let ext = format.fileExtension
                for (i, page) in pages.enumerated() {
                    guard let cg = renderProcessedCGImage(for: page) else { continue }
                    let target = dir.appendingPathComponent("\(base)-\(i + 1).\(ext)")
                    try writeSingleImage(cg, dpi: page.dpi, type: utType, to: target)
                }
            }
        }
    }

    private static func writeSingleImage(_ cg: CGImage, dpi: Int, type: UTType, to url: URL) throws {
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil) else {
            throw RasterizerError.failedToLoadDocument("Could not open \(url.lastPathComponent) for writing")
        }
        var props: [CFString: Any] = [
            kCGImagePropertyDPIWidth: dpi,
            kCGImagePropertyDPIHeight: dpi,
        ]
        if type == .jpeg {
            props[kCGImageDestinationLossyCompressionQuality] = 0.92
        }
        CGImageDestinationAddImage(dest, cg, props as CFDictionary)
        guard CGImageDestinationFinalize(dest) else {
            throw RasterizerError.failedToLoadDocument("Failed to finalize \(url.lastPathComponent)")
        }
    }
}
