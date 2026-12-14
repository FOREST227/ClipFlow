import AppKit
import SwiftUI
import XCTest
@testable import ClipFlowApp

@MainActor
final class FanInspectorReturnTests: XCTestCase {
    private let wing = CGRect(x: 385, y: 56, width: 218, height: 270)
    private let center = CGRect(x: 225, y: 73, width: 186, height: 248)

    func testReversingAtAnyHeightStartsOnTheDisplayedSheetAndEndsAtTheCenter() {
        for height: CGFloat in [202, 280, 366] {
            let destination = CGRect(x: 144, y: 197 - height / 2, width: 348, height: height)
            let bounds = CGRect(origin: .zero, size: destination.size)
            for start: CGFloat in [0.03, 0.2, 0.48, 0.79, 1] {
                let path = FanInspectorReturn(openingRect: wing, restingRect: center, start: start)
                let first = path.frame(at: start, reduced: false)
                let opening = InspectorMotionValues.resolve(progress: start, reduceMotion: false, reduceTransparency: false)
                XCTAssertEqual(first.header, opening.chromeOpacity)
                XCTAssertEqual(first.content, opening.contentOpacity)
                XCTAssertEqual(first.paper, min(1, start / 0.10))
                XCTAssertEqual(first.depth, FanInspectorReturn.openingDepth(start))
                XCTAssertEqual(first.inkScaleY(for: path.transform(for: first, destination: destination, reduced: false)), 1)
                XCTAssertEqual(path.transform(for: first, destination: destination, reduced: false),
                    InspectorShellTransform.resolve(progress: start, sourceRectInWindow: wing,
                        destinationRectInWindow: destination, reduceMotion: false))
                var previous = first
                for i in 1...60 {
                    let frame = path.frame(at: start * (1 - CGFloat(i) / 60), reduced: false)
                    XCTAssertGreaterThanOrEqual(frame.travel, previous.travel)
                    XCTAssertLessThanOrEqual(frame.travel, 1)
                    XCTAssertLessThanOrEqual(frame.depth, previous.depth)
                    XCTAssertLessThanOrEqual(frame.paper, previous.paper)
                    XCTAssertLessThanOrEqual(frame.content, previous.content)
                    XCTAssertLessThanOrEqual(frame.header, previous.header)
                    let transform = path.transform(for: frame, destination: destination, reduced: false)
                    if frame.travel >= 0.25, transform.scaleY >= transform.scaleX {
                        XCTAssertEqual(transform.scaleY * frame.inkScaleY(for: transform), transform.scaleX, accuracy: 0.001)
                    }
                    previous = frame
                }
                XCTAssertEqual(previous.travel, 1)
                XCTAssertEqual([previous.depth, previous.paper, previous.content, previous.header], [0, 0, 0, 0])
                let rect = path.transform(for: previous, destination: destination, reduced: false).visualRect(in: bounds)
                XCTAssertEqual(rect.midX, center.midX - destination.minX, accuracy: 0.001)
                XCTAssertEqual(rect.midY, destination.maxY - center.midY, accuracy: 0.001)
                XCTAssertEqual(rect.width, center.width, accuracy: 0.001)
                XCTAssertEqual(rect.height, center.height, accuracy: 0.001)
            }
        }
    }

    func testReturnKeepsInkThroughMidpointAndSettlesBeforeUnlock() {
        let path = FanInspectorReturn(openingRect: wing, restingRect: center, start: 1)
        let middle = path.frame(at: 0.5, reduced: false)
        XCTAssertEqual(middle.travel, 0.75, accuracy: 0.001)
        XCTAssertGreaterThan(middle.content, 0.3)
        XCTAssertGreaterThan(middle.header, 0.3)
        XCTAssertLessThan(middle.depth, 0.5)
        let last = path.frame(at: 1.0 / 12, reduced: false)
        XCTAssertEqual([last.header, last.content, last.paper, last.depth], [0, 0, 0, 0])
        for p: CGFloat in [0, 0.1, 0.4, 0.9, 1] {
            let reduced = path.frame(at: p, reduced: true)
            XCTAssertEqual(reduced.depth, p)
            XCTAssertEqual(reduced.header, reduced.content)
            XCTAssertLessThanOrEqual(reduced.content, reduced.paper)
            XCTAssertLessThan(min(reduced.content, 1 - reduced.paper), 0.10)
            if p == 0 || p == 1 { XCTAssertEqual([reduced.content, reduced.paper], [p, p]) }
            XCTAssertEqual(path.transform(for: reduced, destination: wing, reduced: true), .identity)
        }
    }

    func testMissingItemCancelsHandoffAndCannotLeakIntoList() throws {
        let driver = ManualInspectorDriver()
        let presentation = InspectorPresentation(driver: driver)
        let anchor = InspectorSourceAnchor(rectInWindow: wing, fanRestingRect: center)
        var pastes = 0
        presentation.open(itemID: UUID(), reduceMotion: false, source: anchor)
        driver.finishLatest()
        presentation.dismiss(reduceMotion: false) { pastes += 1 }
        let stale = try XCTUnwrap(driver.runs.last)
        XCTAssertNotNil(presentation.motion.fanReturn)
        presentation.invalidateIfMissing(availableIDs: [])
        XCTAssertNil(presentation.motion.fanReturn)
        XCTAssertFalse(presentation.blocksBackground)
        presentation.open(itemID: UUID(), reduceMotion: false, source: InspectorSourceAnchor(rectInWindow: wing))
        driver.finishLatest()
        stale.update(0.25)
        stale.completion()
        XCTAssertEqual(presentation.motion.value, 1)
        XCTAssertEqual(pastes, 0)
        presentation.dismiss(reduceMotion: false)
        XCTAssertNil(presentation.motion.fanReturn)
        XCTAssertEqual(presentation.snapshot.sourceRectInWindow, wing)
        driver.finishLatest()
        presentation.open(itemID: UUID(), reduceMotion: true, source: anchor)
        driver.finishLatest()
        presentation.dismiss(reduceMotion: true) { pastes += 1 }
        XCTAssertEqual(try XCTUnwrap(driver.runs.last).duration, ClipFlowMotion.inspectorReduced)
        driver.finishLatest()
        driver.finishLatest()
        XCTAssertEqual(pastes, 1)
        XCTAssertNil(presentation.motion.fanReturn)
    }

    func testSpaceReturnsBothWingsToTheirSelectedCardAfterReordering() throws {
        _ = NSApplication.shared
        let context = try InspectorTestContext()
        defer { context.cleanup() }
        for index in 0..<8 { _ = try context.text("Test sheet \(index)") }
        let store = context.store
        let rows = store.hudItems(matching: "")
        let driver = ManualInspectorDriver()
        let presentation = InspectorPresentation(driver: driver)
        var pasted: [UUID] = []
        var panelCloses = 0
        let root = QuickPastePanelView(store: store, preferredTargetName: nil,
            onPaste: { pasted.append($0.id) }, onOpenLibrary: { XCTFail() }, onClose: { panelCloses += 1 },
            inspector: presentation, initialMode: .fan, initialSelectionID: rows[3].id)
            .environment(\.inspectorMotionPolicy, InspectorMotionPolicy(reduceMotion: false, reduceTransparency: false))
        let host = NSHostingController(rootView: root)
        let window = NSWindow(contentViewController: host)
        window.isReleasedWhenClosed = false
        window.ignoresMouseEvents = true
        window.orderBack(nil)
        window.makeFirstResponder(nil)
        defer { presentation.reset(); window.close() }
        func pump(_ seconds: Double = 0.05) {
            RunLoop.main.run(until: Date().addingTimeInterval(seconds))
            host.view.layoutSubtreeIfNeeded()
        }
        pump(0.35)
        let monitor = try XCTUnwrap(InspectorTestContext.descendants(host.view, CarouselPointerMonitorView.self).first)
        let keys = try XCTUnwrap(InspectorTestContext.descendants(host.view, ListKeyCommandView.self).first)
        let resting = try XCTUnwrap(monitor.cardRectInWindow(for: rows[3].id))
        let space = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: 2, windowNumber: window.windowNumber, context: nil, characters: " ",
            charactersIgnoringModifiers: " ", isARepeat: false, keyCode: 49))
        for (offset, index) in [(-1, 2), (2, 4)] {
            let target = rows[index].id
            monitor.onHoverChanged(target)
            InspectorTestContext.settle(until: { monitor.focusedSlotDelta == CGFloat(offset) })
            let wing = try XCTUnwrap(monitor.cardRectInWindow(for: target))
            XCTAssertGreaterThan(abs(wing.midX - resting.midX), 80)
            XCTAssertTrue(keys.handle(space))
            XCTAssertEqual(presentation.snapshot.itemID, target)
            XCTAssertEqual(presentation.snapshot.sourceRectInWindow, wing, "Keep the existing opening anchor")
            driver.finishLatest(); pump(0.28)
            if offset == 2 { store.togglePin(target); pump(0.25) }
            XCTAssertTrue(keys.handle(space))
            XCTAssertEqual(presentation.snapshot.phase, .closing)
            let landing = try XCTUnwrap(presentation.snapshot.sourceRectInWindow)
            XCTAssertEqual(landing.midX, resting.midX, accuracy: 0.5)
            XCTAssertEqual(landing.midY, resting.midY, accuracy: 0.5)
            XCTAssertEqual(landing.width, resting.width, accuracy: 0.5)
            XCTAssertEqual(landing.height, resting.height, accuracy: 0.5)
            driver.emit(0.001); pump()
            XCTAssertTrue(monitor.isBlocked)
            XCTAssertTrue(monitor.targets.isEmpty)
            XCTAssertTrue(pasted.isEmpty)
            driver.finishLatest(); pump()
            XCTAssertFalse(monitor.isBlocked)
            XCTAssertEqual(monitor.focusedTargetID, target, "The visible card must match the selection on the first unblocked frame")
            XCTAssertFalse(monitor.isInteracting)
            XCTAssertEqual(panelCloses, 0)
            XCTAssertTrue(keys.onCommand(.activate))
            XCTAssertEqual(pasted.last, target)
            XCTAssertEqual(panelCloses, 1, "Only an intentional paste closes the panel")
            panelCloses = 0
            pasted.removeAll()
        }
        // Reverse an opening with Escape. Neither repeated Space nor Escape
        // may restart the clock, dismiss the panel, or paste behind the sheet.
        let bridge = try XCTUnwrap(InspectorTestContext.descendants(host.view, InspectorEscapeView.self).first)
        let escape = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: 3, windowNumber: window.windowNumber, context: nil, characters: "\u{1b}",
            charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53))
        for useEscape in [true, false] {
            XCTAssertTrue(keys.handle(space))
            driver.emit(0.48)
            pump()
            XCTAssertTrue(useEscape ? bridge.handleEscape(escape) : keys.handle(space))
            let runCount = driver.runs.count
            XCTAssertEqual(presentation.snapshot.phase, .closing)
            XCTAssertEqual(presentation.motion.fanReturn?.start, 0.48)
            XCTAssertEqual(try XCTUnwrap(driver.runs.last).duration, ClipFlowMotion.inspectorClose * 0.48, accuracy: 0.001)
            driver.emit(0.1)
            pump()
            XCTAssertTrue(keys.handle(space))
            XCTAssertTrue(bridge.handleEscape(escape))
            XCTAssertEqual(driver.runs.count, runCount)
            XCTAssertEqual(presentation.motion.value, 0.1)
            XCTAssertFalse(keys.onCommand(.activate))
            XCTAssertTrue(pasted.isEmpty)
            XCTAssertTrue(monitor.isBlocked)
            driver.finishLatest()
            pump()
            XCTAssertEqual(presentation.snapshot.phase, .closed)
            XCTAssertNil(presentation.motion.fanReturn)
            XCTAssertFalse(monitor.isBlocked)
            XCTAssertEqual(monitor.focusedTargetID, rows[4].id)
            XCTAssertEqual(panelCloses, 0)
        }
    }
}
