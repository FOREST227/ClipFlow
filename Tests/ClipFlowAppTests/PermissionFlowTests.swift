import AppKit
import XCTest
@testable import ClipFlowApp

@MainActor
final class PermissionFlowTests: XCTestCase {
    private func fixture(trusted: Bool) throws -> (ClipFlowStore, RecordingAccessibilityTrust) {
        let name = UUID().uuidString
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        let trust = RecordingAccessibilityTrust(trusted: trusted)
        let store = ClipFlowStore(storageDirectory: url, defaults: defaults, syncDirectory: url,
                                  payloadRepository: MemorySensitivePayloadRepository(), accessibility: trust)
        addTeardownBlock {
            store.flushPendingPersistenceForTests()
            defaults.removePersistentDomain(forName: name)
            try? FileManager.default.removeItem(at: url)
        }
        return (store,trust)
    }

    func testFirstLaunchShowsAllOptionsWithoutPromptingEvenWhenAXGranted() throws {
        let (store, trust) = try fixture(trusted: true)
        store.start()
        let report = try XCTUnwrap(store.startupPermissionReport)
        for keyword in ["钥匙串", "辅助功能", "文稿", "Excel", "剪贴板", "登录"] {
            XCTAssertTrue(report.items.contains { $0.title.contains(keyword) }, keyword)
        }
        XCTAssertFalse(trust.prompts.contains(true))
        XCTAssertFalse(store.iCloudSyncEnabled)
    }

    func testDismissIsRememberedAndSettingsCanAlwaysReopen() throws {
        let (store, trust) = try fixture(trusted: false)
        store.start()
        store.dismissStartupPermissionReport()
        let again = ClipFlowStore(storageDirectory: store.historyURL.deletingLastPathComponent(),
                                  defaults: store.defaults, payloadRepository: MemorySensitivePayloadRepository(),
                                  accessibility: trust)
        again.start()
        defer { again.flushPendingPersistenceForTests() }
        XCTAssertNil(again.startupPermissionReport)
        again.rerunPermissionCheck()
        XCTAssertTrue(again.startupPermissionReport?.items.contains { $0.title.contains("钥匙串") } == true)
        XCTAssertFalse(trust.prompts.contains(true))
    }

    func testNoPermissionNagOnRepeatedPaste() throws {
        let (store, trust) = try fixture(trusted: false)
        store.start()
        store.dismissStartupPermissionReport()
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let service = PasteService(store: store, pasteboard: board, commitPaste: { _ in XCTFail() })
        for _ in 0..<4 { service.pastePlainText("test", preferredTarget: nil) }
        XCTAssertTrue(trust.prompts.allSatisfy { !$0 })
        XCTAssertNil(store.startupPermissionReport)
        XCTAssertEqual(board.string(forType: .string), "test")
    }
}
