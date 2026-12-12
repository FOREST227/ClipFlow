import Foundation

enum ClipFlowCloudSyncPhase: Equatable {
    case disabled
    case pending
    case syncing
    case stopping
    case partial
    case active
    case unavailable
    case failed(String)

    var statusLabel: String {
        switch self {
        case .disabled, .pending: "未同步"
        case .syncing: "同步中"
        case .stopping: "正在停止"
        case .partial: "部分失败"
        case .active: "已同步"
        case .unavailable, .failed: "同步失败"
        }
    }
}

struct ClipFlowCloudSyncState: Codable {
    var schemaVersion: Int
    var updatedAt: Date
    var items: [ClipboardItem]
    var tombstones: [UUID: Date]

    init(
        schemaVersion: Int = 1,
        updatedAt: Date = Date(),
        items: [ClipboardItem] = [],
        tombstones: [UUID: Date] = [:]
    ) {
        self.schemaVersion = schemaVersion
        self.updatedAt = updatedAt
        self.items = items
        self.tombstones = tombstones
    }
}

struct ClipFlowCloudSyncResult: Sendable {
    let cloudItems: [ClipboardItem]
    let localItems: [ClipboardItem]
    let tombstones: [UUID: Date]
}

enum ClipFlowCloudSyncError: LocalizedError {
    case unavailable
    case invalidState
    case writeFailed

    var errorDescription: String? {
        switch self {
        case .unavailable:
            return "当前无法访问“文稿/ClipFlow”，请确认已允许 ClipFlow 读写“文稿”文件夹。"
        case .invalidState:
            return "“文稿/ClipFlow”中的历史数据不可读取。"
        case .writeFailed:
            return "写入“文稿/ClipFlow”失败。"
        }
    }
}

struct ClipFlowCloudSyncCoordinator: Sendable {
    private var fileManager: FileManager { .default }
    private let localImagesDirectoryURL: URL
    private let documentsFolderName: String
    private let documentsDirectoryURL: URL?

    init(localImagesDirectoryURL: URL, documentsFolderName: String = "ClipFlow", documentsDirectoryURL: URL? = nil) {
        self.localImagesDirectoryURL = localImagesDirectoryURL
        self.documentsFolderName = documentsFolderName
        self.documentsDirectoryURL = documentsDirectoryURL
    }

    func synchronize(
        localItems: [ClipboardItem],
        tombstones: [UUID: Date],
        maxItems: Int
    ) throws -> ClipFlowCloudSyncResult {
        try Task.checkCancellation()
        let locations = try resolveLocations()
        try prepareUbiquitousItem(at: locations.historyURL)

        let privateIDs = Set(localItems.lazy.filter { !SensitivePayloadStore.canMirror($0) }.map(\.id))
        let portable = SensitivePayloadStore.itemsForSyncedDocument(localItems)
        let merged = try ClipFlowCloudSyncFile.coordinate(fileAt: locations.historyURL) { readURL, writeURL in
            let remoteState = try ClipFlowCloudSyncFile.readState(at: readURL)
            let merged = ClipFlowHistoryMerge.merge(
                localItems: portable,
                remoteItems: SensitivePayloadStore.itemsForSyncedDocument(remoteState.items)
                    .filter { !privateIDs.contains($0.id) },
                localTombstones: tombstones,
                remoteTombstones: remoteState.tombstones,
                maxItems: maxItems
            )
            for item in merged.items where item.isImage {
                try Task.checkCancellation()
                try prepareCloudAssetIfNeeded(for: item, cloudImagesDirectoryURL: locations.imagesURL)
            }
            try ClipFlowCloudSyncFile.writeIfChanged(merged, replacing: remoteState, at: writeURL)
            return merged
        }

        // iCloud may deliver an image before the history that references it.
        // A single device's snapshot cannot prove a remote asset is orphaned.
        // Only local assets are garbage-collected until coordinated remote GC exists.
        // Keep exact local representations even when another device changed only pin metadata.
        let originals = Dictionary(localItems.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var localReadyItems: [ClipboardItem] = []
        for var row in merged.items {
            try Task.checkCancellation()
            guard ensureLocalAssetIfNeeded(for: row, cloudImagesDirectoryURL: locations.imagesURL) else { continue }
            if let source = originals[row.id], source.captureTimestamp == row.captureTimestamp,
               source.kind == row.kind, source.fullText == row.fullText {
                row.rtfData = source.rtfData
                row.htmlData = source.htmlData
                row.extraTypes = source.extraTypes
                row.fileURLs = source.fileURLs
            }
            localReadyItems.append(row)
        }

        return ClipFlowCloudSyncResult(
            cloudItems: merged.items,
            localItems: localReadyItems,
            tombstones: merged.tombstones
        )
    }

    func resolveAvailabilityDescription() -> String? {
        do {
            _ = try resolveLocations()
            return nil
        } catch {
            return "无法访问“文稿”目录，请在系统设置的“隐私与安全性”里允许 ClipFlow 读写文稿文件夹。"
        }
    }

    private func resolveLocations() throws -> ClipFlowCloudSyncLocations {
        guard let documentsURL = documentsDirectoryURL ?? fileManager.urls(for: .documentDirectory, in: .userDomainMask).first else {
            throw ClipFlowCloudSyncError.unavailable
        }

        let rootURL = documentsURL.appendingPathComponent(documentsFolderName, isDirectory: true)
        let imagesURL = rootURL.appendingPathComponent("images", isDirectory: true)
        let historyURL = rootURL.appendingPathComponent("history.json")
        let snippetsURL = rootURL.appendingPathComponent("snippets.json")

        do {
            try fileManager.createDirectory(at: rootURL, withIntermediateDirectories: true)
            try fileManager.createDirectory(at: imagesURL, withIntermediateDirectories: true)
        } catch {
            throw ClipFlowCloudSyncError.unavailable
        }
        return ClipFlowCloudSyncLocations(historyURL: historyURL, imagesURL: imagesURL, snippetsURL: snippetsURL)
    }

    /// Snippets use their own file so history's item cap cannot evict them.
    func synchronizeSnippets(
        localSnippets: [SavedSnippet],
        tombstones: [UUID: Date]
    ) throws -> ClipFlowSnippetSyncResult {
        try Task.checkCancellation()
        let locations = try resolveLocations()
        try prepareUbiquitousItem(at: locations.snippetsURL)

        let merged = try ClipFlowCloudSyncFile.coordinate(fileAt: locations.snippetsURL) { readURL, writeURL in
            let remoteState = try ClipFlowCloudSyncFile.readSnippetState(at: readURL)
            let merged = ClipFlowSnippetMerge.merge(
                localSnippets: localSnippets,
                remoteSnippets: remoteState.snippets,
                localTombstones: tombstones,
                remoteTombstones: remoteState.tombstones
            )
            try ClipFlowCloudSyncFile.writeSnippetsIfChanged(merged, replacing: remoteState, at: writeURL)
            return merged
        }

        return ClipFlowSnippetSyncResult(snippets: merged.snippets, tombstones: merged.tombstones)
    }

    private func prepareCloudAssetIfNeeded(for item: ClipboardItem, cloudImagesDirectoryURL: URL) throws {
        guard let filename = item.imageFilename else { return }

        let localURL = localImagesDirectoryURL.appendingPathComponent(filename)
        let cloudURL = cloudImagesDirectoryURL.appendingPathComponent(filename)
        guard fileManager.fileExists(atPath: localURL.path) else { return }

        if fileManager.fileExists(atPath: cloudURL.path),
           let localData = try? Data(contentsOf: localURL),
           let cloudData = try? Data(contentsOf: cloudURL),
           localData == cloudData {
            return
        }

        let bytes = try Data(contentsOf: localURL, options: .mappedIfSafe)
        try Task.checkCancellation()
        try bytes.write(to: cloudURL, options: .atomic)
    }

    private func ensureLocalAssetIfNeeded(for item: ClipboardItem, cloudImagesDirectoryURL: URL) -> Bool {
        guard let filename = item.imageFilename else { return true }

        let localURL = localImagesDirectoryURL.appendingPathComponent(filename)
        if fileManager.fileExists(atPath: localURL.path) {
            return true
        }

        let cloudURL = cloudImagesDirectoryURL.appendingPathComponent(filename)
        try? prepareUbiquitousItem(at: cloudURL)

        guard fileManager.fileExists(atPath: cloudURL.path) else {
            return false
        }

        do {
            try Task.checkCancellation()
            try fileManager.copyItem(at: cloudURL, to: localURL)
            return true
        } catch {
            return false
        }
    }

    private func prepareUbiquitousItem(at url: URL) throws {
        guard fileManager.fileExists(atPath: url.path) else { return }

        if fileManager.isUbiquitousItem(at: url) {
            try? fileManager.startDownloadingUbiquitousItem(at: url)
        }
    }
}

// File and image work runs off the main actor, serialized across sync requests.
actor ClipFlowCloudSyncWorker {
    func synchronize(
        using coordinator: ClipFlowCloudSyncCoordinator,
        localItems: [ClipboardItem],
        tombstones: [UUID: Date],
        maxItems: Int
    ) throws -> ClipFlowCloudSyncResult {
        try coordinator.synchronize(localItems: localItems, tombstones: tombstones, maxItems: maxItems)
    }

    func synchronizeSnippets(
        using coordinator: ClipFlowCloudSyncCoordinator,
        localSnippets: [SavedSnippet],
        tombstones: [UUID: Date]
    ) throws -> ClipFlowSnippetSyncResult {
        try coordinator.synchronizeSnippets(localSnippets: localSnippets, tombstones: tombstones)
    }
}

private struct ClipFlowCloudSyncLocations {
    let historyURL: URL
    let imagesURL: URL
    let snippetsURL: URL
}

struct ClipFlowSnippetSyncState: Codable, Equatable, Sendable {
    var schemaVersion: Int
    var updatedAt: Date
    var snippets: [SavedSnippet]
    var tombstones: [UUID: Date]

    init(
        schemaVersion: Int = 1,
        updatedAt: Date = Date(),
        snippets: [SavedSnippet] = [],
        tombstones: [UUID: Date] = [:]
    ) {
        self.schemaVersion = schemaVersion
        self.updatedAt = updatedAt
        self.snippets = snippets
        self.tombstones = tombstones
    }
}

struct ClipFlowSnippetSyncResult: Sendable {
    let snippets: [SavedSnippet]
    let tombstones: [UUID: Date]
}

struct ClipFlowMergedSnippets: Equatable, Sendable {
    var snippets: [SavedSnippet]
    var tombstones: [UUID: Date]
}

/// Snippet identity wins over whole-file replacement. A newer edit beats a tombstone.
/// Nothing here applies the history item cap.
final class ClipFlowSnippetMerge {
    private init() {}

    static func merge(
        localSnippets: [SavedSnippet],
        remoteSnippets: [SavedSnippet],
        localTombstones: [UUID: Date],
        remoteTombstones: [UUID: Date],
        now: Date = Date()
    ) -> ClipFlowMergedSnippets {
        // A v1 document carries no device acknowledgements. Age alone cannot prove delivery.
        let tombstones = mergeTombstones(localTombstones, remoteTombstones)
        var byID: [UUID: SavedSnippet] = [:]
        for snippet in remoteSnippets + localSnippets {
            guard !snippet.localOnly, shouldKeep(snippet, tombstones: tombstones) else { continue }
            if let existing = byID[snippet.id] {
                byID[snippet.id] = preferred(existing, snippet)
            } else {
                byID[snippet.id] = snippet
            }
        }
        return ClipFlowMergedSnippets(snippets: SnippetLibrary.sorted(Array(byID.values)), tombstones: tombstones)
    }

    private static func shouldKeep(_ snippet: SavedSnippet, tombstones: [UUID: Date]) -> Bool {
        guard let tombstone = tombstones[snippet.id] else { return true }
        return snippet.updatedAt > tombstone
    }

    private static func mergeTombstones(_ lhs: [UUID: Date], _ rhs: [UUID: Date]) -> [UUID: Date] {
        var merged = lhs
        for (id, date) in rhs {
            if let existing = merged[id] {
                if date > existing { merged[id] = date }
            } else {
                merged[id] = date
            }
        }
        return merged
    }

    private static func preferred(_ lhs: SavedSnippet, _ rhs: SavedSnippet) -> SavedSnippet {
        if lhs.updatedAt != rhs.updatedAt {
            return lhs.updatedAt > rhs.updatedAt ? lhs : rhs
        }
        return canonical(lhs, rhs)
    }

    private static func canonical(_ lhs: SavedSnippet, _ rhs: SavedSnippet) -> SavedSnippet {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let left = [UInt8]((try? encoder.encode(lhs)) ?? Data())
        let right = [UInt8]((try? encoder.encode(rhs)) ?? Data())
        return left.lexicographicallyPrecedes(right) ? rhs : lhs
    }
}

struct ClipFlowMergedHistory: Equatable, Sendable {
    var items: [ClipboardItem]
    var tombstones: [UUID: Date]
}

/// Item identity wins over whole-file replacement. Capture time picks the version;
/// a pin cannot move that timestamp, so a tombstone stays a tombstone.
final class ClipFlowHistoryMerge {
    private init() {}

    static func merge(
        localItems: [ClipboardItem],
        remoteItems: [ClipboardItem],
        localTombstones: [UUID: Date],
        remoteTombstones: [UUID: Date],
        maxItems: Int,
        now: Date = Date()
    ) -> ClipFlowMergedHistory {
        // A v1 document carries no device acknowledgements. Age alone cannot prove delivery.
        let tombstones = mergeTombstones(localTombstones, remoteTombstones)
        var byID: [UUID: ClipboardItem] = [:]
        for item in remoteItems + localItems {
            guard !item.isSensitive, shouldKeep(item, tombstones: tombstones) else { continue }
            if let existing = byID[item.id] {
                byID[item.id] = preferred(existing, item)
            } else {
                byID[item.id] = item
            }
        }

        let items = HistoryRetention.partition(
            byID.values.sorted(by: ClipboardItemOrder.isBefore),
            limit: maxItems
        ).kept
        return ClipFlowMergedHistory(items: items, tombstones: tombstones)
    }

    private static func shouldKeep(_ item: ClipboardItem, tombstones: [UUID: Date]) -> Bool {
        guard let tombstone = tombstones[item.id] else { return true }
        // No capture time means createdAt may be a legacy pin bump. A deletion wins.
        guard let capturedAt = item.capturedAt else { return false }
        return capturedAt > tombstone
    }

    private static func mergeTombstones(_ lhs: [UUID: Date], _ rhs: [UUID: Date]) -> [UUID: Date] {
        var merged = lhs
        for (id, date) in rhs {
            if let existing = merged[id] {
                if date > existing {
                    merged[id] = date
                }
            } else {
                merged[id] = date
            }
        }
        return merged
    }

    /// Newer capture wins. When the capture is unchanged, the later pin edit wins.
    /// Equal versions fall back to a byte order so argument order cannot change the result.
    private static func preferred(_ lhs: ClipboardItem, _ rhs: ClipboardItem) -> ClipboardItem {
        if lhs.captureTimestamp != rhs.captureTimestamp {
            return lhs.captureTimestamp > rhs.captureTimestamp ? lhs : rhs
        }
        let leftPin = ClipboardItemOrder.pinTimestamp(of: lhs)
        let rightPin = ClipboardItemOrder.pinTimestamp(of: rhs)
        if leftPin != rightPin {
            return leftPin > rightPin ? lhs : rhs
        }
        return canonical(lhs, rhs)
    }

    private static func canonical(_ lhs: ClipboardItem, _ rhs: ClipboardItem) -> ClipboardItem {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let left = [UInt8]((try? encoder.encode(lhs)) ?? Data())
        let right = [UInt8]((try? encoder.encode(rhs)) ?? Data())
        return left.lexicographicallyPrecedes(right) ? rhs : lhs
    }
}

/// Coordinated read plus atomic replace. Callers merge inside the block so a
/// concurrent iCloud write is folded in instead of overwritten.
final class ClipFlowCloudSyncFile {
    private init() {}

    static func coordinate<T: Sendable>(
        fileAt url: URL,
        _ body: (URL, URL) throws -> T
    ) throws -> T {
        let coordinator = NSFileCoordinator(filePresenter: nil)
        var coordinationError: NSError?
        let outcome = CoordinationOutcome<T>()
        coordinator.coordinate(
            readingItemAt: url,
            options: [],
            writingItemAt: url,
            options: .forReplacing,
            error: &coordinationError
        ) { readURL, writeURL in
            outcome.result = Result { try body(readURL, writeURL) }
        }
        if coordinationError != nil {
            throw ClipFlowCloudSyncError.writeFailed
        }
        guard let result = outcome.result else {
            throw ClipFlowCloudSyncError.writeFailed
        }
        return try result.get()
    }

    static func readState(at url: URL) throws -> ClipFlowCloudSyncState {
        guard FileManager.default.fileExists(atPath: url.path) else {
            return ClipFlowCloudSyncState()
        }
        do {
            let data = try Data(contentsOf: url)
            let state = try JSONDecoder().decode(ClipFlowCloudSyncState.self, from: data)
            guard state.schemaVersion == 1 else { throw ClipFlowCloudSyncError.invalidState }
            return state
        } catch {
            throw ClipFlowCloudSyncError.invalidState
        }
    }

    static func writeIfChanged(
        _ merged: ClipFlowMergedHistory,
        replacing remote: ClipFlowCloudSyncState,
        at url: URL
    ) throws {
        let items = SensitivePayloadStore.itemsForSyncedDocument(merged.items)
        guard remote.items != items || remote.tombstones != merged.tombstones else {
            return
        }
        let state = ClipFlowCloudSyncState(
            schemaVersion: remote.schemaVersion,
            updatedAt: Date(),
            items: items,
            tombstones: merged.tombstones
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data: Data
        do {
            data = try encoder.encode(state)
        } catch {
            throw ClipFlowCloudSyncError.writeFailed
        }
        if let existing = try? Data(contentsOf: url), existing == data {
            return
        }
        try Task.checkCancellation()
        do {
            try data.write(to: url, options: [.atomic])
        } catch {
            throw ClipFlowCloudSyncError.writeFailed
        }
    }

    static func readSnippetState(at url: URL) throws -> ClipFlowSnippetSyncState {
        guard FileManager.default.fileExists(atPath: url.path) else {
            return ClipFlowSnippetSyncState()
        }
        do {
            let data = try Data(contentsOf: url)
            let state = try JSONDecoder().decode(ClipFlowSnippetSyncState.self, from: data)
            guard state.schemaVersion == 1 else { throw ClipFlowCloudSyncError.invalidState }
            return state
        } catch {
            throw ClipFlowCloudSyncError.invalidState
        }
    }

    static func writeSnippetsIfChanged(
        _ merged: ClipFlowMergedSnippets,
        replacing remote: ClipFlowSnippetSyncState,
        at url: URL
    ) throws {
        let snippets = merged.snippets.filter { !$0.localOnly }
        guard remote.snippets != snippets || remote.tombstones != merged.tombstones else {
            return
        }
        let state = ClipFlowSnippetSyncState(
            schemaVersion: remote.schemaVersion,
            updatedAt: Date(),
            snippets: snippets,
            tombstones: merged.tombstones
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .deferredToDate
        let data: Data
        do {
            data = try encoder.encode(state)
        } catch {
            throw ClipFlowCloudSyncError.writeFailed
        }
        if let existing = try? Data(contentsOf: url), existing == data {
            return
        }
        try Task.checkCancellation()
        do {
            try data.write(to: url, options: [.atomic])
        } catch {
            throw ClipFlowCloudSyncError.writeFailed
        }
    }
}

private final class CoordinationOutcome<T>: @unchecked Sendable {
    var result: Result<T, Error>?
}
