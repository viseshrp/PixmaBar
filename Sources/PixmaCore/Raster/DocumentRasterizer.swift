import Foundation
import CoreGraphics
import ImageIO
import PDFKit
import AppKit
import UniformTypeIdentifiers

public enum PrintDocumentSource: Sendable {
    case pdf(URL)
    case image(URL)
    case plainText(URL)
    case rawImageData(Data, suggestedName: String)

    public var displayName: String {
        switch self {
        case .pdf(let u), .image(let u), .plainText(let u): return u.lastPathComponent
        case .rawImageData(_, let name): return name
        }
    }

    public static func from(url: URL) -> PrintDocumentSource {
        let ext = url.pathExtension.lowercased()
        if ext == "pdf" { return .pdf(url) }
        if ["txt", "md", "log", "swift", "json", "xml", "csv"].contains(ext) {
            return .plainText(url)
        }
        return .image(url)
    }
}

public struct RenderedPrintPayload: Sendable {
    public let mimeType: String          // "image/urf" or "image/jpeg"
    public let data: Data
    public let pageCount: Int
    public let selectedPages: [Int]
    public let printOrderPages: [Int]
    public let pixelWidth: Int
    public let pixelHeight: Int

    public init(
        mimeType: String,
        data: Data,
        pageCount: Int,
        selectedPages: [Int] = [],
        printOrderPages: [Int] = [],
        pixelWidth: Int,
        pixelHeight: Int
    ) {
        self.mimeType = mimeType
        self.data = data
        self.pageCount = pageCount
        self.selectedPages = selectedPages
        self.printOrderPages = printOrderPages
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
    }
}

public enum RasterizerError: Error, LocalizedError, Sendable {
    case failedToLoadDocument(String)
    case noPagesInRange
    case invalidPageSelection(PrintPageSelectionError)
    case contextCreationFailed

    public var errorDescription: String? {
        switch self {
        case .failedToLoadDocument(let m): return "Could not open document: \(m)"
        case .noPagesInRange: return "Selected page range contains no pages"
        case .invalidPageSelection(let e): return e.localizedDescription
        case .contextCreationFailed: return "Failed to create CoreGraphics raster context"
        }
    }
}

/// Converts PDFs, Images (PNG/JPEG/HEIC/TIFF), and Text files into
/// Canon MX490-ready 600 DPI Apple Raster (`image/urf`) or direct `image/jpeg`,
/// honoring standard vs borderless margins, sRGB / Generic Gray Gamma 2.2 ICC profiles,
/// custom/random page sequences, and Reverse page ordering (for MX490 face-up output tray).
public enum DocumentRasterizer {
    public static let maxDirectJPEGBytes = 12_582_912 // 12 MiB (from MX490 PPD & IPP)
    public static let maxDirectJPEGDimension = 9600

    public static func pageCount(for source: PrintDocumentSource) -> Int {
        switch source {
        case .pdf(let url):
            return PDFDocument(url: url)?.pageCount ?? 0
        case .image, .rawImageData:
            return 1
        case .plainText(let url):
            let text = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
            return max(1, (text.count / 3200) + 1)
        }
    }

    public static func renderPreviewImage(
        source: PrintDocumentSource,
        pageIndex: Int,
        settings: PrintJobSettings,
        previewMaxPixelHeight: Int = 2400
    ) throws -> CGImage {
        let target600 = settings.mediaSize.pixelSize600DPI
        let clampedHeight = min(target600.height, max(64, previewMaxPixelHeight))
        let scale = Double(clampedHeight) / Double(target600.height)
        let w = max(64, Int((Double(target600.width) * scale).rounded()))
        let h = clampedHeight
        let dpi = 600.0 * scale

        let raw = try renderSinglePageToCGImage(
            source: source,
            pageIndex: pageIndex,
            width: w,
            height: h,
            dpi: dpi,
            settings: settings
        )
        return raw
    }

    public static func buildPrintPayload(
        source: PrintDocumentSource,
        settings: PrintJobSettings
    ) throws -> RenderedPrintPayload {
        let totalPages = max(1, pageCount(for: source))
        let resolved: ResolvedPrintPages
        do {
            resolved = try settings.resolvedPages(totalPages: totalPages)
        } catch let error as PrintPageSelectionError {
            throw RasterizerError.invalidPageSelection(error)
        }

        let orderedPages = resolved.printOrderPages(reverse: settings.reversePageOrder)
        let indices = resolved.printOrderIndices(reverse: settings.reversePageOrder)
        guard !indices.isEmpty else { throw RasterizerError.noPagesInRange }

        // Direct JPEG passthrough only when the validated selection resolves to exactly 1 page
        if resolved.count == 1,
           settings.rasterFormat == .directJPEG || (settings.rasterFormat == .auto && !settings.colorMode.rendersGrayscale) {
            if let direct = tryDirectJPEGPassthroughIfEligible(source: source, settings: settings) {
                return direct
            }
        }

        let dims = settings.mediaSize.pixelSize600DPI
        let isGray = settings.colorMode.rendersGrayscale

        if settings.rasterFormat == .directJPEG && indices.count == 1 {
            let cg = try renderSinglePageToCGImage(
                source: source, pageIndex: indices[0],
                width: dims.width, height: dims.height, dpi: 600.0, settings: settings
            )
            let jpeg = try encodeJPEG(cgImage: cg, quality: 0.92)
            return RenderedPrintPayload(
                mimeType: "image/jpeg",
                data: jpeg,
                pageCount: 1,
                selectedPages: resolved.oneBasedPages,
                printOrderPages: orderedPages,
                pixelWidth: dims.width,
                pixelHeight: dims.height
            )
        }

        var urfPages: [URFRasterEncoder.PageInput] = []
        urfPages.reserveCapacity(indices.count)
        for idx in indices {
            let pixels = try renderSinglePageToPackedPixels(
                source: source,
                pageIndex: idx,
                width: dims.width,
                height: dims.height,
                dpi: 600.0,
                isGrayscale: isGray,
                settings: settings
            )
            urfPages.append(URFRasterEncoder.PageInput(
                width: dims.width,
                height: dims.height,
                dpi: 600,
                isGrayscale: isGray,
                qualityByte: UInt8(settings.quality.rawValue),
                pixels: pixels
            ))
        }

        let urfData = try URFRasterEncoder.encode(pages: urfPages)
        return RenderedPrintPayload(
            mimeType: "image/urf",
            data: urfData,
            pageCount: urfPages.count,
            selectedPages: resolved.oneBasedPages,
            printOrderPages: orderedPages,
            pixelWidth: dims.width,
            pixelHeight: dims.height
        )
    }

    // MARK: - Internal Rendering

    private static func tryDirectJPEGPassthroughIfEligible(
        source: PrintDocumentSource,
        settings: PrintJobSettings
    ) -> RenderedPrintPayload? {
        guard settings.rasterFormat == .directJPEG else { return nil }
        let rawData: Data?
        switch source {
        case .image(let url):
            let ext = url.pathExtension.lowercased()
            rawData = (ext == "jpg" || ext == "jpeg") ? (try? Data(contentsOf: url)) : nil
        case .rawImageData(let data, _):
            rawData = (data.count >= 2 && data[0] == 0xFF && data[1] == 0xD8) ? data : nil
        default:
            rawData = nil
        }
        guard let data = rawData,
              data.count <= maxDirectJPEGBytes,
              let imgSrc = CGImageSourceCreateWithData(data as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(imgSrc, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int,
              let h = props[kCGImagePropertyPixelHeight] as? Int,
              (16...maxDirectJPEGDimension).contains(w),
              (16...maxDirectJPEGDimension).contains(h) else {
            return nil
        }
        return RenderedPrintPayload(
            mimeType: "image/jpeg",
            data: data,
            pageCount: 1,
            selectedPages: [1],
            printOrderPages: [1],
            pixelWidth: w,
            pixelHeight: h
        )
    }

    private static func renderSinglePageToCGImage(
        source: PrintDocumentSource,
        pageIndex: Int,
        width: Int,
        height: Int,
        dpi: Double,
        settings: PrintJobSettings
    ) throws -> CGImage {
        let isGray = settings.colorMode.rendersGrayscale
        let colorSpace: CGColorSpace
        let bitmapInfo: UInt32
        let bytesPerRow: Int

        if isGray {
            colorSpace = CGColorSpace(name: CGColorSpace.genericGrayGamma2_2) ?? CGColorSpaceCreateDeviceGray()
            bitmapInfo = CGImageAlphaInfo.none.rawValue
            bytesPerRow = width
        } else {
            colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
            bitmapInfo = CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
            bytesPerRow = width * 4
        }

        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            throw RasterizerError.contextCreationFailed
        }

        // Fill crisp white background
        ctx.setFillColor(isGray ? CGColor(gray: 1.0, alpha: 1.0) : CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.setAllowsAntialiasing(true)
        ctx.setShouldAntialias(true)
        ctx.setAllowsFontSmoothing(true)
        ctx.setShouldSmoothFonts(true)
        ctx.interpolationQuality = .high

        let targetRect = computePrintableRect(width: width, height: height, dpi: dpi, settings: settings)
        ctx.saveGState()
        ctx.clip(to: targetRect)
        try drawSource(source, pageIndex: pageIndex, into: ctx, targetRect: targetRect, dpi: dpi, settings: settings)
        ctx.restoreGState()

        guard let image = ctx.makeImage() else {
            throw RasterizerError.contextCreationFailed
        }
        return image
    }

    private static func renderSinglePageToPackedPixels(
        source: PrintDocumentSource,
        pageIndex: Int,
        width: Int,
        height: Int,
        dpi: Double,
        isGrayscale: Bool,
        settings: PrintJobSettings
    ) throws -> Data {
        let colorSpace: CGColorSpace
        let bitmapInfo: UInt32
        let bytesPerRow: Int

        if isGrayscale {
            colorSpace = CGColorSpace(name: CGColorSpace.genericGrayGamma2_2) ?? CGColorSpaceCreateDeviceGray()
            bitmapInfo = CGImageAlphaInfo.none.rawValue
            bytesPerRow = width
        } else {
            colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
            bitmapInfo = CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
            bytesPerRow = width * 4
        }

        var rawBuffer = Data(count: bytesPerRow * height)
        try rawBuffer.withUnsafeMutableBytes { ptr in
            guard let base = ptr.baseAddress,
                  let ctx = CGContext(
                      data: base,
                      width: width,
                      height: height,
                      bitsPerComponent: 8,
                      bytesPerRow: bytesPerRow,
                      space: colorSpace,
                      bitmapInfo: bitmapInfo
                  ) else {
                throw RasterizerError.contextCreationFailed
            }

            ctx.setFillColor(isGrayscale ? CGColor(gray: 1.0, alpha: 1.0) : CGColor(red: 1, green: 1, blue: 1, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
            ctx.interpolationQuality = .high

            let targetRect = computePrintableRect(width: width, height: height, dpi: dpi, settings: settings)
            ctx.saveGState()
            ctx.clip(to: targetRect)
            try drawSource(source, pageIndex: pageIndex, into: ctx, targetRect: targetRect, dpi: dpi, settings: settings)
            ctx.restoreGState()
        }

        if isGrayscale {
            return rawBuffer
        }

        // Pack 32-bit RGBX -> tightly packed 24-bit sRGB (3 bytes/px) for UNIRAST
        var rgb = Data(count: width * height * 3)
        rawBuffer.withUnsafeBytes { srcBuf in
            rgb.withUnsafeMutableBytes { dstBuf in
                guard let s = srcBuf.baseAddress?.assumingMemoryBound(to: UInt8.self),
                      let d = dstBuf.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
                let count = width * height
                for i in 0..<count {
                    d[i * 3] = s[i * 4]
                    d[i * 3 + 1] = s[i * 4 + 1]
                    d[i * 3 + 2] = s[i * 4 + 2]
                }
            }
        }
        return rgb
    }

    private static func computePrintableRect(
        width: Int,
        height: Int,
        dpi: Double,
        settings: PrintJobSettings
    ) -> CGRect {
        if settings.effectiveBorderless {
            return CGRect(x: 0, y: 0, width: width, height: height)
        }
        let m = settings.mediaSize.standardMarginsHundredthsMM
        let pxPerHundredthMM = dpi / 2540.0
        let left = Double(m.left) * pxPerHundredthMM
        let right = Double(m.right) * pxPerHundredthMM
        let top = Double(m.top) * pxPerHundredthMM
        let bottom = Double(m.bottom) * pxPerHundredthMM
        return CGRect(
            x: left,
            y: bottom,
            width: max(1, Double(width) - left - right),
            height: max(1, Double(height) - top - bottom)
        )
    }

    private static func drawSource(
        _ source: PrintDocumentSource,
        pageIndex: Int,
        into ctx: CGContext,
        targetRect: CGRect,
        dpi: Double,
        settings: PrintJobSettings
    ) throws {
        switch source {
        case .pdf(let url):
            guard let doc = PDFDocument(url: url), let page = doc.page(at: pageIndex) else {
                throw RasterizerError.failedToLoadDocument(url.lastPathComponent)
            }
            let bounds = page.bounds(for: .mediaBox)
            let drawRect = fittedRect(contentSize: bounds.size, in: targetRect, scaling: settings.scaling, dpi: dpi, isPoints: true)
            ctx.saveGState()
            ctx.translateBy(x: drawRect.minX, y: drawRect.minY)
            ctx.scaleBy(x: drawRect.width / max(1, bounds.width), y: drawRect.height / max(1, bounds.height))
            ctx.translateBy(x: -bounds.minX, y: -bounds.minY)
            page.draw(with: .mediaBox, to: ctx)
            ctx.restoreGState()

        case .image(let url):
            guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let cgImg = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
                throw RasterizerError.failedToLoadDocument(url.lastPathComponent)
            }
            let size = CGSize(width: cgImg.width, height: cgImg.height)
            let drawRect = fittedRect(contentSize: size, in: targetRect, scaling: settings.scaling, dpi: dpi, isPoints: false)
            ctx.draw(cgImg, in: drawRect)

        case .rawImageData(let data, let name):
            guard let src = CGImageSourceCreateWithData(data as CFData, nil),
                  let cgImg = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
                throw RasterizerError.failedToLoadDocument(name)
            }
            let size = CGSize(width: cgImg.width, height: cgImg.height)
            let drawRect = fittedRect(contentSize: size, in: targetRect, scaling: settings.scaling, dpi: dpi, isPoints: false)
            ctx.draw(cgImg, in: drawRect)

        case .plainText(let url):
            let text = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
            let fontSize = CGFloat(10.5 * dpi / 72.0)
            let nsCtx = NSGraphicsContext(cgContext: ctx, flipped: false)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = nsCtx
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedSystemFont(ofSize: fontSize, weight: .regular),
                .foregroundColor: NSColor.black,
            ]
            let attrStr = NSAttributedString(string: text, attributes: attrs)
            // Flip vertically for NSAttributedString drawing
            ctx.saveGState()
            ctx.translateBy(x: 0, y: targetRect.minY + targetRect.maxY)
            ctx.scaleBy(x: 1, y: -1)
            attrStr.draw(in: targetRect)
            ctx.restoreGState()
            NSGraphicsContext.restoreGraphicsState()
        }
    }

    private static func fittedRect(
        contentSize: CGSize,
        in target: CGRect,
        scaling: PrintScalingMode,
        dpi: Double,
        isPoints: Bool
    ) -> CGRect {
        guard contentSize.width > 0 && contentSize.height > 0 else { return target }
        switch scaling {
        case .none:
            let factor = isPoints ? CGFloat(dpi / 72.0) : 1.0
            let w = contentSize.width * factor
            let h = contentSize.height * factor
            return CGRect(
                x: target.midX - w / 2,
                y: target.midY - h / 2,
                width: w,
                height: h
            )
        case .fill:
            let scale = max(target.width / contentSize.width, target.height / contentSize.height)
            let w = contentSize.width * scale
            let h = contentSize.height * scale
            return CGRect(x: target.midX - w / 2, y: target.midY - h / 2, width: w, height: h)
        case .fit, .auto:
            let scale = min(target.width / contentSize.width, target.height / contentSize.height)
            let w = contentSize.width * scale
            let h = contentSize.height * scale
            return CGRect(x: target.midX - w / 2, y: target.midY - h / 2, width: w, height: h)
        }
    }

    private static func encodeJPEG(cgImage: CGImage, quality: Double) throws -> Data {
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw RasterizerError.contextCreationFailed
        }
        let opts: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: quality]
        CGImageDestinationAddImage(dest, cgImage, opts as CFDictionary)
        guard CGImageDestinationFinalize(dest) else {
            throw RasterizerError.contextCreationFailed
        }
        return out as Data
    }
}
