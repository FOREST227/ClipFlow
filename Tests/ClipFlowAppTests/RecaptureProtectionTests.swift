import XCTest
@testable import ClipFlowApp

@MainActor
final class RecaptureProtectionTests: XCTestCase {
    private func sample(_ text: String = "13792", source: String? = "com.apple.MobileSMS") -> ClipboardItem {
        ClipboardClassifier.makeItem(text: text, sourceApp: "Demo", sourceBundleID: source,
                                     autoProtectSecrets: true, existingItem: nil)
    }

    private func fixture(seed: [ClipboardItem] = [], expire: Bool = true) throws -> ClipFlowStore {
        let name = "RecaptureTests." + UUID().uuidString
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defaults.set(expire, forKey: ClipFlowStore.Keys.sensitiveAutoExpireEnabled)
        defaults.set(false, forKey: ClipFlowStore.Keys.iCloudSyncEnabled)
        try JSONEncoder().encode(seed).write(to: directory.appendingPathComponent("history.json"))
        let store = ClipFlowStore(storageDirectory: directory, defaults: defaults,
                                  payloadRepository: MemorySensitivePayloadRepository())
        addTeardownBlock {
            store.flushPendingPersistenceForTests()
            defaults.removePersistentDomain(forName: name)
            try? FileManager.default.removeItem(at: directory)
        }
        return store
    }

    func testSourceWindowNeverLowersProtectionOrRestartsLifetime() throws {
        // Use simulated delivery ages, including the last second, without a wall-clock sleep.
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        for age in [60, 120, 121, 180, 299] {
            var original = sample()
            original.createdAt = now.addingTimeInterval(-Double(age))
            original.capturedAt = original.createdAt
            original = original.applyingExpirationPolicy(enabled: true)
            let sources = OTPDetector.recentSourceBundleIDs(in: [original], now: now)
            XCTAssertEqual(!sources.isEmpty, age <= 120)
            let recopy = ClipboardClassifier.makeItem(
                text: original.fullText, sourceApp: "Editor", sourceBundleID: nil,
                autoProtectSecrets: true, existingItem: original, recentSourceBundleIDs: sources
            ).applyingExpirationPolicy(enabled: true)
            XCTAssertEqual(recopy.kind, .secret, "age=\(age)")
            XCTAssertEqual(recopy.privacy, .vault, "age=\(age)")
            XCTAssertEqual(recopy.expiresAt, original.expiresAt, "age=\(age)")
            XCTAssertFalse(recopy.isExpired(at: now))
            XCTAssertTrue(recopy.isExpired(at: original.createdAt.addingTimeInterval(300)))
        }
    }

    func testRevealedRecordRemasksAndRedactsNewRepresentationsAcrossRestart() async throws {
        var old = sample()
        old.createdAt = Date().addingTimeInterval(-180)
        old.capturedAt = old.createdAt
        old.pinned = true
        old.pinnedAt = old.createdAt.addingTimeInterval(10)
        old.secretPayloadRef = UUID().uuidString
        let store = try fixture(seed: [old])
        let original = try XCTUnwrap(store.item(withID: old.id))
        store.toggleReveal(old.id)
        XCTAssertTrue(store.isRevealed(original))
        let formatted = ClipboardRepresentations.Snapshot(
            rtfData: Data("sample rtf".utf8), htmlData: Data("<b>sample</b>".utf8), fileURLs: [],
            extraTypes: [ClipboardPasteboardType(type: "com.microsoft.Excel.xml", data: Data([1, 2]))])
        store.ingestCopiedText(old.fullText, sourceApp: "Editor", sourceBundleID: nil, richContent: formatted)
        let current = try XCTUnwrap(store.item(withID: old.id))
        XCTAssertEqual(current.privacy, .vault)
        XCTAssertTrue(current.localOnly)
        XCTAssertTrue(current.pinned)
        XCTAssertEqual(current.pinnedAt, original.pinnedAt)
        XCTAssertGreaterThan(current.captureTimestamp, original.captureTimestamp)
        XCTAssertEqual(current.expiresAt, original.expiresAt)
        XCTAssertFalse(store.isRevealed(current))
        XCTAssertFalse(store.displaySnippet(for: current).contains(old.fullText))
        XCTAssertFalse(store.displayFullText(for: current).contains(old.fullText))
        store.searchText = old.fullText
        XCTAssertTrue(store.filteredItems.isEmpty)
        XCTAssertTrue(store.hudItems(matching: old.fullText).isEmpty)
        XCTAssertTrue(SensitivePayloadStore.itemsForSyncedDocument(store.items).isEmpty)
        store.flushPendingPersistenceForTests()
        let data = try Data(contentsOf: store.historyURL)
        let disk = try XCTUnwrap(JSONDecoder().decode([ClipboardItem].self, from: data).first)
        XCTAssertEqual(disk.secretPayloadRef, old.secretPayloadRef)
        XCTAssertTrue(disk.fullText.isEmpty && disk.snippet.isEmpty)
        XCTAssertNil(disk.rtfData)
        XCTAssertNil(disk.htmlData)
        XCTAssertNil(disk.extraTypes)
        let reloaded = ClipFlowStore(storageDirectory: store.historyURL.deletingLastPathComponent(),
                                     defaults: store.defaults, payloadRepository: store.payloadRepository)
        reloaded.toggleReveal(old.id)
        await reloaded.pendingReveal?.value
        let restored = try XCTUnwrap(reloaded.item(withID: old.id))
        XCTAssertEqual(restored.fullText, old.fullText)
        XCTAssertEqual(restored.extraTypes, formatted.extraTypes)
        XCTAssertEqual(restored.expiresAt, original.expiresAt)
        XCTAssertFalse(reloaded.isEligibleForICloudSync(restored))
    }

    func testDisabledExpiryKeepsProtectionAndOriginalDeadlineWhenReenabled() throws {
        var old = sample()
        old.createdAt = Date().addingTimeInterval(-360)
        old.capturedAt = nil
        let store = try fixture(seed: [old], expire: false)
        store.ingestCopiedText(old.fullText, sourceApp: "Editor", sourceBundleID: nil)
        let item = try XCTUnwrap(store.item(withID: old.id))
        XCTAssertTrue(item.isSensitive)
        XCTAssertNil(item.expiresAt)
        XCTAssertTrue(SensitivePayloadStore.itemsForSyncedDocument(store.items).isEmpty)
        store.sensitiveAutoExpireEnabled = true
        XCTAssertTrue(store.items.isEmpty)
    }

    func testOrdinaryRecopyAndNewlyProtectedRecordHaveIndependentLifetimes() throws {
        let plain = sample(source: nil)
        XCTAssertFalse(plain.isSensitive)
        let store = try fixture(seed: [plain])
        store.ingestCopiedText(plain.fullText, sourceApp: "Notes", sourceBundleID: nil)
        XCTAssertFalse(try XCTUnwrap(store.item(withID: plain.id)).isSensitive)
        store.ingestCopiedText(plain.fullText, sourceApp: "Messages", sourceBundleID: "com.apple.MobileSMS")
        let promoted = try XCTUnwrap(store.item(withID: plain.id))
        XCTAssertEqual(promoted.privacy, .vault)
        XCTAssertEqual(promoted.expiresAt, promoted.captureTimestamp.addingTimeInterval(300))
        XCTAssertNotNil(store.localSyncTombstones[plain.id])
    }

    func testSensitiveImageRecaptureKeepsVaultAndFirstDeadline() throws {
        let store = try fixture()
        let size = CGSize(width: 1, height: 1)
        let bytes = Data([9, 8, 7])
        store.ingestCopiedImage(bytes, size: size, sourceApp: "Test", sourceBundleID: "com.apple.Passwords")
        let old = try XCTUnwrap(store.items.first)
        XCTAssertEqual(old.privacy, .vault)
        store.toggleReveal(old.id)
        store.ingestCopiedImage(bytes, size: size, sourceApp: "Editor", sourceBundleID: nil)
        let current = try XCTUnwrap(store.item(withID: old.id))
        XCTAssertEqual(current.privacy, .vault)
        XCTAssertEqual(current.expiresAt, old.expiresAt)
        XCTAssertFalse(store.isRevealed(current))
        XCTAssertTrue(SensitivePayloadStore.itemsForSyncedDocument(store.items).isEmpty)
    }

    func testMaskedRecopyCanUpgradeButNotDowngrade() throws {
        var original = sample("demo content", source: nil)
        original.privacy = .masked
        let store = try fixture(seed: [original])
        store.ingestCopiedText(original.fullText, sourceApp: "Editor", sourceBundleID: nil)
        let masked = try XCTUnwrap(store.item(withID: original.id))
        XCTAssertEqual(masked.privacy, .masked)
        store.ingestCopiedText(original.fullText, sourceApp: "Test", sourceBundleID: "com.apple.Passwords")
        let upgraded = try XCTUnwrap(store.item(withID: original.id))
        XCTAssertEqual(upgraded.privacy, .vault)
        XCTAssertEqual(upgraded.expiresAt, masked.expiresAt)
        store.purgeExpired(at: original.createdAt.addingTimeInterval(301))
        store.ingestCopiedText(original.fullText, sourceApp: "Editor", sourceBundleID: nil)
        let fresh = try XCTUnwrap(store.items.first)
        XCTAssertNotEqual(fresh.id, original.id)
        XCTAssertFalse(fresh.isSensitive)
    }

    func testRepeatedTextOrImageDoesNotLeaveTheQueue() throws {
        let store = try fixture()
        let bytes = Data([22, 33, 44])
        store.ingestCopiedText("first note", sourceApp: "Demo", sourceBundleID: nil)
        let a = try XCTUnwrap(store.items.first?.id)
        store.ingestCopiedImage(bytes, size: CGSize(width: 1, height: 1), sourceApp: "Demo", sourceBundleID: nil)
        let b = try XCTUnwrap(store.items.first?.id)
        store.pasteStack.enqueue(a)
        store.pasteStack.enqueue(b)
        for auto in [false, true] {
            store.pasteStack.autoCollectEnabled = auto
            let revision = store.itemsRevision
            store.ingestCopiedText("first note", sourceApp: "Demo", sourceBundleID: nil)
            XCTAssertEqual(store.pasteStack.queuedIDs, [a, b])
            store.ingestCopiedImage(bytes, size: CGSize(width: 1, height: 1), sourceApp: "Demo", sourceBundleID: nil)
            XCTAssertEqual(store.pasteStack.queuedIDs, [a, b])
            XCTAssertEqual(store.itemsRevision, revision + 2)
        }
    }
}
