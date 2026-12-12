import CryptoKit
import Foundation
import LocalAuthentication
import Security

/// Only the ClipFlow vault's random key is stored in this Keychain item.
protocol HistoryKeyProvider: Sendable {
    func open(create: Bool, interactive: Bool) throws -> SymmetricKey
}

enum HistoryVaultError: Error { case locked, missingKey, invalidKey, damaged }

struct MacHistoryKeyProvider: HistoryKeyProvider {
    func open(create: Bool, interactive: Bool) throws -> SymmetricKey {
        let identity: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "app.clipflow.private-history.v1",
            kSecAttrAccount as String: "ClipFlow Private History"
        ]
        var query = identity
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        if !interactive {
            let context = LAContext()
            context.interactionNotAllowed = true
            query[kSecUseAuthenticationContext as String] = context
        }
        var object: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &object)
        if status == errSecSuccess {
            guard let data = object as? Data, data.count == 32 else { throw HistoryVaultError.invalidKey }
            return SymmetricKey(data: data)
        }
        guard status == errSecItemNotFound else { throw SensitivePayloadKeychain.KeychainError(status: status) }
        guard create && interactive else { throw HistoryVaultError.missingKey }
        let key = SymmetricKey(size: .bits256)
        var add = identity
        add[kSecAttrLabel as String] = "ClipFlow · 私密历史加密密钥"
        add[kSecValueData as String] = key.withUnsafeBytes { Data($0) }
        let result = SecItemAdd(add as CFDictionary, nil)
        guard result == errSecSuccess else { throw SensitivePayloadKeychain.KeychainError(status: result) }
        return key
    }
}

/// Accessed from the store's main actor. One vault per application-support directory.
/// Opening the vault never enumerates or reads the contents of old Keychain records.
final class PrivateHistoryVault: SensitivePayloadRepository {
    static let prefix = "vault1."
    let directory: URL
    private let provider: any HistoryKeyProvider
    private let legacy: SensitivePayloadRepository
    private var key: SymmetricKey?
    var ready: Bool { key != nil }

    init(directory: URL, provider: any HistoryKeyProvider = MacHistoryKeyProvider(),
         legacy: SensitivePayloadRepository = SensitivePayloadKeychain()) {
        self.directory = directory
        self.provider = provider
        self.legacy = legacy
    }

    @MainActor
    func open(interactive: Bool, configured: Bool) async throws {
        if ready { return }
        let provider = self.provider
        let dir = directory
        let opened = try await Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            let check = dir.appendingPathComponent("check.v1")
            let existing = fm.fileExists(atPath: dir.path)
            let hasFiles = existing ? !(try fm.contentsOfDirectory(atPath: dir.path)).isEmpty : false
            let key = try provider.open(create: !configured && !hasFiles, interactive: interactive)
            let proof = Data("ClipFlow.PrivateHistory.v1".utf8)
            if fm.fileExists(atPath: check.path) {
                let box = try AES.GCM.SealedBox(combined: Data(contentsOf: check))
                guard try AES.GCM.open(box, using: key) == proof else { throw HistoryVaultError.invalidKey }
            } else {
                guard !hasFiles && !configured && interactive else { throw HistoryVaultError.damaged }
                try fm.createDirectory(at: dir, withIntermediateDirectories: true,
                                       attributes: [.posixPermissions: 0o700])
                guard let sealed = try AES.GCM.seal(proof, using: key).combined else { throw HistoryVaultError.damaged }
                try sealed.write(to: check, options: .withoutOverwriting)
            }
            return key
        }.value
        key = opened
    }

    private func url(_ account: String) -> URL {
        let name = SHA256.hash(data: Data(account.utf8)).map { String(format: "%02x", $0) }.joined()
        return directory.appendingPathComponent(name + ".sealed")
    }

    func requiresLegacyImport(_ account: String) -> Bool {
        !account.hasPrefix(Self.prefix) && !FileManager.default.fileExists(atPath: url(account).path)
    }

    func save(_ payload: SensitivePayload, account: String) throws {
        guard let key else { throw HistoryVaultError.locked }
        let data = try JSONEncoder().encode(payload)
        let box = try AES.GCM.seal(data, using: key, authenticating: Data(account.utf8))
        guard let bytes = box.combined else { throw HistoryVaultError.damaged }
        try bytes.write(to: url(account), options: .atomic)
    }

    func load(account: String) throws -> SensitivePayload? {
        guard let key else { throw HistoryVaultError.locked }
        let data = try Data(contentsOf: url(account))
        let box = try AES.GCM.SealedBox(combined: data)
        let clear = try AES.GCM.open(box, using: key, authenticating: Data(account.utf8))
        return try JSONDecoder().decode(SensitivePayload.self, from: clear)
    }

    @MainActor
    func readForReveal(account: String) async throws -> SensitivePayload? {
        if account.hasPrefix(Self.prefix) || FileManager.default.fileExists(atPath: url(account).path) {
            return try load(account: account)
        }
        // Legacy, individually protected data requires its own explicit user gesture.
        // Only the store may cache it, after re-checking deletion and expiry.
        return try await legacy.readForReveal(account: account)
    }

    func cacheLegacyIfNeeded(_ payload: SensitivePayload, account: String) throws {
        guard ready, !account.hasPrefix(Self.prefix), !FileManager.default.fileExists(atPath: url(account).path) else { return }
        try save(payload, account: account)
    }

    func delete(account: String) {
        let file = url(account)
        if FileManager.default.fileExists(atPath: file.path) { try? FileManager.default.removeItem(at: file) }
        if !account.hasPrefix(Self.prefix) { legacy.delete(account: account) }
    }
}
