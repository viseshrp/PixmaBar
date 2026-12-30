import Foundation
import Security

/// Owner-only (`0600`) local credential vault storing Canon Remote UI `ADMIN` passwords and Google Drive
/// OAuth credentials/tokens without triggering macOS Login Keychain password prompts on ad-hoc signed rebuilds.
///
/// Why not legacy macOS Login Keychain for ad-hoc signed apps?
/// Ad-hoc signed macOS apps (`codesign --sign -`) get a new `cdhash` on every build/release. macOS binds
/// legacy Keychain item ACLs to that `cdhash`, causing repeated password prompts on every launch after an
/// update even if the user clicked "Always Allow". Storing secrets in an owner-only (`0600`) file inside
/// `~/Library/Application Support/PixmaBar/` (under FileVault + POSIX user isolation, matching `gh`, `gcloud`,
/// `aws`, and `rclone`) eliminates prompts permanently across upgrades.
public enum KeychainStore {
    public static let defaultService = "com.pixmabar.canon-rui-admin"

    /// Injectable, thread-safe, `0600` file-backed credential vault (also used directly in offline unit tests).
    public final class LocalVault: @unchecked Sendable {
        private struct Envelope: Codable {
            var version: Int = 1
            var entries: [String: String] = [:]
        }

        public let fileURL: URL
        private let lock = NSLock()

        public init(fileURL: URL) {
            self.fileURL = fileURL
        }

        public static func defaultVaultURL() -> URL {
            let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
            return base
                .appendingPathComponent("PixmaBar", isDirectory: true)
                .appendingPathComponent("credentials.json")
        }

        private static func entryKey(service: String, account: String) -> String {
            "\(service)::\(account)"
        }

        public func saveData(_ data: Data, account: String, service: String) -> Bool {
            lock.withLock {
                var envelope = loadEnvelopeUnlocked()
                envelope.entries[Self.entryKey(service: service, account: account)] = data.base64EncodedString()
                return writeEnvelopeUnlocked(envelope)
            }
        }

        public func loadData(account: String, service: String) -> Data? {
            lock.withLock {
                let envelope = loadEnvelopeUnlocked()
                guard let b64 = envelope.entries[Self.entryKey(service: service, account: account)] else {
                    return nil
                }
                return Data(base64Encoded: b64)
            }
        }

        public func deleteData(account: String, service: String) {
            lock.withLock {
                var envelope = loadEnvelopeUnlocked()
                let key = Self.entryKey(service: service, account: account)
                guard envelope.entries.removeValue(forKey: key) != nil else { return }
                _ = writeEnvelopeUnlocked(envelope)
            }
        }

        public func savePassword(_ password: String, account: String, service: String) -> Bool {
            saveData(Data(password.utf8), account: account, service: service)
        }

        public func loadPassword(account: String, service: String) -> String? {
            guard let data = loadData(account: account, service: service) else { return nil }
            return String(data: data, encoding: .utf8)
        }

        private func loadEnvelopeUnlocked() -> Envelope {
            guard let data = try? Data(contentsOf: fileURL),
                  let decoded = try? JSONDecoder().decode(Envelope.self, from: data) else {
                return Envelope()
            }
            return decoded
        }

        private func writeEnvelopeUnlocked(_ envelope: Envelope) -> Bool {
            let fm = FileManager.default
            let dir = fileURL.deletingLastPathComponent()
            do {
                try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)

                let encoder = JSONEncoder()
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                let payload = try encoder.encode(envelope)

                // Create temp file directly with 0600 permissions before writing bytes, then atomically replace.
                let tmpURL = dir.appendingPathComponent(".credentials.\(UUID().uuidString).tmp")
                defer { try? fm.removeItem(at: tmpURL) }

                guard fm.createFile(
                    atPath: tmpURL.path,
                    contents: payload,
                    attributes: [.posixPermissions: 0o600]
                ) else {
                    return false
                }
                try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: tmpURL.path)

                if fm.fileExists(atPath: fileURL.path) {
                    _ = try fm.replaceItemAt(fileURL, withItemAt: tmpURL)
                } else {
                    try fm.moveItem(at: tmpURL, to: fileURL)
                }
                try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
                return true
            } catch {
                return false
            }
        }
    }

    private static let sharedVault = LocalVault(fileURL: LocalVault.defaultVaultURL())

    public static var vaultFileURL: URL {
        sharedVault.fileURL
    }

    public static func savePassword(_ password: String, account: String, service: String = defaultService) -> Bool {
        sharedVault.savePassword(password, account: account, service: service)
    }

    public static func loadPassword(account: String, service: String = defaultService) -> String? {
        sharedVault.loadPassword(account: account, service: service)
    }

    public static func deletePassword(account: String, service: String = defaultService) {
        sharedVault.deleteData(account: account, service: service)
        deleteLegacyKeychainItem(account: account, service: service)
    }

    public static func saveData(_ data: Data, account: String, service: String = defaultService) -> Bool {
        sharedVault.saveData(data, account: account, service: service)
    }

    public static func loadData(account: String, service: String = defaultService) -> Data? {
        sharedVault.loadData(account: account, service: service)
    }

    public static func deleteData(account: String, service: String = defaultService) {
        sharedVault.deleteData(account: account, service: service)
        deleteLegacyKeychainItem(account: account, service: service)
    }

    // MARK: - Opt-In Legacy macOS Keychain Migration (NEVER called automatically on startup)

    /// Metadata-only check (`kSecReturnAttributes` without `kSecReturnData`) that detects whether a legacy
    /// macOS Login Keychain entry exists WITHOUT triggering any Keychain password prompt.
    public static func hasLegacyKeychainItem(account: String, service: String = defaultService) -> Bool {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account,
            kSecReturnAttributes: true,
            kSecMatchLimit: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        return SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess
    }

    /// Explicitly migrates an existing legacy macOS Login Keychain item into the `0600` local vault when
    /// triggered by the user, and optionally removes the legacy Keychain item afterward so prompts stop forever.
    @discardableResult
    public static func migrateLegacyKeychainItem(
        account: String,
        service: String = defaultService,
        removeAfterMigration: Bool = true
    ) -> Bool {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account,
            kSecReturnData: true,
            kSecMatchLimit: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else {
            return false
        }
        guard sharedVault.saveData(data, account: account, service: service) else {
            return false
        }
        if removeAfterMigration {
            deleteLegacyKeychainItem(account: account, service: service)
        }
        return true
    }

    /// Removes a legacy macOS Login Keychain item silently (does not prompt).
    public static func deleteLegacyKeychainItem(account: String, service: String = defaultService) {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account,
        ]
        SecItemDelete(query as CFDictionary)
    }
}
