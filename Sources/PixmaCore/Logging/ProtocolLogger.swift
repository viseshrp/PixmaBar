import Foundation

public enum ProtocolKind: String, Sendable, Codable, CaseIterable {
    case mdns = "mDNS"
    case ipp = "IPP"
    case ipps = "IPPS"
    case bjnp = "BJNP"
    case wsd = "WSD"
    case privet = "PRIVET"
    case http = "HTTP"
    case cups = "CUPS"
}

public struct ProtocolLogEntry: Identifiable, Sendable, Hashable {
    public let id: UUID
    public let timestamp: Date
    public let kind: ProtocolKind
    public let operation: String
    public let endpoint: String
    public let durationMs: Int
    public let statusText: String
    public let isError: Bool
    public let details: String

    public init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        kind: ProtocolKind,
        operation: String,
        endpoint: String,
        durationMs: Int,
        statusText: String,
        isError: Bool = false,
        details: String = ""
    ) {
        self.id = id
        self.timestamp = timestamp
        self.kind = kind
        self.operation = operation
        self.endpoint = endpoint
        self.durationMs = durationMs
        self.statusText = statusText
        self.isError = isError
        self.details = details
    }
}

public actor ProtocolLogStore {
    public static let shared = ProtocolLogStore()
    private var entries: [ProtocolLogEntry] = []
    private let maxEntries = 300
    private var listeners: [UUID: @Sendable ([ProtocolLogEntry]) -> Void] = [:]

    public init() {}

    public func record(
        kind: ProtocolKind,
        operation: String,
        endpoint: String,
        startTime: Date,
        statusText: String,
        isError: Bool = false,
        details: String = ""
    ) {
        let ms = max(0, Int(Date().timeIntervalSince(startTime) * 1000))
        let entry = ProtocolLogEntry(
            timestamp: Date(),
            kind: kind,
            operation: operation,
            endpoint: endpoint,
            durationMs: ms,
            statusText: statusText,
            isError: isError,
            details: details
        )
        entries.insert(entry, at: 0)
        if entries.count > maxEntries {
            entries.removeLast(entries.count - maxEntries)
        }
        guard !listeners.isEmpty else { return }
        let snapshot = entries
        for cb in listeners.values {
            cb(snapshot)
        }
    }

    public func allEntries() -> [ProtocolLogEntry] {
        entries
    }

    public func clear() {
        entries.removeAll()
        for cb in listeners.values {
            cb([])
        }
    }

    public func subscribe(_ handler: @escaping @Sendable ([ProtocolLogEntry]) -> Void) -> UUID {
        let id = UUID()
        listeners[id] = handler
        handler(entries)
        return id
    }

    public func unsubscribe(_ id: UUID) {
        listeners.removeValue(forKey: id)
    }
}
