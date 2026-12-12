import XCTest
@testable import ClipFlowApp

@MainActor
final class HistoryReachabilityTests: XCTestCase {
    private func fixture() throws -> ClipFlowStore {
        let name = "HistoryReachability." + UUID().uuidString
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        let store = ClipFlowStore(storageDirectory: directory, defaults: defaults,
                                  payloadRepository: MemorySensitivePayloadRepository())
        addTeardownBlock {
            store.flushPendingPersistenceForTests()
            defaults.removePersistentDomain(forName: name)
            try? FileManager.default.removeItem(at: directory)
        }
        return store
    }

    func testSearchCoversHistoryBeyondDefaultDeck() throws {
        let store = try fixture()
        store.ingestCopiedText("旧项目 山茶花", sourceApp: "Test", sourceBundleID: nil)
        for i in 1...50 { store.ingestCopiedText("新项目 \(i)", sourceApp: "Test", sourceBundleID: nil) }
        XCTAssertEqual(store.hudItems(matching: "").count, 50)
        store.searchText = "山茶花"
        XCTAssertEqual(store.filteredItems.count, 1)
        XCTAssertEqual(store.hudItems(matching: " 山茶花 "), store.filteredItems)
        XCTAssertEqual(store.hudItems(matching: "项目").count, 51)
    }

    func testPinsDoNotHideTheNewestUnpinnedRow() throws {
        let store = try fixture()
        for i in 1...50 {
            store.ingestCopiedText("收藏 \(i)", sourceApp: "Test", sourceBundleID: nil)
            store.togglePin(try XCTUnwrap(store.items.first?.id))
        }
        store.ingestCopiedText("今天的新内容", sourceApp: "Test", sourceBundleID: nil)
        let deck = store.hudItems(matching: "  ")
        XCTAssertEqual(deck.count, 50)
        XCTAssertEqual(deck.last?.fullText, "今天的新内容")
        XCTAssertEqual(store.hudItems(matching: "收藏").count, 50)
    }

    func testSampleCannotMasqueradeAsFullCode() throws {
        let text = String(repeating: "let a = 1\n", count: 1700) + "// TAIL_MARKER"
        let item = ClipboardClassifier.makeItem(text: text, sourceApp: "Demo", sourceBundleID: nil,
                                                autoProtectSecrets: true, existingItem: nil)
        let cache = DetailTextPrewarmer.shared
        let preview = cache.renderNow(for: item, text: text, isMarkdown: false, language: "swift")
        XCTAssertFalse(String(preview.light.characters).contains("TAIL_MARKER"))
        XCTAssertTrue(cache.cached(for: item, text: text, language: "swift") == nil)
        XCTAssertTrue(item.fullText.hasSuffix("TAIL_MARKER"))
    }
}
