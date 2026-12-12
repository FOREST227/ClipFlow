import XCTest
@testable import ClipFlowApp

@MainActor
final class HistoryIndexTests: XCTestCase {
    private func note(_ text: String) -> ClipboardItem {
        ClipboardClassifier.makeItem(text: text, sourceApp: "Demo", sourceBundleID: nil,
                                     autoProtectSecrets: false, existingItem: nil)
    }

    func testShortCodeRecaptureWhileOldCodesLockedStaysOutOfSync() {
        let copy = ClipboardClassifier.makeItem(text: "12345", sourceApp: "Demo",
            sourceBundleID: nil, autoProtectSecrets: true, existingItem: nil, hasLockedCode: true)
        XCTAssertTrue(copy.isSensitive)
        XCTAssertTrue(SensitivePayloadStore.itemsForSyncedDocument([copy]).isEmpty)
        XCTAssertFalse(note("12345").isSensitive)
    }

    func testExpiryAndRevisionInvalidateBothIndexes() {
        let index = HistoryQueryIndex()
        let now = Date()
        var item = note("old")
        item.autoExpire = true
        item.expiresAt = now.addingTimeInterval(1)
        XCTAssertEqual(index.rows([item], revision: 0, query: "demo", at: now).count, 1)
        XCTAssertTrue(index.rows([item], revision: 0, query: "demo", at: now.addingTimeInterval(1)).isEmpty)
        var row = note("会议 Alpha")
        XCTAssertEqual(index.rows([row], revision: 1, query: "ALPHA").count, 1)
        row.privacy = .vault
        XCTAssertTrue(index.rows([row], revision: 2, query: "alpha").isEmpty)
        row.privacy = .standard
        row.secretPayloadRef = "local"
        XCTAssertTrue(index.rows([row], revision: 3, query: "alpha").isEmpty)
        XCTAssertTrue(index.rows([], revision: 4, query: "alpha").isEmpty)
    }

    func testIndexedMatchesPreserveSubstringAndPinSemantics() {
        let index = HistoryQueryIndex()
        var a = note("会议 Résumé 代码 Swift()")
        a.pinned = true
        let rows = [note("会议 二"), note("abc.123 中文"), a, note("123456")]
        for q in ["会议", "umé", " SWIFT(", ".12", "中文", "demo", "123456", ""] {
            let results = rows.filter { ClipboardSearch.matches($0, query: q) }
                              .sorted(by: ClipboardItemOrder.isBefore)
            XCTAssertEqual(index.rows(rows, revision: 1, query: q), results)
        }
        XCTAssertEqual(index.rows(rows, revision: 1, query: "会议").first?.id, a.id)
        XCTAssertEqual(index.rows(rows, revision: 1, query: "Re\u{301}sume\u{301}").first?.id, a.id)
        XCTAssertTrue(index.rows(rows, revision: 1, query: "Demo会议").isEmpty)
    }

    func testPreviewEvictionKeepsRecentAndRefusesOversizedEntry() {
        let cache = DetailTextPrewarmer(maxEntries: 2)
        let a = note("first"), b = note("second"), c = note("third")
        for row in [a,b,a,c] {
            _ = cache.renderNow(for: row, text: row.fullText, isMarkdown: false)
        }
        XCTAssertNotNil(cache.cached(for: a, text: a.fullText))
        XCTAssertNil(cache.cached(for: b, text: b.fullText))
        XCTAssertNotNil(cache.cached(for: c, text: c.fullText))
        cache.retainVisibleIDs([a.id])
        XCTAssertNil(cache.cached(for: c, text: c.fullText))
        cache.discardAll()
        XCTAssertNil(cache.cached(for: a, text: a.fullText))
        let tiny = DetailTextPrewarmer(maxBytes: 1)
        _ = tiny.renderNow(for: a, text: a.fullText, isMarkdown: false)
        XCTAssertNil(tiny.cached(for: a, text: a.fullText))
    }

    func testBadSnippetsReportPartialAndLeaveHistoryIntact() async throws {
        let name = "PartialSync." + UUID().uuidString
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer {
            defaults.removePersistentDomain(forName: name)
            try? FileManager.default.removeItem(at: dir)
        }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let bad = Data("invalid".utf8)
        let local = dir.appendingPathComponent("snippets.json")
        try bad.write(to: local)
        let store = ClipFlowStore(storageDirectory: dir, defaults: defaults, syncDirectory: dir,
                                  payloadRepository: MemorySensitivePayloadRepository())
        defer { store.setICloudSyncEnabled(false); store.flushPendingPersistenceForTests() }
        store.ingestCopiedText("valid", sourceApp: "Demo", sourceBundleID: nil)
        store.iCloudSyncEnabled = true
        store.enableICloudSyncIfPossible(announceResult: false)
        let task = try XCTUnwrap(store.activeCloudSyncTask)
        await task.value
        XCTAssertEqual(store.iCloudSyncPhase, .partial)
        XCTAssertNil(store.iCloudLastSyncedAt)
        XCTAssertEqual(try Data(contentsOf: local), bad)
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent("ClipFlow/history.json").path))
    }
}
