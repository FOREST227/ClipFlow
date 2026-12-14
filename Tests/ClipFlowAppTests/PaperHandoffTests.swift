import AppKit
import SwiftUI
import XCTest
@testable import ClipFlowApp

private final class HandoffPayloadProbe: SensitivePayloadRepository {
    private(set) var reads = 0
    func load(account: String) throws -> SensitivePayload? { reads += 1; return nil }
    func save(_ payload: SensitivePayload, account: String) throws { XCTFail("Unexpected payload write") }
    func delete(account: String) { XCTFail("Unexpected payload removal") }
}

@MainActor
final class PaperHandoffTests: XCTestCase {
    func testFanShowsLockedRowWhenHistoryListFirstOpens() throws {
        try checkHandoff(filtered: false)
    }

    func testFanShowsLockedRowAfterReplacingExistingListFilter() throws {
        try checkHandoff(filtered: true)
    }

    private func checkHandoff(filtered: Bool) throws {
        _ = NSApplication.shared
        let suite = "PaperHandoff.\(UUID().uuidString)"
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        let now = Date()
        var rows = (0..<20).map { index -> ClipboardItem in
            var row = ClipboardClassifier.makeItem(text: "123456", sourceApp: "Demo", sourceBundleID: nil,
                                                   autoProtectSecrets: true, existingItem: nil)
            row.createdAt = now.addingTimeInterval(-Double(index))
            row.capturedAt = row.createdAt
            row.privacy = .vault
            row.kind = .secret
            row.secretPayloadRef = row.id.uuidString
            row.fullText = ""
            row.snippet = ""
            return row
        }
        let target = rows[14]
        var plain = ClipboardClassifier.makeItem(text: "ordinary example", sourceApp: "Demo", sourceBundleID: nil,
                                                autoProtectSecrets: false, existingItem: nil)
        plain.createdAt = now.addingTimeInterval(-30)
        plain.capturedAt = plain.createdAt
        rows.append(plain)
        try JSONEncoder().encode(rows).write(to: root.appendingPathComponent("history.json"))
        let repo = HandoffPayloadProbe()
        let trust = RecordingAccessibilityTrust(trusted: false)
        let store = ClipFlowStore(storageDirectory: root, defaults: defaults, syncDirectory: root,
                                  payloadRepository: repo, accessibility: trust)
        defer { store.flushPendingPersistenceForTests() }
        store.libraryViewMode = .list
        XCTAssertEqual(store.hudItems(matching: "").firstIndex { $0.id == target.id }, 14)
        XCTAssertTrue(try XCTUnwrap(store.item(withID: target.id)).needsExplicitReveal)

        var history: NSWindow?
        defer { history?.close() }
        func mountList() {
            let view = LibraryView(store: store, palette: .resolve(for: .light), onInspectItem: { _ in XCTFail() })
            let host = NSHostingController(rootView: view.frame(width: 520, height: 460))
            let window = NSWindow(contentViewController: host)
            window.isReleasedWhenClosed = false
            history = window
            window.orderFront(nil)
        }
        func list() -> HistoryRowScrollView? {
            guard let rootView = history?.contentView else { return nil }
            return InspectorTestContext.descendants(rootView, HistoryRowScrollView.self).first
        }
        if filtered {
            store.selectedCategory = .text
            store.searchText = "ordinary"
            mountList()
            InspectorTestContext.settle(until: { list()?.contentView.bounds.height ?? 0 > 100 })
            let document = try XCTUnwrap(list()?.documentView as? HistoryRowDocument)
            XCTAssertEqual(document.items.map(\.id), [plain.id])
        }
        var opened = 0
        var closed = 0
        let fan = QuickPastePanelView(store: store, preferredTargetName: nil,
            onPaste: { _ in XCTFail("A locked handoff cannot paste") },
            onOpenLibrary: {
                opened += 1
                if history == nil { mountList() }
            }, onClose: { closed += 1 }, initialMode: .fan, initialSelectionID: target.id)
        let host = NSHostingController(rootView: fan)
        let window = NSWindow(contentViewController: host)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.orderFront(nil)
        InspectorTestContext.settle(until: {
            InspectorTestContext.descendants(host.view, CarouselPointerMonitorView.self).first?.focusedTargetID == target.id
        })
        let keys = try XCTUnwrap(InspectorTestContext.descendants(host.view, ListKeyCommandView.self).first)
        XCTAssertTrue(keys.onCommand(.activate))
        XCTAssertEqual(opened, 1)
        XCTAssertEqual(closed, 1)
        XCTAssertEqual(store.selectedItemID, target.id)
        XCTAssertEqual(store.filteredItems.firstIndex { $0.id == target.id }, 14)
        func targetIsVisible() -> Bool {
            guard let scroll = list(), let document = scroll.documentView as? HistoryRowDocument,
                  let row = document.subviews.first(where: { $0.identifier?.rawValue == target.id.uuidString })
            else { return false }
            let clip = scroll.contentView.bounds
            return row.frame.height > 0 && clip.minY <= row.frame.minY + 1 && clip.maxY >= row.frame.maxY - 1
        }
        InspectorTestContext.settle(until: targetIsVisible)
        XCTAssertTrue(targetIsVisible(), "The fifteenth locked card must appear inside the list viewport")
        let scroll = try XCTUnwrap(list())
        // A refreshed list must respect subsequent scrolling, even while the target is selected.
        scroll.contentView.scroll(to: .zero)
        scroll.reflectScrolledClipView(scroll.contentView)
        store.lastCaptureStatus = "Refreshed"
        RunLoop.main.run(until: Date().addingTimeInterval(0.15))
        XCTAssertEqual(scroll.contentView.bounds.minY, 0, accuracy: 1)
        store.select(rows[17])
        store.lastCaptureStatus = "Selected without a reveal request"
        RunLoop.main.run(until: Date().addingTimeInterval(0.15))
        XCTAssertEqual(scroll.contentView.bounds.minY, 0, accuracy: 1)
        XCTAssertTrue(store.revealedItemIDs.isEmpty)
        XCTAssertNil(store.pendingReveal)
        XCTAssertEqual(repo.reads, 0)
        XCTAssertFalse(trust.prompts.contains(true))
    }
}
