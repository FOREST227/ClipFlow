import XCTest
import Security
@testable import ClipFlowApp

@MainActor
final class RevealOutcomeTests: XCTestCase {
    private final class Probe: SensitivePayloadRepository {
        var attempts = 0
        var writes = 0
        var failure: Error?
        var result: SensitivePayload?
        func load(account: String) throws -> SensitivePayload? {
            attempts += 1
            if let failure { throw failure }
            return result
        }
        func save(_ payload: SensitivePayload, account: String) throws { writes += 1 }
        func delete(account: String) {}
    }

    private func makeStore(_ repo: Probe) throws -> ClipFlowStore {
        let suite = "RevealTest." + UUID().uuidString
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let rows = (0..<2).map { _ -> ClipboardItem in
            var row = ClipboardClassifier.makeItem(text: "123456", sourceApp: "Example", sourceBundleID: nil,
                                                  autoProtectSecrets: true, existingItem: nil)
            row.secretPayloadRef = row.id.uuidString
            row.fullText = ""
            row.snippet = ""
            return row
        }
        try JSONEncoder().encode(rows).write(to: root.appendingPathComponent("history.json"))
        let store = ClipFlowStore(storageDirectory: root, defaults: defaults, syncDirectory: root,
                                  payloadRepository: repo, accessibility: RecordingAccessibilityTrust(trusted: false))
        addTeardownBlock {
            store.flushPendingPersistenceForTests()
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        return store
    }

    func testNotFoundIsNotAnAuthorizationError() async throws {
        let probe = Probe()
        let store = try makeStore(probe)
        let row = store.items[0]
        store.toggleReveal(row.id)
        await store.pendingReveal?.value
        let updated = try XCTUnwrap(store.item(withID: row.id))
        XCTAssertTrue(store.displayFullText(for: updated).contains("未找到"))
        XCTAssertTrue(store.displaySnippet(for: updated).contains("-25300"))
        XCTAssertEqual(store.lastCaptureStatus, store.displayFullText(for: updated))
        XCTAssertFalse(store.displayFullText(for: store.items[1]).contains("-25300"))
        XCTAssertEqual(probe.attempts, 1)
    }

    func testDistinctOSStatusAndExplicitRetry() async throws {
        let probe = Probe()
        let store = try makeStore(probe)
        let id = store.items[0].id
        let failures: [(OSStatus,String)] = [
            (errSecInteractionNotAllowed, "交互"), (errSecAuthFailed, "授权"),
            (errSecUserCanceled, "取消"), (errSecNotAvailable, "不可用"),
            (errSecDecode, "解码"), (errSecMissingEntitlement, "权限"), (-9999, "失败")
        ]
        for (attempt, pair) in failures.enumerated() {
            probe.failure = SensitivePayloadKeychain.KeychainError(status: pair.0)
            store.toggleReveal(id)
            store.toggleReveal(store.items[1].id)
            await store.pendingReveal?.value
            XCTAssertEqual(probe.attempts, attempt + 1)
            XCTAssertTrue(store.lastCaptureStatus.contains(pair.1))
            XCTAssertTrue(store.lastCaptureStatus.contains(String(pair.0)))
            XCTAssertFalse(store.lastCaptureStatus.contains(id.uuidString))
            XCTAssertTrue(store.revealedItemIDs.isEmpty)
        }
        probe.failure = nil
        probe.result = SensitivePayload(fullText: "sample", snippet: "sample")
        store.toggleReveal(id)
        await store.pendingReveal?.value
        let updated = try XCTUnwrap(store.item(withID: id))
        XCTAssertEqual(store.displayFullText(for: updated), "sample")
        XCTAssertFalse(store.lastCaptureStatus.contains("-9999"))
        XCTAssertEqual(probe.attempts, failures.count + 1)
        XCTAssertEqual(probe.writes, 0)
    }

    func testBadDataNeverDisplaysDecoderOutputOrPersistsError() async throws {
        let probe = Probe()
        probe.failure = DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "fixture-detail"))
        let store = try makeStore(probe)
        store.toggleReveal(store.items[0].id)
        await store.pendingReveal?.value
        XCTAssertTrue(store.lastCaptureStatus.contains("格式"))
        XCTAssertFalse(store.lastCaptureStatus.contains("fixture-detail"))
        store.flushPendingPersistenceForTests()
        let data = try Data(contentsOf: store.historyURL)
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains(store.lastCaptureStatus))
        XCTAssertEqual(probe.attempts, 1)
        XCTAssertEqual(probe.writes, 0)
    }

    func testEmptyPayloadHasItsOwnMessage() async throws {
        let probe = Probe()
        probe.result = SensitivePayload(fullText: "", snippet: "")
        let store = try makeStore(probe)
        store.toggleReveal(store.items[0].id)
        await store.pendingReveal?.value
        XCTAssertTrue(store.lastCaptureStatus.contains("为空"))
        XCTAssertTrue(store.revealedItemIDs.isEmpty)
        XCTAssertEqual(probe.attempts, 1)
    }
}
