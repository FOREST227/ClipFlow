import AppKit
import XCTest
@testable import ClipFlowApp

extension PasteService {
    convenience init(store: ClipFlowStore, pasteboard: NSPasteboard,
                     commitPaste: @escaping @MainActor (NSRunningApplication?) -> Void) {
        self.init(store: store, pasteboard: pasteboard, delivery: PasteDelivery(
            activate: { _ in true }, schedule: { $0() }, isFrontmost: { _ in true },
            send: { commitPaste($0); return true }, defaultTarget: { .current }))
    }
}

@MainActor
final class PasteDeliveryTests: XCTestCase {
    @MainActor
    private final class Harness {
        let board = NSPasteboard.withUniqueName()
        let trust = RecordingAccessibilityTrust(trusted: true)
        let store: ClipFlowStore
        var activated = true
        var focused = true
        var window: NSString? = "window A"
        var canSend = true
        var requests = 0
        var callbacks: [@MainActor @Sendable () -> Void] = []
        lazy var service = PasteService(store: store, pasteboard: board, delivery: PasteDelivery(
            activate: { [unowned self] _ in self.activated },
            schedule: { [unowned self] action in self.callbacks.append(action) },
            isFrontmost: { [unowned self] _ in self.focused },
            send: { [unowned self] _ in
                guard self.canSend else { return false }
                self.requests += 1
                return true
            },
            focusedWindow: { [unowned self] _ in self.window }
        ))

        init(root: URL, defaults: UserDefaults) {
            store = ClipFlowStore(storageDirectory: root, defaults: defaults,
                                  payloadRepository: MemorySensitivePayloadRepository(), accessibility: trust)
            store.pasteStack.autoCollectEnabled = true
            for name in ["alpha note", "beta note"] {
                store.ingestCopiedText(name, sourceApp: "Samples", sourceBundleID: nil)
            }
        }
    }

    private func fixture() throws -> Harness {
        let name = "PasteDeliveryTests." + UUID().uuidString
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        let harness = Harness(root: root, defaults: defaults)
        addTeardownBlock {
            harness.store.flushPendingPersistenceForTests()
            harness.board.releaseGlobally()
            defaults.removePersistentDomain(forName: name)
            try? FileManager.default.removeItem(at: root)
        }
        return harness
    }

    func testQueueAdvancesOnceAtDispatchAndUndoNeverResends() throws {
        let h = try fixture()
        let stack = h.store.pasteStack
        let ids = stack.queuedIDs
        XCTAssertEqual(ids.count, 2)
        h.service.pasteNext(preferredTarget: .current)
        XCTAssertEqual(stack.queuedIDs, ids)
        let finish = try XCTUnwrap(h.callbacks.first)
        finish()
        finish()
        XCTAssertEqual(h.requests, 1)
        XCTAssertEqual(stack.queuedIDs, Array(ids.dropFirst()))
        stack.undoAdvance()
        XCTAssertEqual(stack.queuedIDs, ids)
        XCTAssertEqual(h.requests, 1)
    }

    func testRefusedOrUnknownTargetKeepsHead() throws {
        let h = try fixture()
        let ids = h.store.pasteStack.queuedIDs
        h.service.pasteNext(preferredTarget: nil)
        h.activated = false
        h.service.pasteNext(preferredTarget: .current)
        XCTAssertTrue(h.callbacks.isEmpty)
        XCTAssertEqual(h.store.pasteStack.queuedIDs, ids)
        XCTAssertEqual(h.requests, 0)
    }

    func testNoPermissionIsCopyOnlyUntilManualConfirmation() throws {
        let h = try fixture()
        let stack = h.store.pasteStack
        let ids = stack.queuedIDs
        h.trust.trusted = false
        h.service.pasteNext(preferredTarget: .current)
        XCTAssertTrue(h.callbacks.isEmpty)
        XCTAssertEqual(h.board.string(forType: .string), "alpha note")
        XCTAssertEqual(stack.queuedIDs, ids)
        stack.advance(try XCTUnwrap(stack.manualHead))
        XCTAssertEqual(stack.queuedIDs, Array(ids.dropFirst()))
        XCTAssertNil(stack.manualHead)
        XCTAssertEqual(h.requests, 0)
    }

    func testLateChangesAndDispatchFailureNeverConsumeTheHead() throws {
        for reason in ["focus", "window", "missingWindow", "clipboard", "permission", "send", "revision", "queue"] {
            let h = try fixture()
            let stack = h.store.pasteStack
            let ids = stack.queuedIDs
            h.service.pasteNext(preferredTarget: .current)
            switch reason {
            case "focus": h.focused = false
            case "window": h.window = "window B"
            case "missingWindow": h.window = nil
            case "clipboard":
                h.board.clearContents()
                h.board.setString("external", forType: .string)
            case "permission": h.trust.trusted = false
            case "send": h.canSend = false
            case "revision": h.store.ingestCopiedText("alpha note", sourceApp: "Other", sourceBundleID: nil)
            default:
                stack.clear()
                for id in ids { stack.enqueue(id) }
            }
            try XCTUnwrap(h.callbacks.first)()
            XCTAssertEqual(h.requests, 0, reason)
            XCTAssertEqual(stack.queuedIDs, ids, reason)
            if reason == "clipboard" { XCTAssertEqual(h.board.string(forType: .string), "external") }
        }
    }

    func testLateDeletionDoesNotDispatchOrRemoveNextItem() throws {
        let h = try fixture()
        let ids = h.store.pasteStack.queuedIDs
        h.service.pasteNext(preferredTarget: .current)
        h.store.delete(try XCTUnwrap(ids.first))
        try XCTUnwrap(h.callbacks.first)()
        XCTAssertEqual(h.requests, 0)
        XCTAssertEqual(h.store.pasteStack.queuedIDs, Array(ids.dropFirst()))
    }

    func testNewIntentSupersedesOldEvenWhenNewOneCannotPaste() throws {
        let h = try fixture()
        let ids = h.store.pasteStack.queuedIDs
        h.service.pasteNext(preferredTarget: .current)
        h.service.pastePlainText("draft", preferredTarget: .current)
        let first = try XCTUnwrap(h.callbacks.first)
        first()
        XCTAssertEqual(h.requests, 0)
        try XCTUnwrap(h.callbacks.last)()
        XCTAssertEqual(h.requests, 1)
        h.service.pasteNext(preferredTarget: .current)
        h.service.pastePlainText("", preferredTarget: .current)
        try XCTUnwrap(h.callbacks.last)()
        XCTAssertEqual(h.requests, 1)
        XCTAssertEqual(h.store.pasteStack.queuedIDs, ids)
    }

    func testProtectedItemRequiresKnownWindow() throws {
        let h = try fixture()
        h.window = nil
        h.store.ingestCopiedText("123456", sourceApp: "Test", sourceBundleID: nil)
        let item = try XCTUnwrap(h.store.items.first)
        XCTAssertTrue(item.isSensitive)
        h.service.paste(item, preferredTarget: .current)
        XCTAssertTrue(h.callbacks.isEmpty)
        XCTAssertEqual(h.requests, 0)
        XCTAssertTrue(h.store.lastCaptureStatus.contains("手动"))
    }

    func testDelayedPermissionLossAndUndoAfterDeletion() throws {
        let h = try fixture()
        let stack = h.store.pasteStack
        let head = try XCTUnwrap(stack.queuedIDs.first)
        h.service.pasteNext(preferredTarget: .current)
        h.trust.trusted = false
        try XCTUnwrap(h.callbacks.first)()
        XCTAssertEqual(stack.manualHead, head)
        stack.advance(head)
        h.store.delete(head)
        stack.undoAdvance()
        XCTAssertFalse(stack.contains(head))
        XCTAssertEqual(h.requests, 0)
    }

    func testDoubleClickOnlyDispatchesOneHead() throws {
        let h = try fixture()
        h.service.pasteNext(preferredTarget: .current)
        h.service.pasteNext(preferredTarget: .current)
        XCTAssertEqual(h.callbacks.count, 2)
        h.callbacks.reversed().forEach { $0() }
        XCTAssertEqual(h.requests, 1)
        XCTAssertEqual(h.store.pasteStack.queuedIDs.count, 1)
    }

    func testDeletedSnippetNeverDispatches() throws {
        let h = try fixture()
        let snippet = try XCTUnwrap(h.store.createSnippet(title: "demo", body: "snippet", category: nil))
        h.service.pastePlainText(snippet.body, preferredTarget: .current, snippet: snippet)
        h.store.deleteSnippet(snippet.id)
        try XCTUnwrap(h.callbacks.first)()
        XCTAssertEqual(h.requests, 0)
    }
}
