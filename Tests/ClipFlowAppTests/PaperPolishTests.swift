import AppKit
import Combine
import SwiftUI
import XCTest
@testable import ClipFlowApp

@MainActor
final class PaperPolishTests: XCTestCase {
    func testShortSheetsUseTheAvailableWidthAndWideSheetsKeepTheirColumns() {
        let natural: [CGFloat] = [76, 68, 56]
        let filled = SpreadsheetGridView.fittedColumns(natural, availableWidth: 397.5)
        XCTAssertEqual(filled.reduce(0, +), 397)
        XCTAssertTrue(zip(filled, natural).allSatisfy { $0 >= $1 && $0.rounded() == $0 })
        XCTAssertEqual(SpreadsheetGridView.fittedColumns(natural, availableWidth: 150), natural)
        XCTAssertEqual(SpreadsheetGridView.fittedColumns([56], availableWidth: 555), [220])
        XCTAssertEqual(SpreadsheetGridView.fittedColumns([], availableWidth: 555), [])
    }

    func testDialHandlesEmptyAndSinglePinnedHistory() throws {
        XCTAssertEqual(FolioTimeDialView.buildAnchors(for: []), [])
        let context = try InspectorTestContext()
        defer { context.cleanup() }
        var pinned = try context.text("置顶便签")
        pinned.pinned = true
        let anchors = FolioTimeDialView.buildAnchors(for: [pinned])
        XCTAssertEqual(anchors.map(\.label), ["置顶"])
        XCTAssertEqual(anchors.first?.fraction, 0)
    }

    func testCompactAndRegularDeckReserveReadableSpaceAndCompleteLabels() {
        for height in stride(from: CGFloat(390), through: 780, by: 4) {
            for position in 0...12 {
                let layout = FolioDeckLayout(height: height, count: 13, progress: CGFloat(position))
                XCTAssertGreaterThanOrEqual(layout.visibleEdge - layout.top, 244)
                XCTAssertGreaterThanOrEqual(layout.rearStep, 24)
                XCTAssertGreaterThanOrEqual(layout.frontStep, 24)
                XCTAssertEqual(layout.opacity(at: CGFloat(layout.rearCount + 1)), 0)
                XCTAssertEqual(layout.opacity(at: -CGFloat(layout.frontCount + 1)), 0)
                XCTAssertFalse(layout.isExposed(-CGFloat(layout.frontCount + 1)))
                XCTAssertTrue(layout.isExposed(CGFloat(layout.rearCount)))
            }
        }
        let last = FolioDeckLayout(height: 408, count: 12, progress: 11)
        let penultimate = FolioDeckLayout(height: 408, count: 12, progress: 10.99)
        XCTAssertEqual(last.visibleEdge - penultimate.visibleEdge, 0.28, accuracy: 0.01)
        XCTAssertEqual(last.rearCount, 2)
        XCTAssertEqual(FolioDeckLayout(height: 630, count: 15, progress: 6).rearCount, 5)
    }

    func testHeadingDoesNotEatAHashTagOrCode() {
        let note = PaperFanText(text: "# 周报\n\n今日安排", kind: .text)
        XCTAssertEqual(note.heading, "周报")
        XCTAssertEqual(note.body, "今日安排")
        XCTAssertEqual(PaperFanText(text: "#527966\n松绿", kind: .text).heading, "#527966")
        let code = "#if DEBUG\nprint(1)\n#endif"
        XCTAssertEqual(PaperFanText(text: code, kind: .code).body, code)
        XCTAssertNil(PaperFanText(text: "一行文本", kind: .text).heading)
        XCTAssertEqual(PaperFanText(text: "\n\n文本", kind: .text).body, "\n\n文本")
        let list = PaperFanText(text: "# 周报\n## 进展\n- **已发布**\n#527966", kind: .text)
        XCTAssertEqual(list.body, "进展\n• 已发布\n#527966")
        for raw in ["#527966", "-12.5", "--all", "#if DEBUG", "file_name", "https://example.org/a_b#test"] {
            XCTAssertEqual(FolioTimeDeckView.fastFirstLine(of: raw), raw)
            XCTAssertEqual(ClipboardCardSummary.plainFirstLine(of: raw), raw)
        }
    }

    func testSensitiveLabelsAndExpiryTakePrecedenceOverPinning() throws {
        let context = try InspectorTestContext()
        defer { context.cleanup() }
        var row = try context.text("示例编号")
        row.privacy = .vault
        row.kind = .secret
        row.localOnly = true
        row.pinned = true
        context.store.revealedItemIDs.insert(row.id)
        XCTAssertEqual(PasteStackTrayView.shortLabel(for: row, store: context.store), "敏感记录")
        XCTAssertEqual(PaperRecordInfo(item: row, transient: false).retention, "不计入条数上限")
        XCTAssertEqual(PaperRecordInfo(item: row, transient: true).storage, "仅暂存于内存")
        row = row.applyingExpirationPolicy(enabled: true)
        XCTAssertEqual(PaperRecordInfo(item: row, transient: false).retention, "复制后 5 分钟")
        context.store.revealedItemIDs.removeAll()
        row.fullText = "不参与朗读\t示例\n第一列\t第二列"
        row.labels = ["表格"]
        XCTAssertFalse(ClipboardCardSummary.accessibilitySummary(for: row, store: context.store,
                                                                fallback: row.fullText).contains("不参与朗读"))
    }

    func testNewNavigationSupersedesOlderGlideIncludingImmediateReverse() {
        let model = CarouselScrollModel()
        var stale = 0
        model.animateTo(index: 3, maxIndex: 9, reduceMotion: false) { _ in stale += 1 }
        model.followSelection(index: 4, count: 10, immediate: false)
        model.followSelection(index: 0, count: 10, immediate: false)
        InspectorTestContext.settle(until: { !model.isInteracting })
        XCTAssertFalse(model.isInteracting)
        XCTAssertEqual(model.progress, 0)
        XCTAssertEqual(stale, 0)
        model.followSelection(index: 9, count: 10, immediate: true)
        XCTAssertEqual(model.nearestIndex, 9)
    }

    func testDeckSelectionTracksPinnedItemOutsideTheOldMountRange() throws {
        _ = NSApplication.shared
        let context = try InspectorTestContext()
        defer { context.cleanup() }
        for i in 1...14 { _ = try context.text("纸张 \(i)") }
        let store = context.store
        let row = store.filteredItems[10]
        store.select(row)
        let extraction = CardExtractionModel()
        let view = LibraryView(store: store, palette: .resolve(for: .light), deckExtraction: extraction,
                               onInspectItem: { _ in })
        let host = NSHostingController(rootView: view.frame(width: 520, height: 478))
        let window = NSWindow(contentViewController: host)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.orderFront(nil)
        pump()
        let dial = try XCTUnwrap(InspectorTestContext.descendants(host.view, TimeDialScrubNSView.self).first)
        XCTAssertGreaterThan(dial.beadCenter.y, dial.insetY + 100)
        extraction.expand(itemID: row.id, reduceMotion: true)
        pump()
        store.togglePin(row.id)
        pump()
        XCTAssertEqual(store.filteredItems.first?.id, row.id)
        XCTAssertEqual(extraction.targetItemID, row.id)
        XCTAssertEqual(dial.beadCenter.y, dial.insetY, accuracy: 1)
        XCTAssertEqual(store.selectedItemID, row.id)
    }

    func testRapidFanKeysUpdateBothVisibleAndPastedCard() throws {
        _ = NSApplication.shared
        let context = try InspectorTestContext()
        defer { context.cleanup() }
        for i in 1...9 { _ = try context.text("翻页 \(i)") }
        let rows = context.store.hudItems(matching: "")
        let probe = InspectorHUDProbe()
        let view = QuickPastePanelView(store: context.store, preferredTargetName: nil,
            onPaste: { probe.pasted.append($0.id) }, onOpenLibrary: {}, onClose: {}, initialMode: .fan)
        let host = NSHostingController(rootView: view)
        let window = NSWindow(contentViewController: host)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(nil)
        pump()
        let monitor = try XCTUnwrap(InspectorTestContext.descendants(host.view, CarouselPointerMonitorView.self).first)
        let keys = try XCTUnwrap(InspectorTestContext.descendants(host.view, ListKeyCommandView.self).first)
        func press(_ key: UInt16) throws {
            let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: 1, windowNumber: window.windowNumber, context: nil, characters: "",
                charactersIgnoringModifiers: "", isARepeat: false, keyCode: key))
            XCTAssertTrue(keys.handle(event))
        }
        try press(125)
        pump(0.035)
        try press(125)
        try press(125)
        try press(126)
        InspectorTestContext.settle(until: { monitor.focusedTargetID == rows[2].id && !monitor.isInteracting })
        XCTAssertEqual(monitor.focusedTargetID, rows[2].id)
        try press(36)
        XCTAssertEqual(probe.pasted, [rows[2].id])
    }

    func testInspectorReturnsHoveredFanCardToKeyboardFocus() throws {
        _ = NSApplication.shared
        let context = try InspectorTestContext()
        defer { context.cleanup() }
        for i in 1...6 { _ = try context.text("扇面 \(i)") }
        let rows = context.store.hudItems(matching: "")
        let inspector = InspectorPresentation(driver: AppKitInspectorAnimationDriver())
        let probe = InspectorHUDProbe()
        let view = QuickPastePanelView(store: context.store, preferredTargetName: nil,
            onPaste: { probe.pasted.append($0.id) }, onOpenLibrary: {}, onClose: {},
            inspector: inspector, initialMode: .fan, initialSelectionID: rows[2].id)
        let host = NSHostingController(rootView: view)
        let window = NSWindow(contentViewController: host)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(nil)
        pump(0.35)
        let monitor = try XCTUnwrap(InspectorTestContext.descendants(host.view, CarouselPointerMonitorView.self).first)
        let keys = try XCTUnwrap(InspectorTestContext.descendants(host.view, ListKeyCommandView.self).first)
        XCTAssertEqual(monitor.focusedTargetID, rows[2].id)
        monitor.onHoverChanged(rows[3].id)
        InspectorTestContext.settle(until: { monitor.focusedSlotDelta == 1 })
        XCTAssertEqual(monitor.focusedTargetID, rows[3].id)
        XCTAssertTrue(keys.onCommand(.toggleDetails))
        InspectorTestContext.settle(until: { monitor.isBlocked })
        XCTAssertEqual(inspector.snapshot.itemID, rows[3].id)
        inspector.dismiss(reduceMotion: true)
        InspectorTestContext.settle(until: { !monitor.isBlocked })
        XCTAssertNil(monitor.currentHoveredID)
        XCTAssertEqual(monitor.focusedSlotDelta, 0)
        XCTAssertEqual(monitor.focusedTargetID, rows[3].id)
        XCTAssertTrue(keys.onCommand(.activate))
        XCTAssertEqual(probe.pasted, [rows[3].id])
    }

    private func pump(_ seconds: TimeInterval = 0.16) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }

    private func click(_ view: NSView, window: NSWindow) throws {
        let point = view.convert(CGPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
        func event(_ type: NSEvent.EventType) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                timestamp: 20, windowNumber: window.windowNumber, context: nil,
                eventNumber: 1, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0))
        }
        NSApp.postEvent(try event(.leftMouseUp), atStart: true)
        window.sendEvent(try event(.leftMouseDown))
        if let up = NSApp.nextEvent(matching: .leftMouseUp, until: .distantPast,
                                    inMode: .default, dequeue: true) { window.sendEvent(up) }
        pump(0.28)
    }

    func testCompactPrivacyFooterKeepsSaveVisibleAndCommitsOnlyValidChanges() throws {
        _ = NSApplication.shared
        let context = try InspectorTestContext()
        defer { context.cleanup() }
        let store = context.store
        let original = ["com.example.previous"]
        store.excludedBundleIDs = original
        let controller = MainWindowController(store: store, locale: Locale(identifier: "zh-Hans"), initialPage: .settings)
        let window = try XCTUnwrap(controller.window)
        defer { window.close() }
        let size = NSSize(width: 620, height: 560)
        window.setContentSize(size)
        controller.navigation.selectSettings(.privacy)
        window.makeKeyAndOrderFront(nil)
        pump(0.35)

        let root = try XCTUnwrap(window.contentView)
        XCTAssertEqual(window.contentRect(forFrameRect: window.frame).size, size)
        let draft = controller.navigation.settingsDraft
        let rules = try XCTUnwrap(InspectorTestContext.descendants(root, ExclusionListScrollView.self).first)
        let editor = try XCTUnwrap(rules.documentView as? NSTextView)
        let key = ClipFlowStore.Keys.excludedBundleIDs
        var writes = 0
        let observation = store.$excludedBundleIDs.dropFirst().sink { _ in writes += 1 }
        defer { observation.cancel() }

        func saveButton() throws -> NSView {
            let identifier = NSUserInterfaceItemIdentifier("ClipFlowSettings.saveRules")
            let anchor = try XCTUnwrap(InspectorViewLocator.find(identifier, in: root))
            XCTAssertFalse(anchor.isHiddenOrHasHiddenAncestor)
            XCTAssertFalse(anchor.bounds.isEmpty)
            XCTAssertNil(anchor.enclosingScrollView, "The save button must stay outside the scrolling settings page")
            XCTAssertTrue(root.bounds.contains(anchor.convert(anchor.bounds, to: root)))
            return anchor
        }
        func edit(_ value: String) {
            XCTAssertTrue(window.makeFirstResponder(editor))
            editor.insertText(value, replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
            pump()
            XCTAssertEqual(draft.excludedAppsText, value)
            XCTAssertNil(draft.exclusionError)
        }

        let initial = try saveButton()
        let footerY = initial.convert(initial.bounds, to: nil).midY
        XCTAssertLessThan(footerY, 64)
        edit("InvalidApp")
        try click(saveButton(), window: window)
        XCTAssertEqual(draft.exclusionError, ExcludedAppRules.invalidMessage(["InvalidApp"]))
        XCTAssertEqual(store.excludedBundleIDs, original)
        XCTAssertEqual(context.defaults.stringArray(forKey: key), original)
        XCTAssertEqual(writes, 0)
        let withError = try saveButton()
        XCTAssertEqual(withError.convert(withError.bounds, to: nil).midY, footerY, accuracy: 1)

        let valid = "com.example.preview"
        edit("  \(valid)  ")
        XCTAssertEqual(store.excludedBundleIDs, original)
        XCTAssertEqual(writes, 0)
        try click(saveButton(), window: window)
        XCTAssertEqual(store.excludedBundleIDs, [valid])
        XCTAssertEqual(context.defaults.stringArray(forKey: key), [valid])
        XCTAssertEqual(draft.excludedAppsText, ExcludedAppRules.normalizedText(store.excludedBundleIDs))
        XCTAssertEqual(editor.string, valid)
        XCTAssertNil(draft.exclusionError)
        XCTAssertEqual(writes, 1)
        let saved = try saveButton()
        XCTAssertEqual(saved.convert(saved.bounds, to: nil).midY, footerY, accuracy: 1)
        try click(saved, window: window)
        XCTAssertEqual(writes, 1, "An unchanged draft must not write the rules again")
    }

    func testCompactLockedInspectorShowsInfoAndHandsOffWithoutUnlocking() throws {
        _ = NSApplication.shared
        let context = try InspectorTestContext()
        defer { context.cleanup() }
        let store = context.store
        var row = try context.text("仅用于临时预览")
        row.fullText = ""
        row.snippet = ""
        row.kind = .secret
        row.privacy = .vault
        row.localOnly = true
        row.secretPayloadRef = "demo"
        row = row.applyingExpirationPolicy(enabled: true)
        var requests = 0
        let view = HUDInspectorOverlay(item: row, store: store, onClose: {}, onPaste: { XCTFail() },
                                       onOpenProtected: { requests += 1 })
            .frame(width: 352, height: 372)
        let host = NSHostingController(rootView: view)
        let window = NSWindow(contentViewController: host)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.makeKeyAndOrderFront(nil)
        pump()
        func anchor(_ name: String) throws -> NSView {
            try XCTUnwrap(InspectorViewLocator.find(NSUserInterfaceItemIdentifier(name), in: host.view))
        }
        let start = try anchor("ClipFlowInspector.preview").bounds.height
        try click(anchor("ClipFlowInspector.info"), window: window)
        let preview = try anchor("ClipFlowInspector.preview").bounds.height
        XCTAssertLessThan(preview, start)
        XCTAssertGreaterThanOrEqual(preview, 90)
        let card = try anchor(InspectorAnchor.card)
        let reveal = try anchor(InspectorAnchor.action(.reveal))
        let bounds = reveal.convert(reveal.bounds, to: card)
        XCTAssertTrue(card.bounds.contains(bounds))
        print("Compact locked detail 340x360: preview before=\(start) expanded=\(preview) reveal=\(bounds)")
        if let dir = ProcessInfo.processInfo.environment["CLIPFLOW_DETAIL_PROBE"] {
            let shot = try XCTUnwrap(host.view.bitmapImageRepForCachingDisplay(in: host.view.bounds))
            host.view.cacheDisplay(in: host.view.bounds, to: shot)
            try XCTUnwrap(shot.representation(using: .png, properties: [:]))
                .write(to: URL(fileURLWithPath: dir).appendingPathComponent("quick-locked.png"))
        }
        try click(reveal, window: window)
        XCTAssertEqual(requests, 1)
        XCTAssertNil(store.pendingReveal)
        XCTAssertFalse(store.isRevealed(row))
    }
}
