import Foundation

// MARK: - IPP Binary Tags (RFC 8010)

public enum IPPGroupTag: UInt8, Sendable {
    case operationAttributes = 0x01
    case jobAttributes = 0x02
    case endOfAttributes = 0x03
    case printerAttributes = 0x04
    case unsupportedAttributes = 0x05
}

public enum IPPValueTag: UInt8, Sendable {
    case unsupported = 0x10
    case unknown = 0x12
    case noValue = 0x13
    case integer = 0x21
    case boolean = 0x22
    case enumValue = 0x23
    case octetString = 0x30
    case dateTime = 0x31
    case resolution = 0x32
    case rangeOfInteger = 0x33
    case begCollection = 0x34
    case textWithLanguage = 0x35
    case nameWithLanguage = 0x36
    case endCollection = 0x37
    case textWithoutLanguage = 0x41
    case nameWithoutLanguage = 0x42
    case keyword = 0x44
    case uri = 0x45
    case uriScheme = 0x46
    case charset = 0x47
    case naturalLanguage = 0x48
    case mimeMediaType = 0x49
    case memberAttrName = 0x4A
}

public enum IPPOperation: UInt16, Sendable {
    case printJob = 0x0002
    case validateJob = 0x0004
    case createJob = 0x0005
    case sendDocument = 0x0006
    case cancelJob = 0x0008
    case getJobAttributes = 0x0009
    case getJobs = 0x000A
    case getPrinterAttributes = 0x000B
    case identifyPrinter = 0x003C
}

public enum IPPValue: Sendable, Equatable, CustomStringConvertible {
    case integer(Int32)
    case boolean(Bool)
    case enumValue(Int32)
    case string(String)
    case octetString(Data)
    case resolution(crossFeed: Int32, feed: Int32, units: UInt8)
    case range(lower: Int32, upper: Int32)
    case collection([String: [IPPValue]])
    case raw(tag: UInt8, data: Data)

    public var stringValue: String? {
        switch self {
        case .string(let s): return s
        case .octetString(let d): return String(data: d, encoding: .utf8)
        default: return nil
        }
    }

    public var intValue: Int? {
        switch self {
        case .integer(let v), .enumValue(let v): return Int(v)
        default: return nil
        }
    }

    public var boolValue: Bool? {
        if case .boolean(let b) = self { return b }
        return nil
    }

    public var description: String {
        switch self {
        case .integer(let v): return "\(v)"
        case .boolean(let b): return b ? "true" : "false"
        case .enumValue(let v): return "\(v)"
        case .string(let s): return s
        case .octetString(let d):
            if let s = String(data: d, encoding: .utf8), s.unicodeScalars.allSatisfy({ $0.value >= 0x20 || $0.value == 0x0A }) {
                return s
            }
            return d.map { String(format: "%02x", $0) }.joined()
        case .resolution(let x, let y, let u):
            return "\(x)x\(y)\(u == 3 ? "dpi" : "dpcm")"
        case .range(let lo, let hi):
            return "\(lo)-\(hi)"
        case .collection(let dict):
            let inner = dict.keys.sorted().map { k in
                let vals = (dict[k] ?? []).map(\.description).joined(separator: ",")
                return "\(k)=\(vals)"
            }.joined(separator: " ")
            return "{\(inner)}"
        case .raw(let tag, let d):
            return String(format: "<0x%02x:%dB>", tag, d.count)
        }
    }
}

public struct IPPAttributeGroup: Sendable, Equatable {
    public let tag: UInt8
    public var attributes: [String: [IPPValue]]

    public init(tag: UInt8, attributes: [String: [IPPValue]] = [:]) {
        self.tag = tag
        self.attributes = attributes
    }

    public func firstString(_ name: String) -> String? {
        attributes[name]?.first?.stringValue
    }

    public func allStrings(_ name: String) -> [String] {
        (attributes[name] ?? []).compactMap(\.stringValue)
    }

    public func firstInt(_ name: String) -> Int? {
        attributes[name]?.first?.intValue
    }

    public func allInts(_ name: String) -> [Int] {
        (attributes[name] ?? []).compactMap(\.intValue)
    }

    public func firstBool(_ name: String) -> Bool? {
        attributes[name]?.first?.boolValue
    }
}

public struct IPPResponse: Sendable, Equatable {
    public let versionMajor: UInt8
    public let versionMinor: UInt8
    public let statusCode: UInt16
    public let requestID: UInt32
    public let groups: [IPPAttributeGroup]

    public var isSuccess: Bool {
        // Per RFC 8011 and Canon MX490 Validate-Job quirks, 0x0000...0x00FF are success statuses
        // (including 0x0001 successful-ok-ignored-or-substituted-attributes).
        statusCode <= 0x00FF
    }

    public var statusDescription: String {
        switch statusCode {
        case 0x0000: return "successful-ok"
        case 0x0001: return "successful-ok-ignored-or-substituted-attributes"
        case 0x0002: return "successful-ok-conflicting-attributes"
        case 0x0400: return "client-error-bad-request"
        case 0x0401: return "client-error-forbidden"
        case 0x0404: return "client-error-not-found"
        case 0x0406: return "client-error-not-possible"
        case 0x040A: return "client-error-document-format-not-supported"
        case 0x040B: return "client-error-attributes-or-values-not-supported"
        case 0x040E: return "client-error-attributes-or-values-not-supported"
        case 0x0500: return "server-error-internal-error"
        case 0x0501: return "server-error-operation-not-supported"
        case 0x0507: return "server-error-busy"
        default: return String(format: "ipp-status-0x%04x", statusCode)
        }
    }

    public var operationGroup: IPPAttributeGroup? {
        groups.first(where: { $0.tag == IPPGroupTag.operationAttributes.rawValue })
    }

    public var printerGroup: IPPAttributeGroup? {
        groups.first(where: { $0.tag == IPPGroupTag.printerAttributes.rawValue })
    }

    public var jobGroups: [IPPAttributeGroup] {
        groups.filter { $0.tag == IPPGroupTag.jobAttributes.rawValue }
    }

    public var unsupportedGroup: IPPAttributeGroup? {
        groups.first(where: { $0.tag == IPPGroupTag.unsupportedAttributes.rawValue })
    }
}

public enum IPPCodecError: Error, LocalizedError, Sendable {
    case responseTooShort(Int)
    case malformedPacket(String)
    case invalidPrintParameters(String)
    case httpError(Int, String)
    case ippError(UInt16, String)

    public var errorDescription: String? {
        switch self {
        case .responseTooShort(let n): return "IPP response too short (\(n) bytes)"
        case .malformedPacket(let msg): return "Malformed IPP packet: \(msg)"
        case .invalidPrintParameters(let msg): return "Invalid print parameters: \(msg)"
        case .httpError(let code, let msg): return "HTTP \(code): \(msg)"
        case .ippError(let code, let msg): return String(format: "IPP error 0x%04x: %@", code, msg)
        }
    }
}

// MARK: - IPP Request Builder

public struct IPPRequestBuilder: Sendable {
    private var data = Data()

    public init(operation: IPPOperation, requestID: UInt32 = 1, versionMajor: UInt8 = 2, versionMinor: UInt8 = 0) {
        data.append(versionMajor)
        data.append(versionMinor)
        appendUInt16(operation.rawValue)
        appendUInt32(requestID)
    }

    public mutating func beginGroup(_ tag: IPPGroupTag) {
        data.append(tag.rawValue)
    }

    public mutating func addString(_ tag: IPPValueTag, name: String, value: String) {
        addRaw(tag: tag.rawValue, name: name, value: Data(value.utf8))
    }

    public mutating func addStrings(_ tag: IPPValueTag, name: String, values: [String]) {
        for (idx, val) in values.enumerated() {
            addString(tag, name: idx == 0 ? name : "", value: val)
        }
    }

    public mutating func addInteger(_ name: String, value: Int32) {
        var be = value.bigEndian
        addRaw(tag: IPPValueTag.integer.rawValue, name: name, value: Data(bytes: &be, count: 4))
    }

    public mutating func addEnum(_ name: String, value: Int32) {
        var be = value.bigEndian
        addRaw(tag: IPPValueTag.enumValue.rawValue, name: name, value: Data(bytes: &be, count: 4))
    }

    public mutating func addBoolean(_ name: String, value: Bool) {
        addRaw(tag: IPPValueTag.boolean.rawValue, name: name, value: Data([value ? 1 : 0]))
    }

    /// Encodes a `media-col` collection matching Canon MX490 & macOS CUPS expectations.
    public mutating func addMediaCol(
        xDimension: Int,
        yDimension: Int,
        leftMargin: Int,
        rightMargin: Int,
        topMargin: Int,
        bottomMargin: Int,
        mediaSource: String? = nil,
        mediaType: String? = nil
    ) {
        // begCollection "media-col"
        addRaw(tag: IPPValueTag.begCollection.rawValue, name: "media-col", value: Data())

        // Nested member: media-size
        addMemberName("media-size")
        addRaw(tag: IPPValueTag.begCollection.rawValue, name: "", value: Data())
        addMemberName("x-dimension")
        addInteger("", value: Int32(xDimension))
        addMemberName("y-dimension")
        addInteger("", value: Int32(yDimension))
        addRaw(tag: IPPValueTag.endCollection.rawValue, name: "", value: Data())

        // Margins
        addMemberName("media-bottom-margin")
        addInteger("", value: Int32(bottomMargin))
        addMemberName("media-left-margin")
        addInteger("", value: Int32(leftMargin))
        addMemberName("media-right-margin")
        addInteger("", value: Int32(rightMargin))
        addMemberName("media-top-margin")
        addInteger("", value: Int32(topMargin))

        if let mediaSource, !mediaSource.isEmpty {
            addMemberName("media-source")
            addString(.keyword, name: "", value: mediaSource)
        }
        if let mediaType, !mediaType.isEmpty, mediaType != "any" {
            addMemberName("media-type")
            addString(.keyword, name: "", value: mediaType)
        }

        // endCollection "media-col"
        addRaw(tag: IPPValueTag.endCollection.rawValue, name: "", value: Data())
    }

    public mutating func addMemberName(_ member: String) {
        addRaw(tag: IPPValueTag.memberAttrName.rawValue, name: "", value: Data(member.utf8))
    }

    public mutating func addRaw(tag: UInt8, name: String, value: Data) {
        let nameBytes = Data(name.utf8)
        data.append(tag)
        appendUInt16(UInt16(nameBytes.count))
        data.append(nameBytes)
        appendUInt16(UInt16(value.count))
        data.append(value)
    }

    public mutating func finish(documentData: Data? = nil) -> Data {
        data.append(IPPGroupTag.endOfAttributes.rawValue)
        if let doc = documentData {
            data.append(doc)
        }
        return data
    }

    private mutating func appendUInt16(_ v: UInt16) {
        var be = v.bigEndian
        data.append(Data(bytes: &be, count: 2))
    }

    private mutating func appendUInt32(_ v: UInt32) {
        var be = v.bigEndian
        data.append(Data(bytes: &be, count: 4))
    }
}

// MARK: - IPP Response Parser

public enum IPPParser {
    public static func parse(_ data: Data) throws -> IPPResponse {
        guard data.count >= 8 else {
            throw IPPCodecError.responseTooShort(data.count)
        }
        let bytes = [UInt8](data)
        let major = bytes[0]
        let minor = bytes[1]
        let status = (UInt16(bytes[2]) << 8) | UInt16(bytes[3])
        let reqID = (UInt32(bytes[4]) << 24) | (UInt32(bytes[5]) << 16) | (UInt32(bytes[6]) << 8) | UInt32(bytes[7])

        var idx = 8
        var groups: [IPPAttributeGroup] = []
        var currentGroupIndex: Int? = nil
        var currentAttrName = ""

        while idx < bytes.count {
            let tag = bytes[idx]
            idx += 1

            if tag == IPPGroupTag.endOfAttributes.rawValue {
                break
            }

            if tag < 0x10 {
                groups.append(IPPAttributeGroup(tag: tag))
                currentGroupIndex = groups.count - 1
                currentAttrName = ""
                continue
            }

            guard let gIdx = currentGroupIndex else {
                throw IPPCodecError.malformedPacket("Attribute tag 0x\(String(format: "%02x", tag)) before group tag")
            }

            let (name, valBytes) = try readRawField(bytes: bytes, idx: &idx)
            if !name.isEmpty {
                currentAttrName = name
            }

            if tag == IPPValueTag.begCollection.rawValue {
                let col = try parseCollection(bytes: bytes, idx: &idx)
                groups[gIdx].attributes[currentAttrName, default: []].append(.collection(col))
            } else {
                let value = decodeScalar(tag: tag, data: valBytes)
                groups[gIdx].attributes[currentAttrName, default: []].append(value)
            }
        }

        return IPPResponse(
            versionMajor: major,
            versionMinor: minor,
            statusCode: status,
            requestID: reqID,
            groups: groups
        )
    }

    private static func parseCollection(bytes: [UInt8], idx: inout Int) throws -> [String: [IPPValue]] {
        var result: [String: [IPPValue]] = [:]
        var memberName = ""
        while idx < bytes.count {
            let tag = bytes[idx]
            idx += 1
            if tag == IPPValueTag.endCollection.rawValue {
                // Consume nameLength(0) + valueLength(0)
                _ = try readRawField(bytes: bytes, idx: &idx)
                break
            }
            let (_, valBytes) = try readRawField(bytes: bytes, idx: &idx)
            if tag == IPPValueTag.memberAttrName.rawValue {
                memberName = String(data: valBytes, encoding: .utf8) ?? ""
            } else if tag == IPPValueTag.begCollection.rawValue {
                let nested = try parseCollection(bytes: bytes, idx: &idx)
                result[memberName, default: []].append(.collection(nested))
            } else {
                let value = decodeScalar(tag: tag, data: valBytes)
                result[memberName, default: []].append(value)
            }
        }
        return result
    }

    private static func readRawField(bytes: [UInt8], idx: inout Int) throws -> (String, Data) {
        guard idx + 2 <= bytes.count else {
            throw IPPCodecError.malformedPacket("Truncated name length at offset \(idx)")
        }
        let nLen = Int((UInt16(bytes[idx]) << 8) | UInt16(bytes[idx + 1]))
        idx += 2
        guard idx + nLen + 2 <= bytes.count else {
            throw IPPCodecError.malformedPacket("Truncated name/value length at offset \(idx)")
        }
        let name = nLen > 0 ? (String(bytes: bytes[idx..<(idx + nLen)], encoding: .utf8) ?? "") : ""
        idx += nLen
        let vLen = Int((UInt16(bytes[idx]) << 8) | UInt16(bytes[idx + 1]))
        idx += 2
        guard idx + vLen <= bytes.count else {
            throw IPPCodecError.malformedPacket("Truncated value bytes at offset \(idx)")
        }
        let val = vLen > 0 ? Data(bytes[idx..<(idx + vLen)]) : Data()
        idx += vLen
        return (name, val)
    }

    private static func decodeScalar(tag: UInt8, data: Data) -> IPPValue {
        switch tag {
        case IPPValueTag.integer.rawValue where data.count == 4:
            return .integer(readInt32BE(data, offset: 0))
        case IPPValueTag.enumValue.rawValue where data.count == 4:
            return .enumValue(readInt32BE(data, offset: 0))
        case IPPValueTag.boolean.rawValue where data.count == 1:
            return .boolean(data[data.startIndex] != 0)
        case IPPValueTag.resolution.rawValue where data.count == 9:
            return .resolution(
                crossFeed: readInt32BE(data, offset: 0),
                feed: readInt32BE(data, offset: 4),
                units: data[data.startIndex + 8]
            )
        case IPPValueTag.rangeOfInteger.rawValue where data.count == 8:
            return .range(lower: readInt32BE(data, offset: 0), upper: readInt32BE(data, offset: 4))
        case IPPValueTag.octetString.rawValue:
            return .octetString(data)
        case IPPValueTag.textWithoutLanguage.rawValue,
             IPPValueTag.nameWithoutLanguage.rawValue,
             IPPValueTag.keyword.rawValue,
             IPPValueTag.uri.rawValue,
             IPPValueTag.uriScheme.rawValue,
             IPPValueTag.charset.rawValue,
             IPPValueTag.naturalLanguage.rawValue,
             IPPValueTag.mimeMediaType.rawValue,
             IPPValueTag.memberAttrName.rawValue:
            return .string(String(data: data, encoding: .utf8) ?? "")
        default:
            return .raw(tag: tag, data: data)
        }
    }

    private static func readInt32BE(_ data: Data, offset: Int) -> Int32 {
        let base = data.startIndex + offset
        let u = (UInt32(data[base]) << 24)
            | (UInt32(data[base + 1]) << 16)
            | (UInt32(data[base + 2]) << 8)
            | UInt32(data[base + 3])
        return Int32(bitPattern: u)
    }
}
