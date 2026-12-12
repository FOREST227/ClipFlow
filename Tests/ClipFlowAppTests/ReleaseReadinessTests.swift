import XCTest
@testable import ClipFlowApp

@MainActor
final class ReleaseReadinessTests: XCTestCase {
    private func folder() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    private func sample() -> ClipboardItem {
        ClipboardClassifier.makeItem(text: "red\tblue", sourceApp: "Fixture", sourceBundleID: nil,
                                     autoProtectSecrets: true, existingItem: nil)
    }

    func testLongOfflineDeletesDoNotResurrectEitherDomain() {
        let now = Date()
        var item = sample()
        let old = now.addingTimeInterval(-100 * 86400)
        item.createdAt = old
        item.capturedAt = old
        let snippet = SavedSnippet(id: UUID(), title: "Demo", body: "text", category: nil,
                                   createdAt: old, updatedAt: old, order: 0, localOnly: false)
        for age in [29, 30, 31, 90] {
            let deleted = now.addingTimeInterval(-Double(age) * 86400)
            let a = ClipFlowHistoryMerge.merge(localItems: [item], remoteItems: [], localTombstones: [:],
                remoteTombstones: [item.id: deleted], maxItems: 80, now: now)
            let b = ClipFlowSnippetMerge.merge(localSnippets: [], remoteSnippets: [snippet],
                localTombstones: [snippet.id: deleted], remoteTombstones: [:], now: now)
            XCTAssertTrue(a.items.isEmpty, "history \(age)")
            XCTAssertTrue(b.snippets.isEmpty, "snippets \(age)")
            XCTAssertNotNil(a.tombstones[item.id])
            XCTAssertNotNil(b.tombstones[snippet.id])
        }
    }

    func testOnlyPortableProjectionCrossesDocumentsBoundary() throws {
        let root = try folder()
        let coordinator = ClipFlowCloudSyncCoordinator(localImagesDirectoryURL: root, documentsDirectoryURL: root)
        var item = sample()
        item.htmlData = Data("<b>local</b>".utf8)
        item.rtfData = Data("rich".utf8)
        item.extraTypes = [.init(type: "com.microsoft.Excel.xml", data: Data(repeating: 23, count: 4096))]
        let result = try coordinator.synchronize(localItems: [item], tombstones: [:], maxItems: 80)
        XCTAssertEqual(result.localItems, [item])
        let remote = try XCTUnwrap(result.cloudItems.first)
        XCTAssertNil(remote.extraTypes)
        XCTAssertNil(remote.rtfData)
        XCTAssertNil(remote.htmlData)
        XCTAssertEqual(remote.fullText, item.fullText)
        let url = root.appendingPathComponent("ClipFlow/history.json")
        let raw = try Data(contentsOf: url)
        let next = try coordinator.synchronize(localItems: [item], tombstones: [:], maxItems: 80)
        XCTAssertEqual(next.localItems, [item])
        XCTAssertEqual(try Data(contentsOf: url), raw)
        let disk = try JSONDecoder().decode(ClipFlowCloudSyncState.self, from: raw)
        XCTAssertNil(disk.items.first?.extraTypes)
    }

    func testFileCopiesStayLocal() {
        var file = sample()
        file.fileURLs = ["file:///sample/notes"]
        XCTAssertTrue(SensitivePayloadStore.itemsForSyncedDocument([file]).isEmpty)
    }

    func testNewerSchemasArePreserved() throws {
        let root = try folder()
        let dir = root.appendingPathComponent("ClipFlow")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let history = dir.appendingPathComponent("history.json")
        let snippets = dir.appendingPathComponent("snippets.json")
        let h = try JSONEncoder().encode(ClipFlowCloudSyncState(schemaVersion: 99))
        let s = try JSONEncoder().encode(ClipFlowSnippetSyncState(schemaVersion: 99))
        try h.write(to: history)
        try s.write(to: snippets)
        let c = ClipFlowCloudSyncCoordinator(localImagesDirectoryURL: root, documentsDirectoryURL: root)
        XCTAssertThrowsError(try c.synchronize(localItems: [sample()], tombstones: [:], maxItems: 80))
        XCTAssertThrowsError(try c.synchronizeSnippets(localSnippets: [], tombstones: [UUID():Date()]))
        XCTAssertEqual(try Data(contentsOf: history), h)
        XCTAssertEqual(try Data(contentsOf: snippets), s)
    }

    func testDisablingSyncWaitsForStartedTaskBeforeReportingClosed() async throws {
        let root = try folder()
        let name = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let store = ClipFlowStore(storageDirectory: root, defaults: defaults,
            syncDirectory: root, payloadRepository: MemorySensitivePayloadRepository())
        defer { store.flushPendingPersistenceForTests() }
        store.ingestCopiedText("offline fixture", sourceApp: "Test", sourceBundleID: nil)
        store.iCloudSyncEnabled = true
        store.enableICloudSyncIfPossible(announceResult: false)
        let task = try XCTUnwrap(store.activeCloudSyncTask)
        store.setICloudSyncEnabled(false)
        XCTAssertNotEqual(store.iCloudSyncPhase, .disabled)
        await task.value
        XCTAssertEqual(store.iCloudSyncPhase, .disabled)
        XCTAssertNil(store.activeCloudSyncTask)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("ClipFlow/history.json").path))
    }

    func testCannotCacheRevealedPrivatePreview() {
        var row = sample()
        row.privacy = .vault
        let cache = DetailTextPrewarmer.shared
        _ = cache.renderNow(for: row, text: row.fullText, isMarkdown: false)
        XCTAssertNil(cache.cached(for: row, text: row.fullText))
    }
}
