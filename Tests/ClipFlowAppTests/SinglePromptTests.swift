import AppKit
import XCTest
@testable import ClipFlowApp

private final class PromptProbe: SensitivePayloadRepository {
    var reads: [String] = []
    var saves = 0
    var denied = false
    func save(_ payload: SensitivePayload, account: String) throws { saves += 1 }
    func load(account: String) throws -> SensitivePayload? {
        reads.append(account)
        if denied { throw SensitivePayloadTestFailure() }
        return SensitivePayload(fullText: "private demo", snippet: "private demo")
    }
    func delete(account: String) {}
}

@MainActor
final class SinglePromptTests: XCTestCase {
    private func fixture(denied: Bool = false) throws -> (ClipFlowStore, PromptProbe) {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let items = (0..<10).map { _ -> ClipboardItem in
            var item = ClipboardClassifier.makeItem(text: "123456", sourceApp: "Demo", sourceBundleID: nil,
                                                     autoProtectSecrets: true, existingItem: nil)
            item.secretPayloadRef = item.id.uuidString
            item.fullText = ""
            item.snippet = ""
            return item
        }
        try JSONEncoder().encode(items).write(to: root.appendingPathComponent("history.json"))
        let repo = PromptProbe()
        repo.denied = denied
        let store = ClipFlowStore(storageDirectory: root, defaults: defaults, syncDirectory: root,
                                  payloadRepository: repo, accessibility: RecordingAccessibilityTrust(trusted: false))
        addTeardownBlock {
            store.flushPendingPersistenceForTests()
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        return (store, repo)
    }

    private func pump() async {
        for _ in 0..<12 { await Task.yield() }
    }

    func testTenRowsDoNotPromptOnLaunchSearchPinOrExit() throws {
        let (store, repo) = try fixture()
        store.start()
        store.searchText = "private"
        XCTAssertTrue(store.filteredItems.isEmpty)
        for item in store.items {
            _ = store.displayFullText(for: item)
            _ = store.displaySnippet(for: item)
        }
        store.togglePin(try XCTUnwrap(store.items.first?.id))
        store.flushPendingPersistenceForTests()
        XCTAssertTrue(repo.reads.isEmpty)
        XCTAssertEqual(repo.saves, 0)
        XCTAssertTrue(store.items.allSatisfy { $0.fullText.isEmpty })
    }

    func testExplicitRevealReadsOnlySelectedItemAndDoesNotQueueTaps() async throws {
        let (store, repo) = try fixture()
        let first = store.items[0], second = store.items[1]
        store.toggleReveal(first.id)
        store.toggleReveal(first.id)
        store.toggleReveal(second.id)
        await pump()
        XCTAssertEqual(repo.reads, [first.id.uuidString])
        XCTAssertEqual(store.revealedItemIDs, [first.id])
        XCTAssertEqual(store.items[0].fullText, "private demo")
        XCTAssertTrue(store.items[1].fullText.isEmpty)
        store.toggleReveal(first.id)
        store.toggleReveal(first.id)
        await pump()
        XCTAssertEqual(repo.reads.count, 1)
        store.flushPendingPersistenceForTests()
        XCTAssertEqual(repo.saves, 0)
        XCTAssertFalse(try String(contentsOf: store.historyURL, encoding: .utf8).contains("private demo"))
    }

    func testDenialNeverRetriesOrConsumesQueue() async throws {
        let (store, repo) = try fixture(denied: true)
        let item = store.items[0]
        store.toggleReveal(item.id)
        await pump()
        store.pasteStack.enqueue(item.id)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.clearContents()
        board.setString("original", forType: .string)
        let service = PasteService(store: store, pasteboard: board, commitPaste: { _ in XCTFail() })
        service.pasteNext(preferredTarget: nil)
        store.flushPendingPersistenceForTests()
        XCTAssertEqual(repo.reads, [item.id.uuidString])
        XCTAssertTrue(store.revealedItemIDs.isEmpty)
        XCTAssertEqual(store.pasteStack.queuedIDs, [item.id])
        XCTAssertEqual(board.string(forType: .string), "original")
        XCTAssertEqual(repo.saves, 0)
    }

    func testLockedCopyDoesNotReadOrOverwriteClipboard() throws {
        let (store, repo) = try fixture()
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.clearContents()
        board.setString("original", forType: .string)
        let service = PasteService(store: store, pasteboard: board, commitPaste: { _ in XCTFail() })
        XCTAssertFalse(service.copyToClipboard(store.items[0]))
        XCTAssertEqual(board.string(forType: .string), "original")
        XCTAssertTrue(repo.reads.isEmpty)
    }
}
