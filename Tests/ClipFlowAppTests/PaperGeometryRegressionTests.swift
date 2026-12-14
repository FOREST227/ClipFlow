import AppKit
import XCTest
@testable import ClipFlowApp

@MainActor
final class PaperGeometryRegressionTests: XCTestCase {
    func testWingDetailStartsAtTheVisiblePaperBounds() throws {
        _ = NSApplication.shared
        let frame = NSRect(x: 0, y: 0, width: 640, height: 320)
        let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let view = CarouselPointerMonitorView(frame: frame)
        window.contentView = view
        defer { window.close() }
        view.stageSize = frame.size
        let id = UUID()
        for delta: CGFloat in [-2, -1, 0, 1, 2] {
            view.targets = [CarouselHitTarget(id: id, delta: delta)]
            let visual = try XCTUnwrap(view.cardRectInWindow(for: id))
            let scale = QuickPasteFanDeckView.interpolatedScale(focusDist: abs(delta))
            let angle = CGFloat(QuickPasteFanDeckView.interpolatedAngle(focusDelta: delta)) * CGFloat.pi / 180
            let projectedWidth = view.cardWidth * abs(cos(angle))
            let projectedHeight = view.cardHeight * abs(sin(angle))
            let width = scale * (projectedWidth + projectedHeight)
            XCTAssertEqual(visual.width, width, accuracy: 0.01)
            let x = frame.width / 2 + QuickPasteFanDeckView.interpolatedX(
                slotDelta: delta, inner: view.innerOffset, outer: view.outerOffset)
            XCTAssertEqual(visual.midX, x + sin(angle) * view.cardHeight / 2, accuracy: 0.01)
        }
    }

    func testFarWingDoesNotSnapInAndOutOfExistence() {
        let inside = QuickPasteFanDeckView.interpolatedVisibility(absSlot: 2.649)
        let outside = QuickPasteFanDeckView.interpolatedVisibility(absSlot: 2.651)
        XCTAssertLessThan(abs(inside - outside), 0.03)
        XCTAssertEqual(QuickPasteFanDeckView.interpolatedVisibility(absSlot: 2), 1)
        XCTAssertEqual(QuickPasteFanDeckView.interpolatedVisibility(absSlot: 3), 0)
    }
}
