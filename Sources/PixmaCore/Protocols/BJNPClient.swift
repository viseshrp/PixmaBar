import Foundation
import Network

public enum BJNPError: Error, LocalizedError, Sendable {
    case timeout
    case malformedHeader(Int)
    case networkFailure(String)

    public var errorDescription: String? {
        switch self {
        case .timeout: return "BJNP UDP request timed out"
        case .malformedHeader(let n): return "BJNP response shorter than 16-byte header (\(n) B)"
        case .networkFailure(let m): return "BJNP network error: \(m)"
        }
    }
}

/// Canon BJNP UDP client (Port 8611 Print, Port 8612 Scan).
/// Provides live `CMD_UDP_GET_STATUS` (`0x20`) rich IVEC XML + `BSCCe` cartridge telemetry
/// (physical cartridge part numbers like CL-246 / PG-245, exact percentages, warning codes, cover status).
public struct BJNPClient: Sendable {
    public static let magic = Data("BJNP".utf8)
    private static let udpQueue = DispatchQueue(label: "com.pixmabar.bjnp.udp", qos: .utility)
    private let logger: ProtocolLogStore

    public init(logger: ProtocolLogStore = .shared) {
        self.logger = logger
    }

    public static func buildHeader(deviceType: UInt8, command: UInt8, sequence: UInt16 = 1, sessionID: UInt32 = 0, payloadLength: UInt32 = 0) -> Data {
        var packet = Data(capacity: 16)
        packet.append(magic)
        packet.append(deviceType)
        packet.append(command)
        var seqBE = sequence.bigEndian
        var sessBE = sessionID.bigEndian
        var lenBE = payloadLength.bigEndian
        packet.append(Data(bytes: &seqBE, count: 2))
        packet.append(Data(bytes: &sessBE, count: 4))
        packet.append(Data(bytes: &lenBE, count: 4))
        return packet
    }

    public func getDeviceID(host: String, port: UInt16 = 8611, deviceType: UInt8 = 1) async throws -> String {
        let start = Date()
        let packet = Self.buildHeader(deviceType: deviceType, command: 0x30, sequence: 1)
        let response = try await sendUDP(host: host, port: port, packet: packet, timeoutSeconds: 3.0)
        guard response.count >= 18 else { throw BJNPError.malformedHeader(response.count) }
        // Payload starts at byte 16; first 2 bytes of payload are big-endian IEEE 1284 length.
        let payload = response.dropFirst(16)
        let idBytes = payload.count > 2 ? payload.dropFirst(2) : payload
        let idStr = String(data: Data(idBytes), encoding: .utf8)?.trimmingCharacters(in: .controlCharacters) ?? ""
        await logger.record(
            kind: .bjnp, operation: "GET_ID (0x30)", endpoint: "udp://\(host):\(port)",
            startTime: start, statusText: "OK (\(response.count) B)", details: String(idStr.prefix(80))
        )
        return idStr
    }

    public func getStatus(host: String, port: UInt16 = 8611) async throws -> BJNPStatusSnapshot {
        let start = Date()
        let packet = Self.buildHeader(deviceType: 1, command: 0x20, sequence: 2)
        do {
            let response = try await sendUDP(host: host, port: port, packet: packet, timeoutSeconds: 3.0)
            let parsed = try Self.parseGetStatusPacket(response)
            await logger.record(
                kind: .bjnp,
                operation: "GET_STATUS (0x20)",
                endpoint: "udp://\(host):\(port)",
                startTime: start,
                statusText: "OK (\(parsed.status))",
                details: parsed.cartridges.map { "\($0.modelPartNumber ?? $0.name):\($0.levelPercent)%" }.joined(separator: ", ")
            )
            return parsed
        } catch {
            await logger.record(
                kind: .bjnp, operation: "GET_STATUS (0x20)", endpoint: "udp://\(host):\(port)",
                startTime: start, statusText: "Error", isError: true, details: error.localizedDescription
            )
            throw error
        }
    }

    // MARK: - Pure Parsers (Unit-Testable)

    public static func parseGetStatusPacket(_ packet: Data) throws -> BJNPStatusSnapshot {
        guard packet.count >= 16, packet.prefix(4) == magic else {
            throw BJNPError.malformedHeader(packet.count)
        }
        // CRITICAL: Strip 16-byte binary BJNP header (contains non-UTF8 0x81) before decoding UTF-8 XML!
        let xmlData = Data(packet.dropFirst(16))
        let xml = String(data: xmlData, encoding: .utf8) ?? String(decoding: xmlData, as: UTF8.self)
        return parseStatusXML(xml)
    }

    public static func parseStatusXML(_ xml: String) -> BJNPStatusSnapshot {
        let status = extractTag("ivec:status", in: xml) ?? "unknown"
        let statusDetail = extractTag("ivec:status_detail", in: xml) ?? ""
        let supportCode = extractTag("ivec:current_support_code", in: xml) ?? ""
        let inputBin = extractAttribute("physicalinputbin", in: xml)

        let rawBSCCe: String
        if let cdataStart = xml.range(of: "<![CDATA["),
           let cdataEnd = xml.range(of: "]]>", range: cdataStart.upperBound..<xml.endIndex) {
            rawBSCCe = String(xml[cdataStart.upperBound..<cdataEnd.lowerBound])
        } else {
            rawBSCCe = extractTag("cijn:ReadData", in: xml) ?? ""
        }

        var fields: [String: String] = [:]
        for item in rawBSCCe.split(separator: ";") {
            guard let colon = item.firstIndex(of: ":") else { continue }
            let key = String(item[..<colon]).trimmingCharacters(in: .whitespacesAndNewlines)
            let val = String(item[item.index(after: colon)...]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !key.isEmpty { fields[key] = val }
        }

        let cartridges = parseCartridges(fields: fields)
        let dws = fields["DWS"]
        let doc = fields["DOC"]
        // DOC format: "<class>,<subcode>,<support_code>" (e.g. "4,00,NO", "4,00,1003", "4,00,1200")
        // It is Canon's Device Operator Call — NOT solely cover status!
        let operatorCallCode: String? = {
            guard let doc else { return nil }
            let parts = doc.split(separator: ",").map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
            guard let last = parts.last, !last.isEmpty else { return nil }
            let upper = last.uppercased()
            if upper == "NO" || upper == "00" || upper == "NONE" { return nil }
            return last
        }()
        let isCoverOpen: Bool = {
            if let op = operatorCallCode, CanonSupportCodeInfo.isCoverOpenCode(op) { return true }
            if !supportCode.isEmpty, CanonSupportCodeInfo.isCoverOpenCode(supportCode) { return true }
            return false
        }()
        let jobBusy = (fields["DJS"]?.uppercased() ?? "NO") != "NO" || (fields["DBS"]?.uppercased() ?? "NO") != "NO"

        return BJNPStatusSnapshot(
            status: status,
            statusDetail: statusDetail,
            supportCode: supportCode,
            rawXML: xml,
            rawBSCCe: rawBSCCe,
            bscceFields: fields,
            warningCode: dws,
            operatorCallCode: operatorCallCode,
            coverState: isCoverOpen ? "Open" : "Closed",
            isCoverOpen: isCoverOpen,
            jobBusy: jobBusy,
            inputBin: inputBin,
            cartridges: cartridges
        )
    }

    private static func parseCartridges(fields: [String: String]) -> [InkCartridge] {
        // CIR:CL=000,BK=060
        var levels: [String: Int] = [:]
        if let cir = fields["CIR"] {
            for pair in cir.split(separator: ",") {
                let kv = pair.split(separator: "=")
                if kv.count == 2, let pct = Int(kv[1]) {
                    levels[String(kv[0]).uppercased()] = pct
                }
            }
        }

        // CTK:CL,LLOW,/,BK,SET
        var healthMap: [String: CartridgeHealth] = [:]
        if let ctk = fields["CTK"] {
            for group in ctk.components(separatedBy: ",/,") {
                let parts = group.split(separator: ",").map(String.init)
                if parts.count >= 2 {
                    let slot = parts[0].uppercased()
                    healthMap[slot] = CartridgeHealth(rawValue: parts[1].uppercased()) ?? .unknown
                }
            }
        }

        // TCA:CL,AC,/,BK,AC
        var authMap: [String: String] = [:]
        if let tca = fields["TCA"] {
            for group in tca.components(separatedBy: ",/,") {
                let parts = group.split(separator: ",").map(String.init)
                if parts.count >= 2 {
                    authMap[parts[0].uppercased()] = parts[1]
                }
            }
        }

        // TNI:CL,CL-246<Color>,/,BK,PG-245<Black>
        var modelMap: [String: (part: String, label: String)] = [:]
        if let tni = fields["TNI"] {
            for group in tni.components(separatedBy: ",/,") {
                let parts = group.split(separator: ",").map(String.init)
                if parts.count >= 2 {
                    let slot = parts[0].uppercased()
                    let rawModel = parts[1]
                    if let lt = rawModel.firstIndex(of: "<"), let gt = rawModel.firstIndex(of: ">"), lt < gt {
                        let part = String(rawModel[..<lt])
                        let label = String(rawModel[rawModel.index(after: lt)..<gt])
                        modelMap[slot] = (part, label)
                    } else {
                        modelMap[slot] = (rawModel, slot == "CL" ? "Color" : "Black")
                    }
                }
            }
        }

        let orderedSlots = ["CL", "BK"].filter { levels[$0] != nil || modelMap[$0] != nil || healthMap[$0] != nil }
        return orderedSlots.map { slot in
            let isColor = slot == "CL"
            let modelInfo = modelMap[slot]
            let level = levels[slot] ?? 0
            let rawHealth = healthMap[slot] ?? .unknown
            var cart = InkCartridge(
                slotCode: slot,
                name: modelInfo?.label ?? (isColor ? "Color" : "Black"),
                modelPartNumber: modelInfo?.part,
                levelPercent: level,
                lowThreshold: 15,
                hexColors: isColor ? ["#39D2E7", "#D945DD", "#DFD31D"] : ["#101010"],
                health: rawHealth,
                authState: authMap[slot]
            )
            cart.health = cart.effectiveHealth
            return cart
        }
    }

    private static func extractTag(_ tag: String, in xml: String) -> String? {
        guard let open = xml.range(of: "<\(tag)>"),
              let close = xml.range(of: "</\(tag)>", range: open.upperBound..<xml.endIndex) else {
            return nil
        }
        return String(xml[open.upperBound..<close.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func extractAttribute(_ attr: String, in xml: String) -> String? {
        guard let r = xml.range(of: #"\#(attr)="([^"]+)""#, options: .regularExpression) else { return nil }
        let matched = String(xml[r])
        guard let firstQ = matched.firstIndex(of: "\""), let lastQ = matched.lastIndex(of: "\""), firstQ < lastQ else {
            return nil
        }
        return String(matched[matched.index(after: firstQ)..<lastQ])
    }

    // MARK: - Network.framework UDP Exchange

    private func sendUDP(host: String, port: UInt16, packet: Data, timeoutSeconds: Double) async throws -> Data {
        guard let nwPort = NWEndpoint.Port(rawValue: port) else {
            throw BJNPError.networkFailure("Invalid port \(port)")
        }
        return try await withCheckedThrowingContinuation { continuation in
            let queue = Self.udpQueue
            let connection = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: .udp)
            let gate = BJNPContinuationGate(connection: connection, continuation: continuation)

            let timeoutWork = DispatchWorkItem {
                gate.finish(.failure(BJNPError.timeout))
            }
            gate.attachTimeout(timeoutWork)
            queue.asyncAfter(deadline: .now() + timeoutSeconds, execute: timeoutWork)

            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    connection.send(content: packet, completion: .contentProcessed { sendErr in
                        if let sendErr {
                            gate.finish(.failure(BJNPError.networkFailure(sendErr.localizedDescription)))
                            return
                        }
                        connection.receiveMessage { content, _, _, recvErr in
                            if let recvErr {
                                gate.finish(.failure(BJNPError.networkFailure(recvErr.localizedDescription)))
                            } else if let content, !content.isEmpty {
                                gate.finish(.success(content))
                            } else {
                                gate.finish(.failure(BJNPError.timeout))
                            }
                        }
                    })
                case .failed(let err):
                    gate.finish(.failure(BJNPError.networkFailure(err.localizedDescription)))
                default:
                    break
                }
            }
            connection.start(queue: queue)
        }
    }
}

private final class BJNPContinuationGate: @unchecked Sendable {
    private let lock = NSLock()
    private var finished = false
    private var timeoutWork: DispatchWorkItem?
    private let connection: NWConnection
    private let continuation: CheckedContinuation<Data, Error>

    init(connection: NWConnection, continuation: CheckedContinuation<Data, Error>) {
        self.connection = connection
        self.continuation = continuation
    }

    func attachTimeout(_ item: DispatchWorkItem) {
        lock.lock()
        if finished {
            lock.unlock()
            item.cancel()
            return
        }
        timeoutWork = item
        lock.unlock()
    }

    func finish(_ result: Result<Data, Error>) {
        lock.lock()
        guard !finished else {
            lock.unlock()
            return
        }
        finished = true
        let work = timeoutWork
        timeoutWork = nil
        lock.unlock()
        work?.cancel()
        connection.stateUpdateHandler = nil
        connection.cancel()
        continuation.resume(with: result)
    }
}
