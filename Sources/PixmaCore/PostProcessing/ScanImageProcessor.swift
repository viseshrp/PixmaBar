import Foundation
import CoreImage
import CoreGraphics
import ImageIO
import PDFKit
import AppKit
import UniformTypeIdentifiers
import Vision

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

public enum ScanExportScale: Int, CaseIterable, Identifiable, Sendable, Codable {
    case percent25 = 25
    case percent50 = 50
    case percent75 = 75
    case percent100 = 100
    case percent150 = 150
    case percent200 = 200

    public var id: Int { rawValue }
    public var factor: Double { Double(rawValue) / 100.0 }
    public var displayName: String {
        self == .percent100 ? "100% (Original)" : "\(rawValue)%"
    }
}

public enum ScanExportMode: String, CaseIterable, Identifiable, Sendable, Codable {
    case combined = "Combined"
    case separateFiles = "Separate"
    case currentPageOnly = "Current Page"

    public var id: String { rawValue }
}

/// CoreImage + Vision + PDFKit post-processing pipeline for WSD-scanned EXIF/JPEG pages.
/// Since Canon MX490 WSD Scan hardware outputs fixed RGB24 EXIF/JPEG, this processor performs:
/// - Genius Scan-style local adaptive illumination normalization (shadow removal + pure-white paper)
/// - 4 filter modes (`B/W`, `Color` Document, `Grayscale`, `Photo`) with 5 tonal intensity presets (1...5)
/// - Interactive & Vision-powered auto-cropping, 90° rotation, fine straighten/deskew, sharpness, brightness/contrast
/// - Thread-safe preview caching for smooth 60fps interactive editing and lossless full-DPI multi-page export.
public enum ScanImageProcessor {
    // CIContext is documented by Apple as thread-safe; mark nonisolated(unsafe) for macOS 15 SDK compatibility under Swift 6.
    private nonisolated(unsafe) static let ciContext = CIContext(options: [.useSoftwareRenderer: false])
    private nonisolated(unsafe) static let renderCache: NSCache<NSString, CGImage> = {
        let c = NSCache<NSString, CGImage>()
        c.countLimit = 48
        return c
    }()

    public static func clearCache() {
        renderCache.removeAllObjects()
    }

    public static func renderProcessedCGImage(
        for page: ScannedPage,
        maxDimension: CGFloat? = nil,
        applyCrop: Bool = true
    ) -> CGImage? {
        let cacheKey = makeCacheKey(page: page, maxDimension: maxDimension, applyCrop: applyCrop)
        if let cached = renderCache.object(forKey: cacheKey) {
            return cached
        }

        guard var ciImage = CIImage(data: page.rawJPEGData) else { return nil }

        // 1. 90° / 180° / 270° rotation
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
        ciImage = normalizeOrigin(ciImage)

        // 2. Preview downscaling BEFORE local adaptive blur so interactive editing stays instantaneous
        if let maxDim = maxDimension, maxDim > 0 {
            let longest = max(ciImage.extent.width, ciImage.extent.height)
            if longest > maxDim {
                let scale = maxDim / longest
                if let f = CIFilter(name: "CILanczosScaleTransform") {
                    f.setValue(ciImage, forKey: kCIInputImageKey)
                    f.setValue(scale, forKey: kCIInputScaleKey)
                    f.setValue(1.0, forKey: kCIInputAspectRatioKey)
                    if let out = f.outputImage {
                        ciImage = normalizeOrigin(out)
                    }
                }
            }
        }

        // 3. Fine straighten / deskew (-15° ... +15°) over clean white paper background
        if abs(page.straightenDegrees) > 0.05 {
            ciImage = applyStraighten(ciImage, degrees: page.straightenDegrees)
        }

        // 4. Normalized top-left crop rectangle (skipped while interactively dragging handles)
        if applyCrop && !page.cropRect.isFullImage {
            ciImage = applyNormalizedCrop(ciImage, crop: page.cropRect)
        }

        // 5. Filter Mode + 5-Level Intensity Swatch (1 = Darkest/Bold ... 5 = Lightest/Clean)
        let level = max(1, min(5, page.filterIntensity))
        switch page.postColorMode {
        case .documentBW:
            ciImage = applyDocumentBWFilter(ciImage, intensity: level)
        case .documentColor:
            ciImage = applyDocumentColorFilter(ciImage, intensity: level)
        case .grayscale:
            ciImage = applyDocumentGrayscaleFilter(ciImage, intensity: level)
        case .photo:
            ciImage = applyPhotoFilter(ciImage, intensity: level)
        }

        // 6. User fine-tuning: Brightness & Contrast
        if abs(page.brightness) > 0.001 || abs(page.contrast - 1.0) > 0.001 {
            if let f = CIFilter(name: "CIColorControls") {
                f.setValue(ciImage, forKey: kCIInputImageKey)
                f.setValue(page.brightness, forKey: kCIInputBrightnessKey)
                f.setValue(page.contrast, forKey: kCIInputContrastKey)
                if let out = f.outputImage { ciImage = out }
            }
        }

        // 7. User fine-tuning: Sharpness / Text Crispness
        if page.sharpness > 0.01 {
            if let f = CIFilter(name: "CISharpenLuminance") {
                f.setValue(ciImage, forKey: kCIInputImageKey)
                f.setValue(page.sharpness, forKey: kCIInputSharpnessKey)
                if let out = f.outputImage { ciImage = out }
            }
        }

        // 8. Visual page scale (< 1.0 shrinks the scan centered inside pure-white page margins)
        if applyCrop && page.contentScale < 0.999 {
            ciImage = applyWhiteMarginScale(ciImage, contentScale: page.contentScale)
        }

        let finalExtent = ciImage.extent.integral
        guard finalExtent.width > 0, finalExtent.height > 0,
              let cg = ciContext.createCGImage(ciImage, from: finalExtent) else {
            return nil
        }
        renderCache.setObject(cg, forKey: cacheKey)
        return cg
    }

    /// Uses Apple Vision (`VNDetectDocumentSegmentationRequest` + `VNDetectRectanglesRequest`)
    /// to automatically detect the document bounding rectangle in normalized top-left coordinates.
    public static func detectDocumentCropRect(for page: ScannedPage) -> ScanCropRect? {
        guard let cg = renderProcessedCGImage(for: page, maxDimension: 1200, applyCrop: false) else {
            return nil
        }
        let handler = VNImageRequestHandler(cgImage: cg, options: [:])

        // Primary: Apple Vision Document Segmentation (best for receipts, pages, notes on flatbed)
        let segReq = VNDetectDocumentSegmentationRequest()
        if (try? handler.perform([segReq])) != nil,
           let obs = segReq.results?.first {
            let box = obs.boundingBox // Vision uses bottom-left normalized coordinates
            let topLeftRect = ScanCropRect(
                x: Double(box.origin.x),
                y: Double(1.0 - box.origin.y - box.size.height),
                width: Double(box.size.width),
                height: Double(box.size.height)
            ).clamped()
            if !topLeftRect.isFullImage && topLeftRect.width >= 0.15 && topLeftRect.height >= 0.15 {
                return topLeftRect
            }
        }

        // Fallback: Apple Vision Rectangle Detector
        let rectReq = VNDetectRectanglesRequest()
        rectReq.maximumObservations = 1
        rectReq.minimumConfidence = 0.55
        rectReq.minimumSize = 0.2
        rectReq.quadratureTolerance = 25
        if (try? handler.perform([rectReq])) != nil,
           let obs = rectReq.results?.first {
            let box = obs.boundingBox
            let topLeftRect = ScanCropRect(
                x: Double(box.origin.x),
                y: Double(1.0 - box.origin.y - box.size.height),
                width: Double(box.size.width),
                height: Double(box.size.height)
            ).clamped()
            if !topLeftRect.isFullImage && topLeftRect.width >= 0.15 && topLeftRect.height >= 0.15 {
                return topLeftRect
            }
        }

        return nil
    }

    // MARK: - Genius Scan-Style Adaptive Document & Photo Filters

    /// Adaptive B/W document filter: removes uneven paper shadows via local Gaussian background division,
    /// preserves solid dark ink/graphics via minimum compositing with lifted luminance, crisps text edges,
    /// and applies a 5-step intensity threshold curve (1 = Boldest/Darkest ... 5 = Cleanest/Whitest).
    private static func applyDocumentBWFilter(_ input: CIImage, intensity: Int) -> CIImage {
        let extent = input.extent
        let mono = toMonochrome(input)

        // Proportional local background radius (scales seamlessly across preview, 150, 300, 600 DPI)
        let sigma = max(8.0, min(42.0, extent.width * 0.022))
        let localBg = mono
            .clampedToExtent()
            .applyingGaussianBlur(sigma: sigma)
            .cropped(to: extent)

        // Divide mono by local background: paper & shadows become ~1.0 (white), ink stays dark!
        var normalized = divide(foreground: mono, background: localBg)

        // Preserve deep solid dark regions (headers, black boxes) by compositing with lifted global luma
        let liftedGlobal = scaleLuminance(mono, factor: 1.55)
        normalized = minimumComposite(normalized, liftedGlobal)

        // Crisp text strokes gently before thresholding
        if let sharp = CIFilter(name: "CIUnsharpMask") {
            sharp.setValue(normalized, forKey: kCIInputImageKey)
            sharp.setValue(max(0.8, min(2.2, extent.width * 0.0014)), forKey: kCIInputRadiusKey)
            sharp.setValue(0.55, forKey: kCIInputIntensityKey)
            if let out = sharp.outputImage { normalized = out.cropped(to: extent) }
        }

        // 5-level threshold curve:
        // 1 = Darkest/Bold (captures faint pencil & heavy blacks) -> 5 = Lightest/Cleanest (pure white background)
        let (p0x, p1x, p1y, p2x, p2y, p3x, p3y, p4x): (CGFloat, CGFloat, CGFloat, CGFloat, CGFloat, CGFloat, CGFloat, CGFloat) = switch intensity {
        case 1: (0.34, 0.56, 0.14, 0.72, 0.42, 0.86, 0.82, 0.94)
        case 2: (0.26, 0.48, 0.12, 0.64, 0.46, 0.80, 0.85, 0.90)
        case 3: (0.18, 0.40, 0.10, 0.56, 0.52, 0.72, 0.88, 0.85)
        case 4: (0.12, 0.32, 0.10, 0.47, 0.58, 0.64, 0.92, 0.78)
        default: (0.06, 0.24, 0.12, 0.38, 0.66, 0.55, 0.95, 0.70)
        }

        return applyToneCurve(
            normalized,
            p0: CGPoint(x: p0x, y: 0.0),
            p1: CGPoint(x: p1x, y: p1y),
            p2: CGPoint(x: p2x, y: p2y),
            p3: CGPoint(x: p3x, y: p3y),
            p4: CGPoint(x: p4x, y: 1.0)
        ).cropped(to: extent)
    }

    /// Enhanced Document Color filter: normalizes paper brightness/shadows using local **luminance** division
    /// (preserving colored ink/highlighter hue & saturation instead of desaturating them), boosts ink legibility,
    /// and tunes white-background cleanup across 5 intensity levels.
    private static func applyDocumentColorFilter(_ input: CIImage, intensity: Int) -> CIImage {
        let extent = input.extent
        let mono = toMonochrome(input)
        let sigma = max(10.0, min(48.0, extent.width * 0.025))
        let localBg = mono
            .clampedToExtent()
            .applyingGaussianBlur(sigma: sigma)
            .cropped(to: extent)

        // Dividing RGB by blurred luminance removes gray/yellow paper shadows while preserving ink color!
        var normalized = divide(foreground: input, background: localBg)

        // Keep dark solid graphics saturated and rich
        let liftedOriginal = scaleLuminance(input, factor: 1.38)
        normalized = minimumComposite(normalized, liftedOriginal)

        // Blend subtly with original for natural anti-aliased edges
        let mixFactor: CGFloat = switch intensity {
        case 1: 0.24
        case 2: 0.18
        case 3: 0.12
        case 4: 0.07
        default: 0.03
        }
        normalized = blend(base: normalized, overlay: input, alpha: mixFactor)

        // 5-level document white-point & contrast curve
        let (p0x, p2x, p2y, p4x, sat, vib): (CGFloat, CGFloat, CGFloat, CGFloat, Double, Double) = switch intensity {
        case 1: (0.14, 0.56, 0.44, 0.96, 1.18, 0.22)
        case 2: (0.10, 0.53, 0.48, 0.93, 1.16, 0.20)
        case 3: (0.07, 0.50, 0.53, 0.89, 1.14, 0.18)
        case 4: (0.04, 0.46, 0.58, 0.84, 1.12, 0.16)
        default: (0.02, 0.42, 0.64, 0.78, 1.10, 0.14)
        }

        var out = applyToneCurve(
            normalized,
            p0: CGPoint(x: p0x, y: 0.0),
            p1: CGPoint(x: p0x + (p2x - p0x) * 0.5, y: p2y * 0.45),
            p2: CGPoint(x: p2x, y: p2y),
            p3: CGPoint(x: p2x + (p4x - p2x) * 0.5, y: p2y + (1.0 - p2y) * 0.65),
            p4: CGPoint(x: p4x, y: 1.0)
        )

        if let f = CIFilter(name: "CIColorControls") {
            f.setValue(out, forKey: kCIInputImageKey)
            f.setValue(sat, forKey: kCIInputSaturationKey)
            if let res = f.outputImage { out = res }
        }
        if let f = CIFilter(name: "CIVibrance") {
            f.setValue(out, forKey: kCIInputImageKey)
            f.setValue(vib, forKey: "inputAmount")
            if let res = f.outputImage { out = res }
        }
        return out.cropped(to: extent)
    }

    /// Clean Grayscale Document filter: smooth monochrome tones with gentle local paper whitening
    /// across 5 intensity levels (1 = Deep/Dark ... 5 = Bright/Clean Paper).
    private static func applyDocumentGrayscaleFilter(_ input: CIImage, intensity: Int) -> CIImage {
        let extent = input.extent
        let mono = toMonochrome(input)
        let sigma = max(10.0, min(48.0, extent.width * 0.025))
        let localBg = mono
            .clampedToExtent()
            .applyingGaussianBlur(sigma: sigma)
            .cropped(to: extent)

        let divided = minimumComposite(divide(foreground: mono, background: localBg), scaleLuminance(mono, factor: 1.35))
        let cleanBlend: CGFloat = switch intensity {
        case 1: 0.25
        case 2: 0.40
        case 3: 0.55
        case 4: 0.70
        default: 0.85
        }
        let mixed = blend(base: mono, overlay: divided, alpha: cleanBlend)

        let (p0x, p2y, p4x): (CGFloat, CGFloat, CGFloat) = switch intensity {
        case 1: (0.14, 0.40, 0.98)
        case 2: (0.10, 0.46, 0.94)
        case 3: (0.06, 0.52, 0.90)
        case 4: (0.03, 0.58, 0.85)
        default: (0.01, 0.64, 0.80)
        }

        return applyToneCurve(
            mixed,
            p0: CGPoint(x: p0x, y: 0.0),
            p1: CGPoint(x: p0x + (0.5 - p0x) * 0.5, y: p2y * 0.48),
            p2: CGPoint(x: 0.5, y: p2y),
            p3: CGPoint(x: 0.5 + (p4x - 0.5) * 0.5, y: p2y + (1.0 - p2y) * 0.55),
            p4: CGPoint(x: p4x, y: 1.0)
        ).cropped(to: extent)
    }

    /// Natural Photo filter: preserves continuous color gradients with 5 subtle exposure/clarity steps
    /// (level 3 is untouched original color).
    private static func applyPhotoFilter(_ input: CIImage, intensity: Int) -> CIImage {
        let ev: Double = switch intensity {
        case 1: -0.35
        case 2: -0.16
        case 3: 0.0
        case 4: 0.16
        default: 0.34
        }
        guard abs(ev) > 0.001 else { return input }
        var out = input
        if let f = CIFilter(name: "CIExposureAdjust") {
            f.setValue(out, forKey: kCIInputImageKey)
            f.setValue(ev, forKey: kCIInputEVKey)
            if let res = f.outputImage { out = res }
        }
        return out.cropped(to: input.extent)
    }

    // MARK: - Geometry Helpers

    private static func normalizeOrigin(_ img: CIImage) -> CIImage {
        let ext = img.extent
        guard ext.origin.x != 0 || ext.origin.y != 0 else { return img }
        return img.transformed(by: CGAffineTransform(translationX: -ext.origin.x, y: -ext.origin.y))
    }

    private static func applyStraighten(_ img: CIImage, degrees: Double) -> CIImage {
        let ext = img.extent
        let radians = CGFloat(-degrees * .pi / 180.0)
        let cx = ext.midX
        let cy = ext.midY
        var t = CGAffineTransform.identity
        t = t.translatedBy(x: cx, y: cy)
        t = t.rotated(by: radians)
        t = t.translatedBy(x: -cx, y: -cy)
        let rotated = img.transformed(by: t)
        let whiteBg = CIImage(color: .white).cropped(to: ext)
        return rotated.composited(over: whiteBg).cropped(to: ext)
    }

    private static func applyNormalizedCrop(_ img: CIImage, crop: ScanCropRect) -> CIImage {
        let c = crop.clamped()
        let ext = img.extent
        let rect = CGRect(
            x: ext.minX + c.x * ext.width,
            y: ext.minY + (1.0 - c.y - c.height) * ext.height,
            width: c.width * ext.width,
            height: c.height * ext.height
        ).integral.intersection(ext)
        guard rect.width >= 2, rect.height >= 2 else { return img }
        return normalizeOrigin(img.cropped(to: rect))
    }

    private static func applyWhiteMarginScale(_ img: CIImage, contentScale: Double) -> CIImage {
        let ext = img.extent.integral
        guard ext.width >= 2, ext.height >= 2 else { return img }
        let scale = max(0.25, min(1.0, contentScale))
        guard scale < 0.999 else { return img }

        var scaled = img
        if let f = CIFilter(name: "CILanczosScaleTransform") {
            f.setValue(img, forKey: kCIInputImageKey)
            f.setValue(scale, forKey: kCIInputScaleKey)
            f.setValue(1.0, forKey: kCIInputAspectRatioKey)
            if let out = f.outputImage {
                scaled = normalizeOrigin(out)
            }
        }
        let dx = ((ext.width - scaled.extent.width) / 2.0).rounded()
        let dy = ((ext.height - scaled.extent.height) / 2.0).rounded()
        let positioned = scaled.transformed(by: CGAffineTransform(translationX: ext.minX + dx, y: ext.minY + dy))
        let whiteBg = CIImage(color: .white).cropped(to: ext)
        return positioned.composited(over: whiteBg).cropped(to: ext)
    }

    // MARK: - CoreImage Filter Primitives

    private static func toMonochrome(_ img: CIImage) -> CIImage {
        if let f = CIFilter(name: "CIPhotoEffectMono") {
            f.setValue(img, forKey: kCIInputImageKey)
            if let out = f.outputImage { return out }
        }
        return img
    }

    private static func divide(foreground: CIImage, background: CIImage) -> CIImage {
        guard let f = CIFilter(name: "CIDivideBlendMode") else { return foreground }
        f.setValue(foreground, forKey: kCIInputImageKey)
        f.setValue(background, forKey: kCIInputBackgroundImageKey)
        return f.outputImage ?? foreground
    }

    private static func minimumComposite(_ a: CIImage, _ b: CIImage) -> CIImage {
        guard let f = CIFilter(name: "CIMinimumCompositing") else { return a }
        f.setValue(a, forKey: kCIInputImageKey)
        f.setValue(b, forKey: kCIInputBackgroundImageKey)
        return f.outputImage ?? a
    }

    private static func scaleLuminance(_ img: CIImage, factor: CGFloat) -> CIImage {
        guard let f = CIFilter(name: "CIColorMatrix") else { return img }
        f.setValue(img, forKey: kCIInputImageKey)
        f.setValue(CIVector(x: factor, y: 0, z: 0, w: 0), forKey: "inputRVector")
        f.setValue(CIVector(x: 0, y: factor, z: 0, w: 0), forKey: "inputGVector")
        f.setValue(CIVector(x: 0, y: 0, z: factor, w: 0), forKey: "inputBVector")
        f.setValue(CIVector(x: 0, y: 0, z: 0, w: 1), forKey: "inputAVector")
        return f.outputImage ?? img
    }

    private static func blend(base: CIImage, overlay: CIImage, alpha: CGFloat) -> CIImage {
        guard alpha > 0.001, let f = CIFilter(name: "CIDissolveTransition") else { return base }
        f.setValue(base, forKey: kCIInputImageKey)
        f.setValue(overlay, forKey: kCIInputTargetImageKey)
        f.setValue(alpha, forKey: kCIInputTimeKey)
        return f.outputImage ?? base
    }

    private static func applyToneCurve(
        _ img: CIImage,
        p0: CGPoint,
        p1: CGPoint,
        p2: CGPoint,
        p3: CGPoint,
        p4: CGPoint
    ) -> CIImage {
        guard let f = CIFilter(name: "CIToneCurve") else { return img }
        f.setValue(img, forKey: kCIInputImageKey)
        f.setValue(CIVector(cgPoint: p0), forKey: "inputPoint0")
        f.setValue(CIVector(cgPoint: p1), forKey: "inputPoint1")
        f.setValue(CIVector(cgPoint: p2), forKey: "inputPoint2")
        f.setValue(CIVector(cgPoint: p3), forKey: "inputPoint3")
        f.setValue(CIVector(cgPoint: p4), forKey: "inputPoint4")
        return f.outputImage ?? img
    }

    private static func makeCacheKey(page: ScannedPage, maxDimension: CGFloat?, applyCrop: Bool) -> NSString {
        let dim = maxDimension.map { Int($0.rounded()) } ?? 0
        let c = page.cropRect
        let str = "\(page.id.uuidString)|\(page.rawJPEGData.count)|r\(page.rotationDegrees)|st\(String(format: "%.2f", page.straightenDegrees))|m\(page.postColorMode.rawValue)|i\(page.filterIntensity)|b\(String(format: "%.3f", page.brightness))|ct\(String(format: "%.3f", page.contrast))|sh\(String(format: "%.2f", page.sharpness))|ps\(String(format: "%.3f", page.contentScale))|cr\(applyCrop ? 1 : 0):\(String(format: "%.4f,%.4f,%.4f,%.4f", c.x, c.y, c.width, c.height))|d\(dim)"
        return str as NSString
    }

    // MARK: - Output Pixel Scaling, Multi-Page Stitching & Export

    /// Resizes a rendered `CGImage` by `scale` (`0.1 ... 4.0`) with high-quality interpolation,
    /// preserving exact layout & framing while changing output pixel dimensions.
    public static func resizeCGImage(_ image: CGImage, scale: Double) -> CGImage? {
        let clamped = max(0.1, min(4.0, scale))
        if abs(clamped - 1.0) < 0.001 { return image }
        let targetW = max(1, Int((Double(image.width) * clamped).rounded()))
        let targetH = max(1, Int((Double(image.height) * clamped).rounded()))
        let cs = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: targetW,
            height: targetH,
            bitsPerComponent: 8,
            bytesPerRow: targetW * 4,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }
        ctx.setFillColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: targetW, height: targetH))
        ctx.interpolationQuality = .high
        ctx.setAllowsAntialiasing(true)
        ctx.setShouldAntialias(true)
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: targetW, height: targetH))
        return ctx.makeImage()
    }

    /// Resolves target pages and stitch behavior from a user-selected `ScanExportMode`,
    /// respecting per-page `includedInExport` checkboxes for batch modes (`.combined` & `.separateFiles`)
    /// so local Mac saves and Google Drive uploads share identical subset & combined export logic.
    public static func resolveExportTarget(
        allPages: [ScannedPage],
        selectedPageID: UUID?,
        mode: ScanExportMode
    ) -> (pages: [ScannedPage], stitchAsSingleDocument: Bool) {
        guard !allPages.isEmpty else { return ([], true) }
        if allPages.count == 1 {
            return (allPages, true)
        }
        switch mode {
        case .combined:
            return (allPages.filter(\.includedInExport), true)
        case .separateFiles:
            return (allPages.filter(\.includedInExport), false)
        case .currentPageOnly:
            if let id = selectedPageID, let active = allPages.first(where: { $0.id == id }) {
                return ([active], true)
            }
            return ([allPages[allPages.count - 1]], true)
        }
    }

    /// Computes the directory where separate files will be written (either the parent directory directly,
    /// or a new subfolder named after `destinationURL`'s stem when `createSubfolder` is true).
    public static func separateExportDirectory(for destinationURL: URL, createSubfolder: Bool) -> URL {
        let parent = destinationURL.deletingLastPathComponent()
        guard createSubfolder else { return parent }
        let stem = destinationURL.deletingPathExtension().lastPathComponent
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let folderName = stem.isEmpty ? "PixmaBar_Scans" : stem
        return parent.appendingPathComponent(folderName, isDirectory: true)
    }

    /// Determines collision-free numeric suffixes for separate per-page exports.
    /// Preserves original `pageNumber`s when exporting a subset (e.g. P2 & P4 -> `-2`, `-4`),
    /// falling back to `1...N` if numbers are non-unique or non-positive.
    public static func separateFileNumbers(for pages: [ScannedPage]) -> [Int] {
        let raw = pages.map(\.pageNumber)
        if raw.allSatisfy({ $0 > 0 }) && Set(raw).count == raw.count {
            return raw
        }
        return Array(1...pages.count)
    }

    /// Resolves an array of scanned pages for export, optionally applying every page's live canvas zoom & pan.
    public static func resolvePagesForExport(_ pages: [ScannedPage], applyLiveZoom: Bool) -> [ScannedPage] {
        guard applyLiveZoom else { return pages }
        return pages.map { $0.withLiveZoomApplied() }
    }

    /// Fast header-only estimate of the exported pixel dimensions for UI previews without decoding full bitmaps.
    public static func estimatedOutputPixels(
        for pages: [ScannedPage],
        format: ScanExportFormat,
        stitchAsSingleDocument: Bool,
        outputScale: Double = 1.0,
        applyLiveZoom: Bool = false
    ) -> (width: Int, height: Int)? {
        let resolved = resolvePagesForExport(pages, applyLiveZoom: applyLiveZoom)
        guard !resolved.isEmpty else { return nil }
        let clampedScale = max(0.1, min(4.0, outputScale))

        let dims = resolved.compactMap { pageOutputPixels($0, outputScale: clampedScale) }
        guard !dims.isEmpty else { return nil }

        if resolved.count > 1 && stitchAsSingleDocument && format != .pdf {
            let maxW = dims.map(\.width).max() ?? 0
            let totalH = dims.reduce(0) { $0 + $1.height }
            return (maxW, totalH)
        }
        return dims[0]
    }

    /// Human-readable output dimension summary covering single-page, stitched multi-page image,
    /// and multi-page PDF exports (including per-page dimension differences after cropping/zooming).
    public static func estimatedOutputDescription(
        for pages: [ScannedPage],
        format: ScanExportFormat,
        stitchAsSingleDocument: Bool,
        outputScale: Double = 1.0,
        applyLiveZoom: Bool = false
    ) -> String {
        let resolved = resolvePagesForExport(pages, applyLiveZoom: applyLiveZoom)
        guard !resolved.isEmpty else { return "" }
        let clampedScale = max(0.1, min(4.0, outputScale))
        let dims = resolved.compactMap { pageOutputPixels($0, outputScale: clampedScale) }
        guard !dims.isEmpty else { return "" }

        if resolved.count == 1 {
            return "\(dims[0].width) × \(dims[0].height) px"
        }

        if stitchAsSingleDocument && format != .pdf {
            let maxW = dims.map(\.width).max() ?? 0
            let totalH = dims.reduce(0) { $0 + $1.height }
            return "\(maxW) × \(totalH) px (stitched)"
        }

        let allSame = dims.allSatisfy { $0.width == dims[0].width && $0.height == dims[0].height }
        if allSame {
            return "\(dims[0].width) × \(dims[0].height) px (\(dims.count) pages)"
        }
        if dims.count == 2 {
            return "P1: \(dims[0].width)×\(dims[0].height) · P2: \(dims[1].width)×\(dims[1].height) px"
        }
        let maxW = dims.map(\.width).max() ?? 0
        let maxH = dims.map(\.height).max() ?? 0
        return "\(dims.count) pages · up to \(maxW) × \(maxH) px"
    }

    /// Concise per-page summary of all active edits (filter, rotation, straighten, crop, page scale, live zoom)
    /// combined during multi-page export.
    public static func combinedSettingsSummary(
        for pages: [ScannedPage],
        includeLiveZoom: Bool
    ) -> String {
        guard !pages.isEmpty else { return "" }
        let parts: [String] = pages.prefix(4).map { page in
            var tags: [String] = [page.postColorMode.shortLabel]
            let rot = ((page.rotationDegrees % 360) + 360) % 360
            if rot != 0 { tags.append("\(rot)°") }
            if abs(page.straightenDegrees) > 0.1 {
                tags.append(String(format: "%+.1f°", page.straightenDegrees))
            }
            if !page.cropRect.isFullImage { tags.append("Cropped") }
            if page.contentScale < 0.999 {
                tags.append("\(Int((page.contentScale * 100).rounded()))% scale")
            }
            if includeLiveZoom && page.viewportState.isZoomed {
                tags.append("\(page.viewportState.zoomPercent)% zoom")
            }
            return "P\(page.pageNumber) (\(tags.joined(separator: " · ")))"
        }
        let suffix = pages.count > 4 ? " + \(pages.count - 4) more" : ""
        return parts.joined(separator: " · ") + suffix
    }

    private static func pageOutputPixels(_ page: ScannedPage, outputScale: Double) -> (width: Int, height: Int)? {
        guard let src = CGImageSourceCreateWithData(page.rawJPEGData as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let rawW = props[kCGImagePropertyPixelWidth] as? Int,
              let rawH = props[kCGImagePropertyPixelHeight] as? Int,
              rawW > 0, rawH > 0 else {
            return nil
        }
        let rot = ((page.rotationDegrees % 360) + 360) % 360
        let orientedW = (rot == 90 || rot == 270) ? rawH : rawW
        let orientedH = (rot == 90 || rot == 270) ? rawW : rawH
        let croppedW = page.cropRect.isFullImage ? Double(orientedW) : Double(orientedW) * page.cropRect.width
        let croppedH = page.cropRect.isFullImage ? Double(orientedH) : Double(orientedH) * page.cropRect.height
        return (
            max(1, Int((croppedW * outputScale).rounded())),
            max(1, Int((croppedH * outputScale).rounded()))
        )
    }

    /// Vertically stitches multiple processed pages into one continuous high-resolution `CGImage`
    /// on a crisp white canvas (centering narrower pages without distorting aspect ratios).
    public static func stitchPagesVertically(
        _ pages: [ScannedPage],
        spacingPx: Int = 0,
        outputScale: Double = 1.0,
        applyLiveZoom: Bool = false
    ) -> CGImage? {
        let resolved = resolvePagesForExport(pages, applyLiveZoom: applyLiveZoom)
        let clampedScale = max(0.1, min(4.0, outputScale))
        let rendered: [CGImage] = resolved.compactMap { page in
            guard let cg = renderProcessedCGImage(for: page) else { return nil }
            return resizeCGImage(cg, scale: clampedScale) ?? cg
        }
        guard !rendered.isEmpty else { return nil }
        if rendered.count == 1 { return rendered[0] }

        let gap = max(0, Int((Double(max(0, spacingPx)) * clampedScale).rounded()))
        let maxWidth = rendered.map(\.width).max() ?? 0
        let totalHeight = rendered.reduce(0) { $0 + $1.height } + gap * (rendered.count - 1)
        guard maxWidth > 0, totalHeight > 0 else { return nil }

        let cs = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: maxWidth,
            height: totalHeight,
            bitsPerComponent: 8,
            bytesPerRow: maxWidth * 4,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }

        ctx.setFillColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: maxWidth, height: totalHeight))

        // CoreGraphics origin is bottom-left: draw page 1 at the top, descending to y = 0.
        var cursorY = totalHeight
        for img in rendered {
            cursorY -= img.height
            let xOffset = (maxWidth - img.width) / 2
            ctx.draw(img, in: CGRect(x: xOffset, y: cursorY, width: img.width, height: img.height))
            cursorY -= gap
        }
        return ctx.makeImage()
    }

    public static func exportPages(
        _ pages: [ScannedPage],
        format: ScanExportFormat,
        stitchAsSingleDocument: Bool = true,
        createSubfolderForSeparateFiles: Bool = false,
        outputScale: Double = 1.0,
        applyLiveZoom: Bool = false,
        to destinationURL: URL
    ) throws {
        let resolvedPages = resolvePagesForExport(pages, applyLiveZoom: applyLiveZoom)
        guard !resolvedPages.isEmpty else { return }
        let clampedScale = max(0.1, min(4.0, outputScale))

        switch format {
        case .pdf:
            if stitchAsSingleDocument || resolvedPages.count == 1 {
                try writePDF(pages: resolvedPages, outputScale: clampedScale, to: destinationURL)
            } else {
                let base = destinationURL.deletingPathExtension().lastPathComponent
                let dir = separateExportDirectory(for: destinationURL, createSubfolder: createSubfolderForSeparateFiles)
                if createSubfolderForSeparateFiles {
                    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                }
                let numbers = separateFileNumbers(for: resolvedPages)
                for (i, page) in resolvedPages.enumerated() {
                    let target = dir.appendingPathComponent("\(base)-\(numbers[i]).pdf")
                    try writePDF(pages: [page], outputScale: clampedScale, to: target)
                }
            }

        case .jpeg, .png, .tiff:
            let utType: UTType = switch format {
            case .jpeg: .jpeg
            case .png: .png
            case .tiff: .tiff
            case .pdf: .pdf
            }
            if resolvedPages.count == 1 {
                guard let raw = renderProcessedCGImage(for: resolvedPages[0]),
                      let cg = resizeCGImage(raw, scale: clampedScale) else { return }
                let effectiveDPI = max(72, Int((Double(resolvedPages[0].dpi) * clampedScale).rounded()))
                try writeSingleImage(cg, dpi: effectiveDPI, type: utType, to: destinationURL)
            } else if stitchAsSingleDocument {
                guard let stitched = stitchPagesVertically(resolvedPages, outputScale: clampedScale) else {
                    throw RasterizerError.failedToLoadDocument("Could not stitch \(resolvedPages.count) pages into a single image")
                }
                let baseDPI = resolvedPages.map(\.dpi).max() ?? 300
                let effectiveDPI = max(72, Int((Double(baseDPI) * clampedScale).rounded()))
                try writeSingleImage(stitched, dpi: effectiveDPI, type: utType, to: destinationURL)
            } else {
                // Separate image files: write numbered siblings directly or inside a newly created subfolder
                let base = destinationURL.deletingPathExtension().lastPathComponent
                let dir = separateExportDirectory(for: destinationURL, createSubfolder: createSubfolderForSeparateFiles)
                if createSubfolderForSeparateFiles {
                    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                }
                let ext = format.fileExtension
                let numbers = separateFileNumbers(for: resolvedPages)
                for (i, page) in resolvedPages.enumerated() {
                    guard let raw = renderProcessedCGImage(for: page),
                          let cg = resizeCGImage(raw, scale: clampedScale) else { continue }
                    let target = dir.appendingPathComponent("\(base)-\(numbers[i]).\(ext)")
                    let effectiveDPI = max(72, Int((Double(page.dpi) * clampedScale).rounded()))
                    try writeSingleImage(cg, dpi: effectiveDPI, type: utType, to: target)
                }
            }
        }
    }

    private static func writePDF(pages: [ScannedPage], outputScale: Double, to destinationURL: URL) throws {
        let pdfDoc = PDFDocument()
        for (idx, page) in pages.enumerated() {
            guard let raw = renderProcessedCGImage(for: page),
                  let cg = resizeCGImage(raw, scale: outputScale) else { continue }
            // Keep physical page size consistent with the scanned paper size while scaling embedded bitmap resolution
            let widthPt = CGFloat(raw.width) / CGFloat(max(72, page.dpi)) * 72.0
            let heightPt = CGFloat(raw.height) / CGFloat(max(72, page.dpi)) * 72.0
            let nsImg = NSImage(cgImage: cg, size: NSSize(width: widthPt, height: heightPt))
            if let pdfPage = PDFPage(image: nsImg) {
                pdfDoc.insert(pdfPage, at: idx)
            }
        }
        guard pdfDoc.write(to: destinationURL) else {
            throw RasterizerError.failedToLoadDocument("Could not write PDF to \(destinationURL.path)")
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
