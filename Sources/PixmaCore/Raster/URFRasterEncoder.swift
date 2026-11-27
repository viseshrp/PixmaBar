import Foundation

/// Bit-exact Apple Raster (`image/urf` / `UNIRAST`) encoder and decoder,
/// verified directly against macOS `/usr/libexec/cups/filter/rastertourf` using `Canon_MX490_series.ppd`:
/// - 12-byte file header: `"UNIRAST\0"` + `uint32_be(pageCount)`
/// - 32-byte per-page header: `bpp` (24|8), `colorSpace` (1=sRGB | 0=sGray), `duplex` (1=NoDuplex),
///   `quality` (0|4|5), 8 reserved zero bytes, `width`, `height`, `dpi` (600), 8 zero bytes
/// - Inverted PackBits scanlines:
///   - `lineRepeatMinus1`: 0...255 (1...256 identical rows)
///   - `0x00...0x7F`: REPEAT next single pixel `(code + 1)` times
///   - `0x80`: fill remainder of row with white (`0xFF`)
///   - `0x81...0xFF`: LITERAL copy `(257 - code)` pixels (`-(int8) + 1`)
public enum URFRasterEncoder {
    public static let magic = Data([0x55, 0x4E, 0x49, 0x52, 0x41, 0x53, 0x54, 0x00]) // "UNIRAST\0"

    public struct PageInput: Sendable {
        public let width: Int
        public let height: Int
        public let dpi: Int
        public let isGrayscale: Bool
        public let qualityByte: UInt8   // 0 = defer to IPP, 4 = Normal, 5 = High
        public let pixels: Data         // tightly packed RGB24 (3B/px) or Gray8 (1B/px), top-down

        public init(width: Int, height: Int, dpi: Int = 600, isGrayscale: Bool, qualityByte: UInt8 = 0, pixels: Data) {
            self.width = width
            self.height = height
            self.dpi = dpi
            self.isGrayscale = isGrayscale
            self.qualityByte = qualityByte
            self.pixels = pixels
        }
    }

    public struct DecodedPage: Sendable, Equatable {
        public let width: Int
        public let height: Int
        public let dpi: Int
        public let bpp: UInt8
        public let colorSpace: UInt8
        public let duplex: UInt8
        public let quality: UInt8
        public let pixels: Data
    }

    public enum URFError: Error, LocalizedError, Sendable {
        case invalidPixelBufferSize(expected: Int, actual: Int)
        case invalidMagic
        case truncatedStream(String)

        public var errorDescription: String? {
            switch self {
            case .invalidPixelBufferSize(let e, let a): return "Expected \(e) pixel bytes, got \(a)"
            case .invalidMagic: return "Invalid UNIRAST magic header"
            case .truncatedStream(let m): return "Truncated UNIRAST stream: \(m)"
            }
        }
    }

    public static func encode(pages: [PageInput]) throws -> Data {
        var out = Data()
        out.append(magic)
        appendUInt32BE(UInt32(pages.count), to: &out)

        for page in pages {
            let bpp: UInt8 = page.isGrayscale ? 8 : 24
            let bppBytes = Int(bpp / 8)
            let expectedBytes = page.width * page.height * bppBytes
            guard page.pixels.count == expectedBytes else {
                throw URFError.invalidPixelBufferSize(expected: expectedBytes, actual: page.pixels.count)
            }

            // 32-byte per-page header (verified against Apple rastertourf)
            out.append(bpp)                                 // byte 0: bits per pixel (24 or 8)
            out.append(page.isGrayscale ? 0x00 : 0x01)      // byte 1: 0=sGray(W8), 1=sRGB
            out.append(0x01)                                // byte 2: duplex=1 (No Duplex!)
            out.append(page.qualityByte)                    // byte 3: 0 (IPP default), 4 (Normal), 5 (High)
            out.append(contentsOf: [UInt8](repeating: 0, count: 8)) // bytes 4..11
            appendUInt32BE(UInt32(page.width), to: &out)    // bytes 12..15
            appendUInt32BE(UInt32(page.height), to: &out)   // bytes 16..19
            appendUInt32BE(UInt32(page.dpi), to: &out)      // bytes 20..23
            appendUInt32BE(0, to: &out)                     // bytes 24..27
            appendUInt32BE(0, to: &out)                     // bytes 28..31

            let rowStride = page.width * bppBytes
            page.pixels.withUnsafeBytes { rawBuf in
                guard let base = rawBuf.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
                var y = 0
                while y < page.height {
                    let rowPtr = base.advanced(by: y * rowStride)
                    // Count vertical consecutive identical rows (up to 256)
                    var repeatRows = 1
                    while repeatRows < 256 && (y + repeatRows) < page.height {
                        let nextPtr = base.advanced(by: (y + repeatRows) * rowStride)
                        if memcmp(rowPtr, nextPtr, rowStride) == 0 {
                            repeatRows += 1
                        } else {
                            break
                        }
                    }
                    out.append(UInt8(repeatRows - 1))
                    encodeScanline(rowPtr: rowPtr, width: page.width, pixelBytes: bppBytes, into: &out)
                    y += repeatRows
                }
            }
        }
        return out
    }

    private static func encodeScanline(rowPtr: UnsafePointer<UInt8>, width: Int, pixelBytes: Int, into out: inout Data) {
        // Trim trailing pure-white (0xFF) pixels using EOL marker (0x80) or standard repeat runs
        var effectiveWidth = width
        while effectiveWidth > 0 {
            let p = rowPtr.advanced(by: (effectiveWidth - 1) * pixelBytes)
            var isWhite = true
            for c in 0..<pixelBytes {
                if p[c] != 0xFF { isWhite = false; break }
            }
            if isWhite {
                effectiveWidth -= 1
            } else {
                break
            }
        }

        // If entire row is white, emit 0x80 (or repeat(128) chunks — 0x80 is standard URF EOL white)
        if effectiveWidth == 0 {
            out.append(0x80)
            return
        }

        var x = 0
        while x < effectiveWidth {
            // Check for run of identical pixels starting at x
            var runLen = 1
            while runLen < 128 && (x + runLen) < effectiveWidth &&
                  pixelsEqual(rowPtr, x, x + runLen, pixelBytes: pixelBytes) {
                runLen += 1
            }

            if runLen >= 2 {
                // Repeat code: 0x00...0x7F => repeat (code + 1) times
                out.append(UInt8(runLen - 1))
                let p = rowPtr.advanced(by: x * pixelBytes)
                out.append(p, count: pixelBytes)
                x += runLen
            } else {
                // Gather literal run of distinct pixels (2...128, or single pixel as repeat(1) = 0x00)
                var litLen = 1
                while litLen < 128 && (x + litLen) < effectiveWidth {
                    // Stop literal run if next two pixels match (start of an RLE run)
                    if (x + litLen + 1) < effectiveWidth &&
                       pixelsEqual(rowPtr, x + litLen, x + litLen + 1, pixelBytes: pixelBytes) {
                        break
                    }
                    litLen += 1
                }
                if litLen == 1 {
                    // Single pixel encoded cleanly as repeat(1) -> code 0x00
                    out.append(0x00)
                    out.append(rowPtr.advanced(by: x * pixelBytes), count: pixelBytes)
                } else {
                    // Literal code: 0x81...0xFF => copy (257 - code) pixels
                    out.append(UInt8(257 - litLen))
                    out.append(rowPtr.advanced(by: x * pixelBytes), count: litLen * pixelBytes)
                }
                x += litLen
            }
        }

        // Remaining pixels to width are white
        if effectiveWidth < width {
            out.append(0x80)
        }
    }

    @inline(__always)
    private static func pixelsEqual(_ base: UnsafePointer<UInt8>, _ a: Int, _ b: Int, pixelBytes: Int) -> Bool {
        let pa = base.advanced(by: a * pixelBytes)
        let pb = base.advanced(by: b * pixelBytes)
        for i in 0..<pixelBytes {
            if pa[i] != pb[i] { return false }
        }
        return true
    }

    // MARK: - Decoder (Used for Self-Verification & Unit Tests)

    public static func decode(_ data: Data) throws -> [DecodedPage] {
        guard data.count >= 12, data.prefix(8) == magic else {
            throw URFError.invalidMagic
        }
        let bytes = [UInt8](data)
        let pageCount = Int(readUInt32BE(bytes, 8))
        var pos = 12
        var pages: [DecodedPage] = []

        for _ in 0..<pageCount {
            guard pos + 32 <= bytes.count else {
                throw URFError.truncatedStream("Page header")
            }
            let bpp = bytes[pos]
            let cs = bytes[pos + 1]
            let duplex = bytes[pos + 2]
            let quality = bytes[pos + 3]
            let width = Int(readUInt32BE(bytes, pos + 12))
            let height = Int(readUInt32BE(bytes, pos + 16))
            let dpi = Int(readUInt32BE(bytes, pos + 20))
            pos += 32

            let pixelBytes = Int(bpp / 8)
            var pixels = Data(capacity: width * height * pixelBytes)
            var rowsDecoded = 0

            while rowsDecoded < height {
                guard pos < bytes.count else {
                    throw URFError.truncatedStream("Line repeat byte at row \(rowsDecoded)")
                }
                let lineRepeat = Int(bytes[pos]) + 1
                pos += 1

                var row = [UInt8]()
                row.reserveCapacity(width * pixelBytes)
                var pxCount = 0

                while pxCount < width {
                    guard pos < bytes.count else {
                        throw URFError.truncatedStream("PackBits code at row \(rowsDecoded)")
                    }
                    let code = bytes[pos]
                    pos += 1
                    if code == 0x80 {
                        let rem = (width - pxCount) * pixelBytes
                        row.append(contentsOf: repeatElement(0xFF, count: rem))
                        pxCount = width
                    } else if code < 0x80 {
                        let count = Int(code) + 1
                        guard pos + pixelBytes <= bytes.count else {
                            throw URFError.truncatedStream("Repeat pixel bytes")
                        }
                        let px = bytes[pos..<(pos + pixelBytes)]
                        pos += pixelBytes
                        for _ in 0..<count {
                            row.append(contentsOf: px)
                        }
                        pxCount += count
                    } else {
                        let count = 257 - Int(code)
                        let byteCount = count * pixelBytes
                        guard pos + byteCount <= bytes.count else {
                            throw URFError.truncatedStream("Literal pixel bytes")
                        }
                        row.append(contentsOf: bytes[pos..<(pos + byteCount)])
                        pos += byteCount
                        pxCount += count
                    }
                }

                for _ in 0..<min(lineRepeat, height - rowsDecoded) {
                    pixels.append(contentsOf: row)
                    rowsDecoded += 1
                }
            }

            pages.append(DecodedPage(
                width: width, height: height, dpi: dpi, bpp: bpp,
                colorSpace: cs, duplex: duplex, quality: quality, pixels: pixels
            ))
        }
        return pages
    }

    private static func appendUInt32BE(_ value: UInt32, to data: inout Data) {
        var be = value.bigEndian
        data.append(Data(bytes: &be, count: 4))
    }

    private static func readUInt32BE(_ bytes: [UInt8], _ offset: Int) -> UInt32 {
        (UInt32(bytes[offset]) << 24)
        | (UInt32(bytes[offset + 1]) << 16)
        | (UInt32(bytes[offset + 2]) << 8)
        | UInt32(bytes[offset + 3])
    }
}
