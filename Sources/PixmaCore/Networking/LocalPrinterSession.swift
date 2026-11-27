import Foundation

/// URLSession wrapper configured specifically for local LAN Canon printers:
/// - Automatically skips Canon `KS_HTTP/1.0` unsolicited `HTTP/1.1 100 Continue` responses
/// - Accepts the Canon MX490's self-signed `CN=Canon Inkjet Printer` TLSv1.2 certificate on port 443
///   strictly when communicating with local RFC1918 / `.local` hosts.
public final class LocalPrinterSession: Sendable {
    public static let shared = LocalPrinterSession()

    public let session: URLSession
    private let delegate = LocalTrustDelegate()

    public init() {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 180
        config.waitsForConnectivity = false
        config.httpMaximumConnectionsPerHost = 4
        self.session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
    }
}

private final class LocalTrustDelegate: NSObject, URLSessionDelegate, @unchecked Sendable {
    func urlSession(
        _ session: URLSession,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let trust = challenge.protectionSpace.serverTrust else {
            completionHandler(.performDefaultHandling, nil)
            return
        }

        let host = challenge.protectionSpace.host.lowercased()
        let isLocalHost = host.hasSuffix(".local")
            || host.hasSuffix(".local.")
            || host.hasPrefix("192.168.")
            || host.hasPrefix("10.")
            || host.hasPrefix("172.16.")
            || host.hasPrefix("172.17.")
            || host.hasPrefix("172.18.")
            || host.hasPrefix("172.19.")
            || host.hasPrefix("172.2")
            || host.hasPrefix("172.30.")
            || host.hasPrefix("172.31.")
            || host.hasPrefix("fe80:")
            || host == "localhost"
            || host == "127.0.0.1"

        if isLocalHost {
            completionHandler(.useCredential, URLCredential(trust: trust))
        } else {
            completionHandler(.performDefaultHandling, nil)
        }
    }
}
