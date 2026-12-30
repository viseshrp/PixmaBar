import Foundation
import CryptoKit
import Network
import Security

// MARK: - Google Drive OAuth & File Models

public struct GoogleDriveOAuthClientConfig: Sendable, Codable, Hashable {
    public var clientID: String
    public var clientSecret: String
    public var projectID: String?

    public init(clientID: String, clientSecret: String = "", projectID: String? = nil) {
        self.clientID = clientID.trimmingCharacters(in: .whitespacesAndNewlines)
        self.clientSecret = clientSecret.trimmingCharacters(in: .whitespacesAndNewlines)
        self.projectID = projectID?.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public var isValid: Bool {
        !clientID.isEmpty
    }

    /// Parses a downloaded Google Cloud Console `client_secret_*.json` (both `installed` Desktop and `web` schemas).
    public static func parseClientSecretJSON(_ data: Data) throws -> GoogleDriveOAuthClientConfig {
        struct Inner: Decodable {
            let client_id: String?
            let client_secret: String?
            let project_id: String?
        }
        struct Wrapper: Decodable {
            let installed: Inner?
            let web: Inner?
            let client_id: String?
            let client_secret: String?
            let project_id: String?
        }

        let decoded: Wrapper
        do {
            decoded = try JSONDecoder().decode(Wrapper.self, from: data)
        } catch {
            throw GoogleDriveError.invalidClientSecretJSON("File is not valid JSON (\(error.localizedDescription)).")
        }

        let inner = decoded.installed ?? decoded.web
        let cid = (inner?.client_id ?? decoded.client_id ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let secret = (inner?.client_secret ?? decoded.client_secret ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let proj = inner?.project_id ?? decoded.project_id

        guard !cid.isEmpty else {
            throw GoogleDriveError.invalidClientSecretJSON("JSON does not contain an OAuth `client_id` under `installed` or `web`.")
        }
        return GoogleDriveOAuthClientConfig(clientID: cid, clientSecret: secret, projectID: proj)
    }
}

public struct GoogleDriveTokenBundle: Sendable, Codable, Hashable {
    public var accessToken: String
    public var refreshToken: String?
    public var expiresAt: Date
    public var accountEmail: String?
    public var grantedScopes: [String]?

    public init(
        accessToken: String,
        refreshToken: String?,
        expiresAt: Date,
        accountEmail: String? = nil,
        grantedScopes: [String]? = nil
    ) {
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.expiresAt = expiresAt
        self.accountEmail = accountEmail
        self.grantedScopes = grantedScopes
    }

    public var isExpired: Bool {
        Date().addingTimeInterval(60) >= expiresAt
    }

    /// True when the token includes full `drive` scope, enabling uploads into any existing Drive folder.
    public var hasFullDriveScope: Bool {
        grantedScopes?.contains("https://www.googleapis.com/auth/drive") == true
    }
}

public struct GoogleDriveFolder: Identifiable, Sendable, Codable, Hashable {
    public let id: String
    public let name: String
    public let parents: [String]?

    public static let myDriveRoot = GoogleDriveFolder(id: "root", name: "My Drive", parents: nil)

    public init(id: String, name: String, parents: [String]? = nil) {
        self.id = id
        self.name = name
        self.parents = parents
    }
}

public struct GoogleDriveUploadResult: Sendable, Hashable {
    public let fileID: String
    public let name: String
    public let mimeType: String
    public let webViewLink: URL?
    public let sizeBytes: Int

    public init(fileID: String, name: String, mimeType: String, webViewLink: URL?, sizeBytes: Int) {
        self.fileID = fileID
        self.name = name
        self.mimeType = mimeType
        self.webViewLink = webViewLink
        self.sizeBytes = sizeBytes
    }
}

public enum GoogleDriveError: LocalizedError, Sendable {
    case missingClientCredentials
    case invalidClientSecretJSON(String)
    case notSignedIn
    case oauthStartFailed(String)
    case oauthDenied(String)
    case oauthTimeout
    case oauthStateMismatch
    case tokenExchangeFailed(String)
    case apiError(Int, String)
    case invalidResponse

    public var errorDescription: String? {
        switch self {
        case .missingClientCredentials:
            return "Google Drive OAuth Client ID is not configured yet. Import your Google Cloud client_secret.json or enter a Client ID first."
        case .invalidClientSecretJSON(let detail):
            return "Invalid Google OAuth JSON: \(detail)"
        case .notSignedIn:
            return "Not signed in to Google Drive. Click Sign in with Google first."
        case .oauthStartFailed(let detail):
            return "Could not start local OAuth callback listener: \(detail)"
        case .oauthDenied(let reason):
            return "Google sign-in was canceled or denied (\(reason))."
        case .oauthTimeout:
            return "Timed out waiting for Google sign-in in your browser. Please try again."
        case .oauthStateMismatch:
            return "OAuth security state mismatch. Please retry signing in."
        case .tokenExchangeFailed(let detail):
            return "Google OAuth token exchange failed: \(detail)"
        case .apiError(let code, let detail):
            return "Google Drive API error (HTTP \(code)): \(detail)"
        case .invalidResponse:
            return "Unexpected response from Google Drive API."
        }
    }
}

// MARK: - Keychain Persistence for Google Drive Credentials & Tokens

public protocol GoogleDriveCredentialBackend: Sendable {
    func saveClientConfig(_ config: GoogleDriveOAuthClientConfig) -> Bool
    func loadClientConfig() -> GoogleDriveOAuthClientConfig?
    func deleteClientConfig()
    func saveTokenBundle(_ bundle: GoogleDriveTokenBundle) -> Bool
    func loadTokenBundle() -> GoogleDriveTokenBundle?
    func deleteTokenBundle()
}

public struct KeychainGoogleDriveBackend: GoogleDriveCredentialBackend {
    public let service: String

    public init(service: String = GoogleDriveCredentialStore.keychainService) {
        self.service = service
    }

    public func saveClientConfig(_ config: GoogleDriveOAuthClientConfig) -> Bool {
        guard let data = try? JSONEncoder().encode(config) else { return false }
        return KeychainStore.saveData(data, account: "oauth-client-config", service: service)
    }

    public func loadClientConfig() -> GoogleDriveOAuthClientConfig? {
        guard let data = KeychainStore.loadData(account: "oauth-client-config", service: service) else {
            return nil
        }
        return try? JSONDecoder().decode(GoogleDriveOAuthClientConfig.self, from: data)
    }

    public func deleteClientConfig() {
        KeychainStore.deleteData(account: "oauth-client-config", service: service)
    }

    public func saveTokenBundle(_ bundle: GoogleDriveTokenBundle) -> Bool {
        guard let data = try? JSONEncoder().encode(bundle) else { return false }
        return KeychainStore.saveData(data, account: "oauth-tokens", service: service)
    }

    public func loadTokenBundle() -> GoogleDriveTokenBundle? {
        guard let data = KeychainStore.loadData(account: "oauth-tokens", service: service) else {
            return nil
        }
        return try? JSONDecoder().decode(GoogleDriveTokenBundle.self, from: data)
    }

    public func deleteTokenBundle() {
        KeychainStore.deleteData(account: "oauth-tokens", service: service)
    }
}

public enum GoogleDriveCredentialStore {
    public static let keychainService = "com.pixmabar.google-drive"
    private static let defaultBackend = KeychainGoogleDriveBackend(service: keychainService)

    @discardableResult
    public static func saveClientConfig(_ config: GoogleDriveOAuthClientConfig) -> Bool {
        defaultBackend.saveClientConfig(config)
    }

    public static func loadClientConfig() -> GoogleDriveOAuthClientConfig? {
        defaultBackend.loadClientConfig()
    }

    public static func deleteClientConfig() {
        defaultBackend.deleteClientConfig()
    }

    @discardableResult
    public static func saveTokenBundle(_ bundle: GoogleDriveTokenBundle) -> Bool {
        defaultBackend.saveTokenBundle(bundle)
    }

    public static func loadTokenBundle() -> GoogleDriveTokenBundle? {
        defaultBackend.loadTokenBundle()
    }

    public static func deleteTokenBundle() {
        defaultBackend.deleteTokenBundle()
    }
}

// MARK: - Native OAuth 2.0 PKCE + Google Drive REST API v3 Client

public actor GoogleDriveClient {
    public static let oauthScopes: [String] = [
        "https://www.googleapis.com/auth/drive",
        "https://www.googleapis.com/auth/userinfo.email",
    ]

    private let session: URLSession
    private let store: any GoogleDriveCredentialBackend

    public init(
        session: URLSession = .shared,
        credentialStore: any GoogleDriveCredentialBackend = KeychainGoogleDriveBackend()
    ) {
        self.session = session
        self.store = credentialStore
    }

    // MARK: PKCE & OAuth URL Helpers (Pure, Unit-Testable)

    public static func base64URLEncode(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    public static func generatePKCE() -> (verifier: String, challenge: String) {
        var bytes = [UInt8](repeating: 0, count: 32)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        if status != errSecSuccess {
            for i in bytes.indices { bytes[i] = UInt8.random(in: 0...255) }
        }
        let verifier = base64URLEncode(Data(bytes))
        let digest = SHA256.hash(data: Data(verifier.utf8))
        let challenge = base64URLEncode(Data(digest))
        return (verifier, challenge)
    }

    public static func buildAuthorizationURL(
        clientID: String,
        redirectURI: String,
        state: String,
        codeChallenge: String,
        scopes: [String] = oauthScopes
    ) -> URL {
        var comps = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")!
        comps.queryItems = [
            URLQueryItem(name: "client_id", value: clientID),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "scope", value: scopes.joined(separator: " ")),
            URLQueryItem(name: "access_type", value: "offline"),
            URLQueryItem(name: "prompt", value: "consent"),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "code_challenge", value: codeChallenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
        ]
        return comps.url!
    }

    public static func parseLoopbackCallback(
        httpRequestText: String
    ) -> (code: String?, state: String?, error: String?) {
        guard let firstLine = httpRequestText.split(whereSeparator: \.isNewline).first else {
            return (nil, nil, "empty_request")
        }
        let parts = firstLine.split(separator: " ")
        guard parts.count >= 2 else {
            return (nil, nil, "malformed_request")
        }
        let target = String(parts[1])
        guard let comps = URLComponents(string: "http://127.0.0.1\(target)") else {
            return (nil, nil, "invalid_url")
        }
        let items = comps.queryItems ?? []
        let code = items.first(where: { $0.name == "code" })?.value
        let state = items.first(where: { $0.name == "state" })?.value
        let err = items.first(where: { $0.name == "error" })?.value
        return (code, state, err)
    }

    public static func mimeType(for format: ScanExportFormat) -> String {
        switch format {
        case .pdf: return "application/pdf"
        case .jpeg: return "image/jpeg"
        case .png: return "image/png"
        case .tiff: return "image/tiff"
        }
    }

    // MARK: Interactive Loopback Sign-In

    /// Starts an ephemeral `127.0.0.1` loopback HTTP callback server, invokes `openAuthURL` so the user's
    /// default browser opens Google's OAuth 2.0 consent page, exchanges the PKCE code for access + refresh
    /// tokens, fetches the user's email, and saves the token bundle in macOS Keychain.
    public func signIn(
        using config: GoogleDriveOAuthClientConfig? = nil,
        timeoutSeconds: TimeInterval = 180,
        openAuthURL: @Sendable @escaping (URL) async -> Void
    ) async throws -> GoogleDriveTokenBundle {
        guard let activeConfig = config ?? store.loadClientConfig(), activeConfig.isValid else {
            throw GoogleDriveError.missingClientCredentials
        }

        let pkce = Self.generatePKCE()
        let state = UUID().uuidString.replacingOccurrences(of: "-", with: "")

        let server = LoopbackOAuthServer()
        let port = try await server.start()
        let redirectURI = "http://127.0.0.1:\(port)/callback"
        let authURL = Self.buildAuthorizationURL(
            clientID: activeConfig.clientID,
            redirectURI: redirectURI,
            state: state,
            codeChallenge: pkce.challenge
        )

        await openAuthURL(authURL)

        let callback: (code: String?, state: String?, error: String?)
        do {
            callback = try await server.waitForCallback(timeoutSeconds: timeoutSeconds)
        } catch {
            server.stop()
            throw error
        }
        server.stop()

        if let err = callback.error {
            throw GoogleDriveError.oauthDenied(err)
        }
        guard callback.state == state else {
            throw GoogleDriveError.oauthStateMismatch
        }
        guard let code = callback.code, !code.isEmpty else {
            throw GoogleDriveError.oauthDenied("missing authorization code")
        }

        var bundle = try await exchangeAuthorizationCode(
            code: code,
            codeVerifier: pkce.verifier,
            redirectURI: redirectURI,
            config: activeConfig
        )
        if let email = try? await fetchAccountEmail(accessToken: bundle.accessToken) {
            bundle.accountEmail = email
        }
        _ = store.saveTokenBundle(bundle)
        return bundle
    }

    public func signOut() {
        store.deleteTokenBundle()
    }

    // MARK: Token Exchange & Auto-Refresh

    private func exchangeAuthorizationCode(
        code: String,
        codeVerifier: String,
        redirectURI: String,
        config: GoogleDriveOAuthClientConfig
    ) async throws -> GoogleDriveTokenBundle {
        var params: [(String, String)] = [
            ("client_id", config.clientID),
            ("code", code),
            ("code_verifier", codeVerifier),
            ("grant_type", "authorization_code"),
            ("redirect_uri", redirectURI),
        ]
        if !config.clientSecret.isEmpty {
            params.append(("client_secret", config.clientSecret))
        }
        return try await postTokenRequest(params: params, existingRefreshToken: nil, existingEmail: nil)
    }

    private func refreshTokens(
        existing: GoogleDriveTokenBundle,
        config: GoogleDriveOAuthClientConfig
    ) async throws -> GoogleDriveTokenBundle {
        guard let refreshToken = existing.refreshToken, !refreshToken.isEmpty else {
            throw GoogleDriveError.notSignedIn
        }
        var params: [(String, String)] = [
            ("client_id", config.clientID),
            ("refresh_token", refreshToken),
            ("grant_type", "refresh_token"),
        ]
        if !config.clientSecret.isEmpty {
            params.append(("client_secret", config.clientSecret))
        }
        let refreshed = try await postTokenRequest(
            params: params,
            existingRefreshToken: refreshToken,
            existingEmail: existing.accountEmail,
            existingScopes: existing.grantedScopes
        )
        _ = store.saveTokenBundle(refreshed)
        return refreshed
    }

    private func postTokenRequest(
        params: [(String, String)],
        existingRefreshToken: String?,
        existingEmail: String?,
        existingScopes: [String]? = nil
    ) async throws -> GoogleDriveTokenBundle {
        var req = URLRequest(url: URL(string: "https://oauth2.googleapis.com/token")!)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var comps = URLComponents()
        comps.queryItems = params.map { URLQueryItem(name: $0.0, value: $0.1) }
        req.httpBody = Data((comps.percentEncodedQuery ?? "").utf8)

        let (data, resp) = try await session.data(for: req)
        guard let http = resp as? HTTPURLResponse else {
            throw GoogleDriveError.invalidResponse
        }

        struct TokenResponse: Decodable {
            let access_token: String?
            let refresh_token: String?
            let expires_in: Double?
            let scope: String?
            let error: String?
            let error_description: String?
        }

        let decoded = try? JSONDecoder().decode(TokenResponse.self, from: data)
        guard (200..<300).contains(http.statusCode),
              let access = decoded?.access_token, !access.isEmpty else {
            let msg = decoded?.error_description ?? decoded?.error ?? String(data: data, encoding: .utf8) ?? "HTTP \(http.statusCode)"
            throw GoogleDriveError.tokenExchangeFailed(msg)
        }

        let expiresIn = decoded?.expires_in ?? 3600
        let parsedScopes = decoded?.scope?
            .split(whereSeparator: \.isWhitespace)
            .map(String.init)
        return GoogleDriveTokenBundle(
            accessToken: access,
            refreshToken: decoded?.refresh_token ?? existingRefreshToken,
            expiresAt: Date().addingTimeInterval(expiresIn),
            accountEmail: existingEmail,
            grantedScopes: (parsedScopes?.isEmpty == false) ? parsedScopes : existingScopes
        )
    }

    private func validAccessToken(forceRefresh: Bool = false) async throws -> String {
        guard let config = store.loadClientConfig(), config.isValid else {
            throw GoogleDriveError.missingClientCredentials
        }
        guard let bundle = store.loadTokenBundle() else {
            throw GoogleDriveError.notSignedIn
        }
        if !forceRefresh && !bundle.isExpired {
            return bundle.accessToken
        }
        let refreshed = try await refreshTokens(existing: bundle, config: config)
        return refreshed.accessToken
    }

    private func fetchAccountEmail(accessToken: String) async throws -> String? {
        var req = URLRequest(url: URL(string: "https://www.googleapis.com/oauth2/v2/userinfo")!)
        req.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        let (data, resp) = try await session.data(for: req)
        guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            return nil
        }
        struct UserInfo: Decodable { let email: String? }
        return try? JSONDecoder().decode(UserInfo.self, from: data).email
    }

    // MARK: Drive v3 Folders & Resumable Upload

    public func listFolders() async throws -> [GoogleDriveFolder] {
        let token = try await validAccessToken()
        do {
            return try await fetchFolders(accessToken: token)
        } catch GoogleDriveError.apiError(401, _) {
            let fresh = try await validAccessToken(forceRefresh: true)
            return try await fetchFolders(accessToken: fresh)
        }
    }

    /// Lists immediate child folders inside `parentID` (use `"root"` for My Drive root).
    public func listChildFolders(in parentID: String) async throws -> [GoogleDriveFolder] {
        let token = try await validAccessToken()
        do {
            return try await queryFolders(
                query: "mimeType='application/vnd.google-apps.folder' and '\(Self.escapeDriveQuery(parentID))' in parents and trashed=false",
                orderBy: "name",
                pageSize: 100,
                accessToken: token
            )
        } catch GoogleDriveError.apiError(401, _) {
            let fresh = try await validAccessToken(forceRefresh: true)
            return try await queryFolders(
                query: "mimeType='application/vnd.google-apps.folder' and '\(Self.escapeDriveQuery(parentID))' in parents and trashed=false",
                orderBy: "name",
                pageSize: 100,
                accessToken: fresh
            )
        }
    }

    /// Searches all non-trashed folders across Google Drive matching `searchText`.
    public func searchFolders(matching searchText: String) async throws -> [GoogleDriveFolder] {
        let trimmed = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return try await listChildFolders(in: "root") }
        let escaped = Self.escapeDriveQuery(trimmed)
        let q = "mimeType='application/vnd.google-apps.folder' and name contains '\(escaped)' and trashed=false"
        let token = try await validAccessToken()
        do {
            return try await queryFolders(query: q, orderBy: "modifiedTime desc,name", pageSize: 50, accessToken: token)
        } catch GoogleDriveError.apiError(401, _) {
            let fresh = try await validAccessToken(forceRefresh: true)
            return try await queryFolders(query: q, orderBy: "modifiedTime desc,name", pageSize: 50, accessToken: fresh)
        }
    }

    private static func escapeDriveQuery(_ raw: String) -> String {
        raw.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "'", with: "\\'")
    }

    private func queryFolders(
        query: String,
        orderBy: String,
        pageSize: Int,
        accessToken: String
    ) async throws -> [GoogleDriveFolder] {
        var comps = URLComponents(string: "https://www.googleapis.com/drive/v3/files")!
        comps.queryItems = [
            URLQueryItem(name: "q", value: query),
            URLQueryItem(name: "fields", value: "files(id,name,parents)"),
            URLQueryItem(name: "orderBy", value: orderBy),
            URLQueryItem(name: "pageSize", value: "\(pageSize)"),
            URLQueryItem(name: "spaces", value: "drive"),
            URLQueryItem(name: "includeItemsFromAllDrives", value: "true"),
            URLQueryItem(name: "supportsAllDrives", value: "true"),
        ]
        var req = URLRequest(url: comps.url!)
        req.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")

        let (data, resp) = try await session.data(for: req)
        guard let http = resp as? HTTPURLResponse else { throw GoogleDriveError.invalidResponse }
        guard (200..<300).contains(http.statusCode) else {
            throw GoogleDriveError.apiError(http.statusCode, parseAPIError(data))
        }

        struct FilesList: Decodable { let files: [GoogleDriveFolder]? }
        return (try? JSONDecoder().decode(FilesList.self, from: data).files) ?? []
    }

    private func fetchFolders(accessToken: String) async throws -> [GoogleDriveFolder] {
        let remote = try await queryFolders(
            query: "mimeType='application/vnd.google-apps.folder' and trashed=false",
            orderBy: "modifiedTime desc,name",
            pageSize: 60,
            accessToken: accessToken
        )

        // Keep My Drive root first, followed by PixmaBar Scans (if it exists), then recent folders
        var ordered: [GoogleDriveFolder] = [.myDriveRoot]
        var remaining: [GoogleDriveFolder] = []
        for f in remote {
            if f.name.caseInsensitiveCompare("PixmaBar Scans") == .orderedSame {
                ordered.append(f)
            } else {
                remaining.append(f)
            }
        }
        ordered.append(contentsOf: remaining)
        return ordered
    }

    public func findOrCreateFolder(named rawName: String, parentID: String? = nil) async throws -> GoogleDriveFolder {
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return .myDriveRoot }

        let token = try await validAccessToken()
        do {
            return try await findOrCreateFolderInternal(name: name, parentID: parentID, accessToken: token)
        } catch GoogleDriveError.apiError(401, _) {
            let fresh = try await validAccessToken(forceRefresh: true)
            return try await findOrCreateFolderInternal(name: name, parentID: parentID, accessToken: fresh)
        }
    }

    private func findOrCreateFolderInternal(name: String, parentID: String?, accessToken: String) async throws -> GoogleDriveFolder {
        let escaped = name.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "'", with: "\\'")
        var q = "mimeType='application/vnd.google-apps.folder' and name='\(escaped)' and trashed=false"
        if let pid = parentID, !pid.isEmpty, pid != "root" {
            q += " and '\(pid)' in parents"
        }
        var comps = URLComponents(string: "https://www.googleapis.com/drive/v3/files")!
        comps.queryItems = [
            URLQueryItem(name: "q", value: q),
            URLQueryItem(name: "fields", value: "files(id,name)"),
            URLQueryItem(name: "pageSize", value: "1"),
            URLQueryItem(name: "spaces", value: "drive"),
        ]
        var searchReq = URLRequest(url: comps.url!)
        searchReq.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        let (searchData, searchResp) = try await session.data(for: searchReq)
        if let http = searchResp as? HTTPURLResponse, (200..<300).contains(http.statusCode) {
            struct FilesList: Decodable { let files: [GoogleDriveFolder]? }
            if let existing = try? JSONDecoder().decode(FilesList.self, from: searchData).files?.first {
                return existing
            }
        } else if let http = searchResp as? HTTPURLResponse, http.statusCode == 401 {
            throw GoogleDriveError.apiError(401, parseAPIError(searchData))
        }

        // Create folder
        var createReq = URLRequest(url: URL(string: "https://www.googleapis.com/drive/v3/files?fields=id,name,parents&supportsAllDrives=true")!)
        createReq.httpMethod = "POST"
        createReq.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        createReq.setValue("application/json; charset=UTF-8", forHTTPHeaderField: "Content-Type")
        var body: [String: Any] = [
            "name": name,
            "mimeType": "application/vnd.google-apps.folder",
        ]
        if let pid = parentID, !pid.isEmpty, pid != "root" {
            body["parents"] = [pid]
        }
        createReq.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (createData, createResp) = try await session.data(for: createReq)
        guard let http = createResp as? HTTPURLResponse else { throw GoogleDriveError.invalidResponse }
        guard (200..<300).contains(http.statusCode) else {
            throw GoogleDriveError.apiError(http.statusCode, parseAPIError(createData))
        }
        guard let folder = try? JSONDecoder().decode(GoogleDriveFolder.self, from: createData) else {
            throw GoogleDriveError.invalidResponse
        }
        return folder
    }

    /// Uploads a binary document/image to Google Drive using Drive v3 Resumable Upload (`uploadType=resumable`),
    /// supporting arbitrarily large high-DPI scans with automatic 401 token refresh retry.
    public func uploadFile(
        data: Data,
        fileName: String,
        mimeType: String,
        folderID: String? = nil
    ) async throws -> GoogleDriveUploadResult {
        let token = try await validAccessToken()
        do {
            return try await performResumableUpload(
                data: data,
                fileName: fileName,
                mimeType: mimeType,
                folderID: folderID,
                accessToken: token
            )
        } catch GoogleDriveError.apiError(401, _) {
            let fresh = try await validAccessToken(forceRefresh: true)
            return try await performResumableUpload(
                data: data,
                fileName: fileName,
                mimeType: mimeType,
                folderID: folderID,
                accessToken: fresh
            )
        }
    }

    private func performResumableUpload(
        data: Data,
        fileName: String,
        mimeType: String,
        folderID: String?,
        accessToken: String
    ) async throws -> GoogleDriveUploadResult {
        // Step 1: Initiate resumable upload session
        var initReq = URLRequest(
            url: URL(string: "https://www.googleapis.com/upload/drive/v3/files?uploadType=resumable&supportsAllDrives=true&fields=id,name,mimeType,webViewLink,size")!
        )
        initReq.httpMethod = "POST"
        initReq.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        initReq.setValue("application/json; charset=UTF-8", forHTTPHeaderField: "Content-Type")
        initReq.setValue(mimeType, forHTTPHeaderField: "X-Upload-Content-Type")
        initReq.setValue("\(data.count)", forHTTPHeaderField: "X-Upload-Content-Length")

        var meta: [String: Any] = ["name": fileName]
        if let fid = folderID, !fid.isEmpty, fid != "root" {
            meta["parents"] = [fid]
        }
        initReq.httpBody = try JSONSerialization.data(withJSONObject: meta)

        let (initData, initResp) = try await session.data(for: initReq)
        guard let initHTTP = initResp as? HTTPURLResponse else {
            throw GoogleDriveError.invalidResponse
        }
        guard (200..<300).contains(initHTTP.statusCode) else {
            throw GoogleDriveError.apiError(initHTTP.statusCode, parseAPIError(initData))
        }
        guard let locStr = initHTTP.value(forHTTPHeaderField: "Location"),
              let uploadURL = URL(string: locStr) else {
            throw GoogleDriveError.invalidResponse
        }

        // Step 2: Upload raw binary file contents
        var putReq = URLRequest(url: uploadURL)
        putReq.httpMethod = "PUT"
        putReq.setValue(mimeType, forHTTPHeaderField: "Content-Type")
        putReq.setValue("\(data.count)", forHTTPHeaderField: "Content-Length")
        putReq.httpBody = data

        let (putData, putResp) = try await session.data(for: putReq)
        guard let putHTTP = putResp as? HTTPURLResponse else {
            throw GoogleDriveError.invalidResponse
        }
        guard (200..<300).contains(putHTTP.statusCode) else {
            throw GoogleDriveError.apiError(putHTTP.statusCode, parseAPIError(putData))
        }

        struct FileResponse: Decodable {
            let id: String
            let name: String
            let mimeType: String?
            let webViewLink: String?
            let size: String?
        }
        guard let decoded = try? JSONDecoder().decode(FileResponse.self, from: putData) else {
            throw GoogleDriveError.invalidResponse
        }
        return GoogleDriveUploadResult(
            fileID: decoded.id,
            name: decoded.name,
            mimeType: decoded.mimeType ?? mimeType,
            webViewLink: decoded.webViewLink.flatMap(URL.init(string:)) ?? URL(string: "https://drive.google.com/file/d/\(decoded.id)/view"),
            sizeBytes: Int(decoded.size ?? "") ?? data.count
        )
    }

    private func parseAPIError(_ data: Data) -> String {
        struct ErrBody: Decodable {
            struct Inner: Decodable { let message: String? }
            let error: Inner?
        }
        if let msg = try? JSONDecoder().decode(ErrBody.self, from: data).error?.message, !msg.isEmpty {
            return msg
        }
        return String(data: data, encoding: .utf8)?.prefix(200).description ?? "Unknown error"
    }
}

// MARK: - Ephemeral 127.0.0.1 Loopback HTTP Server for Official Google Desktop OAuth

private final class LoopbackOAuthServer: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.pixmabar.google-oauth-loopback")
    private let lock = NSLock()
    private var listener: NWListener?
    private var startResumed = false
    private var callbackContinuation: CheckedContinuation<(code: String?, state: String?, error: String?), Error>?
    private var pendingCallback: (code: String?, state: String?, error: String?)?
    private var finished = false

    func start() async throws -> UInt16 {
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: .any)
        let nwListener = try NWListener(using: params)

        return try await withCheckedThrowingContinuation { cont in
            nwListener.stateUpdateHandler = { [weak self] state in
                guard let self else { return }
                let shouldHandle = self.lock.withLock { () -> Bool in
                    guard !self.startResumed else { return false }
                    switch state {
                    case .ready where nwListener.port?.rawValue != nil:
                        self.startResumed = true
                        self.listener = nwListener
                        return true
                    case .failed, .cancelled:
                        self.startResumed = true
                        return true
                    default:
                        return false
                    }
                }
                guard shouldHandle else { return }
                switch state {
                case .ready:
                    if let port = nwListener.port?.rawValue {
                        cont.resume(returning: port)
                    }
                case .failed(let err):
                    nwListener.cancel()
                    cont.resume(throwing: GoogleDriveError.oauthStartFailed(err.localizedDescription))
                case .cancelled:
                    cont.resume(throwing: GoogleDriveError.oauthStartFailed("listener canceled"))
                default:
                    break
                }
            }

            nwListener.newConnectionHandler = { [weak self] conn in
                self?.handleConnection(conn)
            }
            nwListener.start(queue: queue)
        }
    }

    func waitForCallback(timeoutSeconds: TimeInterval) async throws -> (code: String?, state: String?, error: String?) {
        let timeoutTask = Task {
            try? await Task.sleep(nanoseconds: UInt64(max(5, timeoutSeconds) * 1_000_000_000))
            self.finish(with: .failure(GoogleDriveError.oauthTimeout))
        }
        defer { timeoutTask.cancel() }

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { cont in
                lock.lock()
                if let already = pendingCallback {
                    pendingCallback = nil
                    finished = true
                    lock.unlock()
                    cont.resume(returning: already)
                    return
                }
                if finished {
                    lock.unlock()
                    cont.resume(throwing: GoogleDriveError.oauthTimeout)
                    return
                }
                callbackContinuation = cont
                lock.unlock()
            }
        } onCancel: {
            self.finish(with: .failure(CancellationError()))
            self.stop()
        }
    }

    func stop() {
        lock.lock()
        let l = listener
        listener = nil
        lock.unlock()
        l?.cancel()
    }

    private func handleConnection(_ conn: NWConnection) {
        conn.start(queue: queue)
        conn.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [weak self] data, _, _, _ in
            guard let self else {
                conn.cancel()
                return
            }
            let text = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
            let parsed = GoogleDriveClient.parseLoopbackCallback(httpRequestText: text)
            let isSuccess = (parsed.code != nil && parsed.error == nil)

            let html = isSuccess
                ? "<!doctype html><html><head><meta charset='utf-8'><title>PixmaBar Connected</title><style>body{font-family:-apple-system,sans-serif;display:flex;align-items:center;justify-content:center;min-height:100vh;margin:0;background:#111;color:#f5f5f7}.card{background:#1c1c1e;border:1px solid #333;border-radius:16px;padding:32px 36px;text-align:center;max-width:420px}h2{margin:0 0 8px}p{color:#a1a1a6;margin:0}</style></head><body><div class='card'><h2>✓ PixmaBar Connected</h2><p>Google Drive is now authorized. You can close this tab and return to PixmaBar.</p></div></body></html>"
                : "<!doctype html><html><head><meta charset='utf-8'><title>PixmaBar Sign-In</title><style>body{font-family:-apple-system,sans-serif;display:flex;align-items:center;justify-content:center;min-height:100vh;margin:0;background:#111;color:#f5f5f7}.card{background:#1c1c1e;border:1px solid #333;border-radius:16px;padding:32px 36px;text-align:center;max-width:420px}h2{margin:0 0 8px}p{color:#a1a1a6;margin:0}</style></head><body><div class='card'><h2>Google Sign-In Canceled</h2><p>You can close this tab and retry from PixmaBar.</p></div></body></html>"

            let response = "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(html.utf8.count)\r\nConnection: close\r\n\r\n\(html)"
            conn.send(content: Data(response.utf8), completion: .contentProcessed { _ in
                conn.cancel()
            })

            // Ignore stray browser /favicon.ico requests
            if text.hasPrefix("GET /favicon.ico") {
                return
            }
            self.finish(with: .success(parsed))
        }
    }

    private func finish(with result: Result<(code: String?, state: String?, error: String?), Error>) {
        lock.lock()
        guard !finished else {
            lock.unlock()
            return
        }
        if let cont = callbackContinuation {
            callbackContinuation = nil
            finished = true
            lock.unlock()
            cont.resume(with: result)
        } else if case .success(let val) = result {
            pendingCallback = val
            finished = true
            lock.unlock()
        } else {
            finished = true
            lock.unlock()
        }
    }
}
