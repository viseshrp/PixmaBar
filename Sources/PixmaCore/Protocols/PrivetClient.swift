import Foundation

public struct PrivetInfo: Sendable, Codable, Hashable {
    public var version: String
    public var name: String
    public var manufacturer: String
    public var model: String
    public var firmware: String
    public var id: String
    public var deviceState: String
    public var serialNumber: String
    public var uptime: Int
    public var xPrivetToken: String
    public var rawJSON: String
}

public struct PrivetClient: Sendable {
    private let session: URLSession
    private let logger: ProtocolLogStore

    public init(session: URLSession = LocalPrinterSession.shared.session, logger: ProtocolLogStore = .shared) {
        self.session = session
        self.logger = logger
    }

    public func fetchInfo(printer: DiscoveredPrinter) async throws -> PrivetInfo {
        let url = URL(string: "http://\(printer.preferredAddress):\(printer.httpPort)/privet/info")!
        let start = Date()
        var req = URLRequest(url: url)
        req.setValue("\"\"", forHTTPHeaderField: "X-Privet-Token")
        req.timeoutInterval = 5

        let (data, resp) = try await session.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? -1
        let raw = String(data: data, encoding: .utf8) ?? ""
        await logger.record(
            kind: .privet, operation: "GET /privet/info", endpoint: url.absoluteString,
            startTime: start, statusText: "HTTP \(code)", isError: code != 200, details: "\(data.count) B"
        )
        guard code == 200, let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw IPPCodecError.httpError(code, "Invalid /privet/info response")
        }
        return PrivetInfo(
            version: json["version"] as? String ?? "1.0",
            name: json["name"] as? String ?? printer.name,
            manufacturer: json["manufacturer"] as? String ?? "Canon",
            model: json["model"] as? String ?? printer.model,
            firmware: json["firmware"] as? String ?? "",
            id: json["id"] as? String ?? "",
            deviceState: json["device_state"] as? String ?? "unknown",
            serialNumber: json["serial_number"] as? String ?? "",
            uptime: json["uptime"] as? Int ?? 0,
            xPrivetToken: json["x-privet-token"] as? String ?? "",
            rawJSON: raw
        )
    }

    public func fetchCapabilitiesJSON(printer: DiscoveredPrinter, token: String) async throws -> String {
        let url = URL(string: "http://\(printer.preferredAddress):\(printer.httpPort)/privet/capabilities")!
        let start = Date()
        var req = URLRequest(url: url)
        req.setValue(token, forHTTPHeaderField: "X-Privet-Token")
        req.timeoutInterval = 5

        let (data, resp) = try await session.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? -1
        await logger.record(
            kind: .privet, operation: "GET /privet/capabilities", endpoint: url.absoluteString,
            startTime: start, statusText: "HTTP \(code)", isError: code != 200, details: "\(data.count) B"
        )
        return String(data: data, encoding: .utf8) ?? ""
    }

    public func fetchPrinterIcon(printer: DiscoveredPrinter, large: Bool = true) async throws -> Data {
        let url = large ? printer.iconLargeURL : printer.iconSmallURL
        let start = Date()
        var req = URLRequest(url: url)
        req.timeoutInterval = 5
        let (data, resp) = try await session.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? -1
        await logger.record(
            kind: .http, operation: "GET \(url.path)", endpoint: url.absoluteString,
            startTime: start, statusText: "HTTP \(code)", isError: code != 200, details: "\(data.count) B"
        )
        guard code == 200, !data.isEmpty else {
            throw IPPCodecError.httpError(code, "Icon fetch failed")
        }
        return data
    }
}
