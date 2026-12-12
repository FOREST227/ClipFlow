import CryptoKit
import Foundation
import LocalAuthentication
import Security

struct SensitivePayload: Codable, Equatable, Sendable {
    var fullText: String
    var snippet: String
    /// Rich representations that belong with the secret. Absent from older Keychain items.
    var rtfData: Data? = nil
    var htmlData: Data? = nil
    var fileURLs: [String]? = nil
    /// Spreadsheet pasteboard types. Absent from older Keychain items.
    var extraTypes: [ClipboardPasteboardType]? = nil
}

protocol SensitivePayloadRepository: AnyObject {
    func save(_ payload: SensitivePayload, account: String) throws
    func load(account: String) throws -> SensitivePayload?
    @MainActor func readForReveal(account: String) async throws -> SensitivePayload?
    func delete(account: String)
}

extension SensitivePayloadRepository {
    @MainActor func readForReveal(account: String) async throws -> SensitivePayload? {
        try load(account: account)
    }
}

/// Remembers the fingerprint of each secret already stored, so a later history save can skip the Keychain.
final class SensitivePayloadDigest {
    private var fingerprints: [String: String] = [:]

    func matches(_ payload: SensitivePayload, account: String) -> Bool {
        fingerprints[account] == Self.fingerprint(payload)
    }

    func remember(_ payload: SensitivePayload, account: String) {
        fingerprints[account] = Self.fingerprint(payload)
    }

    func forget(account: String) {
        fingerprints.removeValue(forKey: account)
    }

    static func fingerprint(_ payload: SensitivePayload) -> String {
        var data = Data(payload.fullText.utf8)
        data.append(0x1f)
        data.append(contentsOf: payload.snippet.utf8)
        data.append(0x1e)
        if let rtfData = payload.rtfData { data.append(rtfData) }
        data.append(0x1e)
        if let htmlData = payload.htmlData { data.append(htmlData) }
        data.append(0x1e)
        for url in payload.fileURLs ?? [] {
            data.append(contentsOf: url.utf8)
            data.append(0x1d)
        }
        for record in payload.extraTypes ?? [] {
            data.append(contentsOf: record.type.utf8)
            data.append(0x1d)
            data.append(record.data)
            data.append(0x1d)
        }
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

/// Safe to display. Do not retain system errors, account names or payload bytes.
enum RevealIssue: Error, Equatable {
    case keychain(OSStatus)
    case invalidData
    case empty
    case unknown

    var message: String {
        switch self {
        case .invalidData: return "已读取钥匙串项，但内容格式无法解析"
        case .empty: return "已读取钥匙串项，但内容为空"
        case .unknown: return SensitivePayloadStore.unreadableStatus
        case .keychain(let status):
            let description: String
            switch status {
            case errSecItemNotFound: description = "未找到此记录对应的钥匙串项"
            case errSecInteractionNotAllowed, errSecInteractionRequired:
                description = "系统暂不允许授权交互，请解锁 Mac 后重试"
            case errSecAuthFailed: description = "钥匙串授权未通过"
            case errSecUserCanceled: description = "已取消本次授权"
            case errSecNotAvailable: description = "钥匙串暂不可用"
            case errSecMissingEntitlement: description = "应用缺少所需的钥匙串权限"
            case errSecDecode: description = "系统无法解码此钥匙串项"
            default: description = "钥匙串读取失败"
            }
            return "\(description)（\(status)）"
        }
    }

    @MainActor
    static func read(account: String, from repository: SensitivePayloadRepository)
        async -> Result<SensitivePayload, RevealIssue> {
        do {
            guard let payload = try await repository.readForReveal(account: account) else {
                return .failure(.keychain(errSecItemNotFound))
            }
            guard !payload.fullText.isEmpty || !payload.snippet.isEmpty else { return .failure(.empty) }
            return .success(payload)
        } catch let error as SensitivePayloadKeychain.KeychainError {
            return .failure(.keychain(error.status))
        } catch is DecodingError {
            return .failure(.invalidData)
        } catch {
            return .failure(.unknown)
        }
    }
}

/// Keeps sensitive clipboard text, and any RTF, HTML, or file URLs captured with it, out of `history.json` and the synced document.
final class SensitivePayloadStore {
    struct MaterializedItem {
        var item: ClipboardItem
        var rewrotePlaintext: Bool
    }

    static let unreadableStatus = "敏感内容无法从钥匙串读取"
    static let keychainWriteFailure = "敏感内容未能写入钥匙串"
    static let encodingFailure = "历史记录编码失败"

    static let lockedStatus = "已锁定，点眼睛显示此条内容"

    private init() {}

    static func protectsPayload(_ item: ClipboardItem) -> Bool {
        guard item.isSensitive, !item.isImage else { return false }
        return item.secretPayloadRef != nil || !item.fullText.isEmpty || !item.snippet.isEmpty
    }

    static func containsProtectedPlaintext(_ item: ClipboardItem) -> Bool {
        protectsPayload(item) && (!item.fullText.isEmpty || !item.snippet.isEmpty)
    }

    /// Drops anything that could carry a secret before it is written to the synced document.
    static func itemsForSyncedDocument(_ items: [ClipboardItem]) -> [ClipboardItem] {
        items.compactMap { item in
            guard canMirror(item) else { return nil }
            // Explicit v1 projection: never inherit new local payload fields by default.
            return ClipboardItem(
                id: item.id, title: item.title, snippet: item.snippet, fullText: item.fullText,
                sourceApp: item.sourceApp, sourceBundleID: item.sourceBundleID, createdAt: item.createdAt,
                kind: item.kind, privacy: .standard, labels: item.labels, pinned: item.pinned,
                localOnly: false, autoExpire: false, pasteTargets: item.pasteTargets, expiresAt: nil,
                imageFilename: item.isImage ? item.imageFilename : nil,
                imageWidth: item.isImage ? item.imageWidth : nil,
                imageHeight: item.isImage ? item.imageHeight : nil,
                imageSignature: item.isImage ? item.imageSignature : nil,
                capturedAt: item.capturedAt, pinnedAt: item.pinnedAt, secretPayloadRef: nil
            )
        }
    }

    static func canMirror(_ item: ClipboardItem) -> Bool {
        !item.isSensitive && item.secretPayloadRef == nil && item.secretPayloadUnavailable != true
            && (item.fileURLs?.isEmpty ?? true)
    }

    static func materialize(
        _ item: ClipboardItem,
        repository: SensitivePayloadRepository,
        digests: SensitivePayloadDigest
    ) throws -> MaterializedItem {
        guard protectsPayload(item) else {
            return MaterializedItem(item: item, rewrotePlaintext: false)
        }

        let account = item.secretPayloadRef ?? item.id.uuidString
        if !item.fullText.isEmpty || !item.snippet.isEmpty {
            let payload = payload(from: item)
            try storeIfChanged(payload, account: account, repository: repository, digests: digests)
            var memory = item
            memory.secretPayloadRef = account
            memory.secretPayloadUnavailable = nil
            return MaterializedItem(item: memory, rewrotePlaintext: true)
        }

        // Keep the reference; an automatic history pass must never request Keychain UI.
        var locked = item
        locked.secretPayloadRef = account
        locked.secretPayloadUnavailable = nil
        clearRepresentations(&locked)
        return MaterializedItem(item: locked, rewrotePlaintext: false)
    }

    static func revealed(_ item: ClipboardItem, payload: SensitivePayload?,
                         digests: SensitivePayloadDigest) -> ClipboardItem {
        var result = item
        guard let account = item.secretPayloadRef, let payload,
              !payload.fullText.isEmpty || !payload.snippet.isEmpty else {
            result.secretPayloadUnavailable = true
            return result
        }
        apply(payload, to: &result)
        result.secretPayloadUnavailable = nil
        digests.remember(payload, account: account)
        return result
    }

    static func redactedForDisk(
        _ item: ClipboardItem,
        repository: SensitivePayloadRepository,
        digests: SensitivePayloadDigest
    ) throws -> ClipboardItem {
        guard protectsPayload(item) else { return item }

        let account = item.secretPayloadRef ?? item.id.uuidString
        // A failed read must not replace the Keychain item with empty text or the status string.
        if item.secretPayloadUnavailable != true {
            let payload = payload(from: item)
            if !payload.fullText.isEmpty || !payload.snippet.isEmpty {
                try storeIfChanged(payload, account: account, repository: repository, digests: digests)
            }
        }

        var redacted = item
        redacted.fullText = ""
        redacted.snippet = ""
        clearRepresentations(&redacted)
        redacted.secretPayloadRef = account
        redacted.secretPayloadUnavailable = nil
        return redacted
    }

    static func deleteStoredPayload(
        for item: ClipboardItem,
        repository: SensitivePayloadRepository,
        digests: SensitivePayloadDigest
    ) {
        guard item.secretPayloadRef != nil || protectsPayload(item) else { return }
        let account = item.secretPayloadRef ?? item.id.uuidString
        repository.delete(account: account)
        digests.forget(account: account)
    }

    private static func storeIfChanged(
        _ payload: SensitivePayload,
        account: String,
        repository: SensitivePayloadRepository,
        digests: SensitivePayloadDigest
    ) throws {
        guard !digests.matches(payload, account: account) else { return }
        try repository.save(payload, account: account)
        digests.remember(payload, account: account)
    }

    private static func payload(from item: ClipboardItem) -> SensitivePayload {
        SensitivePayload(
            fullText: item.fullText,
            snippet: item.snippet,
            rtfData: nonempty(item.rtfData),
            htmlData: nonempty(item.htmlData),
            fileURLs: item.fileURLs.flatMap { $0.isEmpty ? nil : $0 },
            extraTypes: item.extraTypes.flatMap { $0.isEmpty ? nil : $0 }
        )
    }

    private static func apply(_ payload: SensitivePayload, to item: inout ClipboardItem) {
        item.fullText = payload.fullText
        item.snippet = payload.snippet
        item.rtfData = payload.rtfData
        item.htmlData = payload.htmlData
        item.fileURLs = payload.fileURLs
        item.extraTypes = payload.extraTypes
    }

    private static func clearRepresentations(_ item: inout ClipboardItem) {
        item.rtfData = nil
        item.htmlData = nil
        item.fileURLs = nil
        item.extraTypes = nil
    }

    private static func nonempty(_ data: Data?) -> Data? {
        guard let data, !data.isEmpty else { return nil }
        return data
    }
}

final class SensitivePayloadKeychain: SensitivePayloadRepository, Sendable {
    @MainActor func readForReveal(account: String) async throws -> SensitivePayload? {
        try await Task.detached(priority: .userInitiated) { [self] in
            try load(account: account)
        }.value
    }

    struct KeychainError: Error {
        var status: OSStatus
    }

    static let service = "app.clipflow.sensitive-payload"

    func save(_ payload: SensitivePayload, account: String) throws {
        let data = try JSONEncoder().encode(payload)
        let query = Self.backgroundQuery(account: account)
        let updateStatus = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if updateStatus == errSecSuccess { return }
        if updateStatus != errSecItemNotFound {
            throw KeychainError(status: updateStatus)
        }

        var insert = query
        insert[kSecValueData as String] = data
        let addStatus = SecItemAdd(insert as CFDictionary, nil)
        guard addStatus == errSecSuccess else {
            throw KeychainError(status: addStatus)
        }
    }

    func load(account: String) throws -> SensitivePayload? {
        var query = Self.query(account: account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw KeychainError(status: status) }
        guard let data = result as? Data else { throw DecodingError.dataCorrupted(
            .init(codingPath: [], debugDescription: "Unexpected Keychain result type")
        ) }
        return try JSONDecoder().decode(SensitivePayload.self, from: data)
    }

    func delete(account: String) {
        SecItemDelete(Self.backgroundQuery(account: account) as CFDictionary)
    }

    // Saving and expiring rows are not a user request to authenticate.
    private static func backgroundQuery(account: String) -> [String: Any] {
        var attributes = query(account: account)
        let context = LAContext()
        context.interactionNotAllowed = true
        attributes[kSecUseAuthenticationContext as String] = context
        return attributes
    }

    private static func query(account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.service,
            kSecAttrAccount as String: account
        ]
    }
}

/// Serializes history.json writes so a quit-time flush cannot be overwritten by a stale debounce.
final class HistoryFileWriter: @unchecked Sendable {
    enum Outcome: Equatable {
        case idle
        case wrote
        case failed
    }

    private let lock = NSLock()
    private let url: URL
    private var generation = 0
    private var pending: Data?

    init(url: URL) {
        self.url = url
    }

    func stage(_ data: Data) -> Int {
        lock.lock()
        defer { lock.unlock() }
        generation += 1
        pending = data
        return generation
    }

    func writeIfCurrent(_ generation: Int) -> Outcome {
        lock.lock()
        defer { lock.unlock() }
        guard generation == self.generation, let pending else { return .idle }
        do {
            try pending.write(to: url, options: [.atomic])
            if self.generation == generation {
                self.pending = nil
            }
            return .wrote
        } catch {
            return .failed
        }
    }

    func flush() -> Outcome {
        lock.lock()
        defer { lock.unlock() }
        generation += 1
        guard let pending else { return .idle }
        let data = pending
        do {
            try data.write(to: url, options: [.atomic])
            self.pending = nil
            return .wrote
        } catch {
            return .failed
        }
    }

    func writeNow(_ data: Data) throws {
        lock.lock()
        defer { lock.unlock() }
        generation += 1
        pending = nil
        try data.write(to: url, options: [.atomic])
    }
}
