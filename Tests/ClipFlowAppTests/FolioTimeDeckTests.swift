import AppKit
import Combine
import SwiftUI
import XCTest
@testable import ClipFlowApp

@MainActor
final class FolioTimeDeckTests: XCTestCase {
    private func makeStore() throws -> (ClipFlowStore, URL, UserDefaults, String) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "ClipFlowFolioTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let store = ClipFlowStore(storageDirectory: directory, defaults: defaults)
        return (store, directory, defaults, suite)
    }

    func testDefaultLibraryViewModeIsDeckAndPersists() throws {
        let (store, directory, defaults, suite) = try makeStore()
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        XCTAssertEqual(store.libraryViewMode, .deck)
        store.libraryViewMode = .list
        let reloaded = ClipFlowStore(storageDirectory: directory, defaults: defaults)
        XCTAssertEqual(reloaded.libraryViewMode, .list)
    }

    func testPasteStackSequentialFIFOPopAutoCollectAndPruning() throws {
        let (store, directory, defaults, suite) = try makeStore()
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }

        store.pasteStack.autoCollectEnabled = true
        store.ingestCopiedText("First snippet", sourceApp: "Xcode", sourceBundleID: nil)
        store.ingestCopiedText("Second snippet", sourceApp: "Safari", sourceBundleID: nil)
        store.ingestCopiedText("Third snippet", sourceApp: "Notes", sourceBundleID: nil)

        let queued = store.pasteStack.queuedItems(from: store.items)
        XCTAssertEqual(queued.map(\.fullText), ["First snippet", "Second snippet", "Third snippet"])

        // Deleting middle item automatically prunes it from Paste Stack
        store.delete(queued[1].id)
        XCTAssertEqual(store.pasteStack.queuedItems(from: store.items).map(\.fullText), ["First snippet", "Third snippet"])

        // Only the current head can advance. Repeating its completion is harmless.
        let first = queued[0], third = queued[2]
        store.pasteStack.advance(third.id)
        XCTAssertEqual(store.pasteStack.queuedIDs, [first.id, third.id])
        store.pasteStack.advance(first.id)
        store.pasteStack.advance(first.id)
        XCTAssertEqual(store.pasteStack.queuedIDs, [third.id])
        store.pasteStack.advance(third.id)
        XCTAssertTrue(store.pasteStack.queuedIDs.isEmpty)
    }

    func testFolioTimeDeckRendersAndSwitchesSelectionWithoutStoreBroadcast() throws {
        _ = NSApplication.shared
        let (store, directory, defaults, suite) = try makeStore()
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }

        for index in 0..<6 {
            store.ingestCopiedText("func step\(index)() {}", sourceApp: "Xcode", sourceBundleID: nil)
        }

        let controller = MainWindowController(store: store, locale: Locale(identifier: "zh-Hans"))
        let window = try XCTUnwrap(controller.window)
        window.orderFront(nil)
        defer { window.close() }
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))

        var storeBroadcasts = 0
        let obs = store.objectWillChange.sink { storeBroadcasts += 1 }
        let filtered = store.filteredItems
        for item in filtered {
            store.select(item)
            store.pasteStack.toggle(item.id)
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
        XCTAssertEqual(storeBroadcasts, 0, "Flipping deck cards or queuing into Paste Stack must not broadcast global ClipFlowStore changes")
        withExtendedLifetime(obs) {}
    }

    func testScreenEdgePeekDockingCollapsesAndRestoresWindowFrame() throws {
        _ = NSApplication.shared
        let (store, directory, defaults, suite) = try makeStore()
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }

        let controller = MainWindowController(store: store, locale: Locale(identifier: "zh-Hans"))
        let window = try XCTUnwrap(controller.window)
        window.setFrameOrigin(NSPoint(x: 220, y: 180))
        window.orderFront(nil)
        defer { window.close() }

        let initialFrame = window.frame
        XCTAssertFalse(controller.navigation.isEdgeDocked)

        controller.setEdgeDocked(true, animated: false)
        XCTAssertTrue(controller.navigation.isEdgeDocked)
        XCTAssertFalse(window.isVisible)
        let peekPanel = try XCTUnwrap(controller.edgePeekPanel)
        XCTAssertTrue(peekPanel.isVisible)
        XCTAssertEqual(peekPanel.frame.width, MainWindowController.edgePeekVisibleWidth, accuracy: 1)

        controller.setEdgeDocked(false, animated: false)
        XCTAssertFalse(controller.navigation.isEdgeDocked)
        XCTAssertNil(controller.edgePeekPanel)
        XCTAssertTrue(window.isVisible)
        XCTAssertEqual(window.frame.origin.x, initialFrame.origin.x, accuracy: 1)
    }

    func testHexSwatchParserAndCountdownFormatting() {
        let parsed = HexSwatchParser.parse(from: "Brand token #527966")
        XCTAssertEqual(parsed?.hex, "#527966")
        XCTAssertNil(HexSwatchParser.parse(from: "No color here"))
        XCTAssertEqual(ExpiryCountdownRing.format(seconds: 258), "04:18")
        XCTAssertEqual(ExpiryCountdownRing.format(seconds: 0), "00:00")
    }

    func testTimeDialAnchorsDeduplicateIdenticalTimestamps() throws {
        let (store, directory, defaults, suite) = try makeStore()
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        for i in 1...9 {
            store.ingestCopiedText("Note \(i)", sourceApp: "Notes", sourceBundleID: nil)
        }
        let anchors = FolioTimeDialView.buildAnchors(for: store.items)
        XCTAssertEqual(anchors.count, 4)
        XCTAssertEqual(anchors.first?.label, "现在")
        let uniqueLabels = Set(anchors.map(\.label))
        XCTAssertEqual(uniqueLabels.count, anchors.count, "Time dial anchors must never repeat identical relative-time strings")
    }

    func testPrewarmQuickPasteAssetsHandlesOutOfBoundsIndicesSafely() throws {
        let (store, directory, defaults, suite) = try makeStore()
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        for i in 1...60 {
            store.ingestCopiedText("Entry \(i)", sourceApp: "Notes", sourceBundleID: nil)
        }
        // Center index exceeding quickPasteItems cap (50), negative indices, and zero limit must never trap.
        store.prewarmQuickPasteAssets(around: 59, limit: 16)
        store.prewarmQuickPasteAssets(around: 999, limit: 16)
        store.prewarmQuickPasteAssets(around: -10, limit: 16)
        store.prewarmQuickPasteAssets(around: 59, limit: 16, in: store.items)
        store.prewarmQuickPasteAssets(around: 0, limit: 0)
    }

    func testHorizontalScrollStaysInsideWideSheetEvenAtItsEdges() throws {
        _ = NSApplication.shared
        let bounds = NSRect(x: 0, y: 0, width: 420, height: 220)
        let window = NSWindow(contentRect: bounds, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let sheet = NSScrollView(frame: bounds)
        let document = NSView(frame: NSRect(x: 0, y: 0, width: 1050, height: 128))
        sheet.documentView = document
        let monitor = FolioDeckScrollMonitorView(frame: bounds)
        let content = try XCTUnwrap(window.contentView)
        content.addSubview(sheet)
        content.addSubview(monitor)
        window.orderFront(nil)
        content.layoutSubtreeIfNeeded()
        var steps: [Int] = []
        monitor.onStep = { steps.append($0) }
        func horizontal(_ delta: CGFloat) -> NSEvent {
            TestScrollWheelEvent(windowNumber: window.windowNumber, point: NSPoint(x: 80, y: 70),
                                 deltaY: 0, deltaX: delta)
        }
        for offset: CGFloat in [0, 230, 630] {
            sheet.contentView.scroll(to: NSPoint(x: offset, y: 0))
            XCTAssertFalse(monitor.handle(horizontal(-8)))
            XCTAssertFalse(monitor.handle(horizontal(8)))
        }
        XCTAssertTrue(steps.isEmpty)
        document.setFrameSize(NSSize(width: 204, height: 128))
        XCTAssertTrue(monitor.handle(horizontal(-8)))
        XCTAssertEqual(steps, [1])
    }

    func testWideTableInMountedDeckReceivesSidewaysWheel() throws {
        _ = NSApplication.shared
        let context = try InspectorTestContext()
        defer { context.cleanup() }
        let store = context.store
        let other = try context.text("另一条")
        let columns = (1...10).map { "数据列\($0)" }.joined(separator: "\t")
        var table = try context.text(columns + "\n" + columns)
        table.labels = [SpreadsheetPreview.tableLabel]
        store.select(table)
        let deck = FolioTimeDeckView(items: [table, other], store: store, selection: store.historySelection,
            pasteStack: store.pasteStack, extraction: CardExtractionModel(), palette: .resolve(for: .light),
            onInspectOverlay: { _ in }, onPasteItem: { _ in }).frame(width: 510, height: 405)
        let host = NSHostingController(rootView: deck)
        let window = NSWindow(contentViewController: host)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.orderFront(nil)
        RunLoop.main.run(until: Date().addingTimeInterval(0.25))
        let monitor = try XCTUnwrap(InspectorTestContext.descendants(host.view, FolioDeckScrollMonitorView.self).first)
        let sheet = try XCTUnwrap(InspectorTestContext.descendants(host.view, NSScrollView.self).first {
            ($0.documentView?.bounds.width ?? 0) > $0.contentView.bounds.width + 2
        })
        let point = sheet.convert(CGPoint(x: sheet.bounds.midX, y: 25), to: nil)
        XCTAssertTrue(monitor.bounds.contains(monitor.convert(point, from: nil)))
        XCTAssertFalse(monitor.handle(TestScrollWheelEvent(windowNumber: window.windowNumber,
                                                          point: point, deltaY: 0, deltaX: -12)))
        XCTAssertEqual(store.selectedItemID, table.id)
    }

    func testScrollMonitorsYieldToCardDetailAndImageWheelZoomWorks() async throws {
        _ = NSApplication.shared
        let window = NSWindow(
            contentRect: NSRect(x: 100, y: 100, width: 640, height: 420),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.orderFront(nil)
        defer { window.close() }

        // 1. Quick Paste carousel scroll monitor yields when detail inspector blocks background
        let carouselMonitor = CarouselPointerMonitorView(frame: NSRect(x: 0, y: 0, width: 640, height: 420))
        window.contentView?.addSubview(carouselMonitor)
        var carouselSteps: [Int] = []
        carouselMonitor.onDiscreteStep = { carouselSteps.append($0) }
        carouselMonitor.isBlocked = true

        let wheelEvent = TestScrollWheelEvent(
            windowNumber: window.windowNumber,
            point: NSPoint(x: 320, y: 210),
            deltaY: 4
        )
        XCTAssertFalse(carouselMonitor.handleScroll(wheelEvent), "Carousel must yield scroll events while card detail is open")
        XCTAssertTrue(carouselSteps.isEmpty)
        carouselMonitor.removeFromSuperview()

        // 2. Folio deck scroll monitor yields when blocked, steps when unblocked
        let folioMonitor = FolioDeckScrollMonitorView(frame: NSRect(x: 0, y: 0, width: 640, height: 420))
        window.contentView?.addSubview(folioMonitor)
        var folioSteps: [Int] = []
        folioMonitor.onStep = { folioSteps.append($0) }
        folioMonitor.isBlocked = true
        XCTAssertFalse(folioMonitor.handle(wheelEvent), "Folio deck must yield scroll events while card detail is open")
        XCTAssertTrue(folioSteps.isEmpty)

        folioMonitor.isBlocked = false
        XCTAssertTrue(folioMonitor.handle(wheelEvent), "Folio deck handles scroll wheel when no detail overlay is open")
        XCTAssertEqual(folioSteps, [-1])
        folioMonitor.removeFromSuperview()

        // 3. DetailImageCanvas responds to scrollWheel by zooming smoothly
        let bitmap = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 64, pixelsHigh: 64,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ))
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
        try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }

        let canvas = DetailImageCanvas(frame: NSRect(x: 0, y: 0, width: 320, height: 240))
        window.contentView?.addSubview(canvas)
        defer { canvas.cancelLoading(); canvas.removeFromSuperview() }
        canvas.load(url)
        for _ in 0..<100 {
            if canvas.isImageReady { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertTrue(canvas.isImageReady)
        XCTAssertEqual(canvas.viewport.zoom, 1, accuracy: 0.001)

        canvas.scrollWheel(with: TestScrollWheelEvent(
            windowNumber: window.windowNumber,
            point: NSPoint(x: 160, y: 120),
            deltaY: 5
        ))
        XCTAssertGreaterThan(canvas.viewport.zoom, 1.3, "Scroll wheel up must zoom into detail image")

        canvas.scrollWheel(with: TestScrollWheelEvent(
            windowNumber: window.windowNumber,
            point: NSPoint(x: 160, y: 120),
            deltaY: -10
        ))
        XCTAssertEqual(canvas.viewport.zoom, 1.0, accuracy: 0.001, "Scroll wheel down clamps back to 100%")
    }

    func testTopToBottomDeckGeometryOrdersNewestAtTopAndOldestAtBottom() {
        let rearCount = 5
        let frontCount = 4
        let topMargin: CGFloat = 4
        let rearStep: CGFloat = 20
        let frontStep: CGFloat = 28
        let frontStartY: CGFloat = 404

        // Progress = 0 (#01 selected): #01 sits at topMargin; #02..#05 sit below in ascending Y order.
        let extractedAt0 = topMargin
        let y0_at0 = FolioTimeDeckView.interpolatedTopY(
            slotDelta: 0, rearCount: rearCount, frontCount: frontCount,
            rearStep: rearStep, frontStep: frontStep, extractedTopY: extractedAt0, frontStartY: frontStartY
        )
        let y1_at0 = FolioTimeDeckView.interpolatedTopY(
            slotDelta: -1, rearCount: rearCount, frontCount: frontCount,
            rearStep: rearStep, frontStep: frontStep, extractedTopY: extractedAt0, frontStartY: frontStartY
        )
        let y2_at0 = FolioTimeDeckView.interpolatedTopY(
            slotDelta: -2, rearCount: rearCount, frontCount: frontCount,
            rearStep: rearStep, frontStep: frontStep, extractedTopY: extractedAt0, frontStartY: frontStartY
        )
        XCTAssertEqual(y0_at0, 4, accuracy: 0.001)
        XCTAssertLessThan(y0_at0, y1_at0)
        XCTAssertLessThan(y1_at0, y2_at0)

        // Progress = 5 (#06 selected): #01 (slotDelta +5) at very top -> #06 (0) -> #07 (-1) -> #10 (-4) at bottom.
        let extractedAt5 = topMargin + rearStep * 5
        let yNewest = FolioTimeDeckView.interpolatedTopY(
            slotDelta: 5, rearCount: rearCount, frontCount: frontCount,
            rearStep: rearStep, frontStep: frontStep, extractedTopY: extractedAt5, frontStartY: frontStartY
        )
        let yActive = FolioTimeDeckView.interpolatedTopY(
            slotDelta: 0, rearCount: rearCount, frontCount: frontCount,
            rearStep: rearStep, frontStep: frontStep, extractedTopY: extractedAt5, frontStartY: frontStartY
        )
        let yOlder = FolioTimeDeckView.interpolatedTopY(
            slotDelta: -1, rearCount: rearCount, frontCount: frontCount,
            rearStep: rearStep, frontStep: frontStep, extractedTopY: extractedAt5, frontStartY: frontStartY
        )
        XCTAssertEqual(yNewest, 4, accuracy: 0.001)
        XCTAssertEqual(yActive, 104, accuracy: 0.001)
        XCTAssertEqual(yOlder, frontStartY, accuracy: 0.001)
        XCTAssertLessThan(yNewest, yActive)
        XCTAssertLessThan(yActive, yOlder)
    }

    func testTimeDialBeadHoverDetectionRadius() {
        let center = CGPoint(x: 9, y: 120)
        XCTAssertTrue(TimeDialScrubNSView.isPointNearBead(CGPoint(x: 9, y: 120), beadCenter: center))
        XCTAssertTrue(TimeDialScrubNSView.isPointNearBead(CGPoint(x: 18, y: 128), beadCenter: center))
        XCTAssertFalse(TimeDialScrubNSView.isPointNearBead(CGPoint(x: 40, y: 120), beadCenter: center))
        XCTAssertFalse(TimeDialScrubNSView.isPointNearBead(CGPoint(x: 9, y: 160), beadCenter: center))
    }

    func testCarouselScrollModelDoesNotTwitchPastTopOrBottomBoundary() {
        let model = CarouselScrollModel()
        model.jump(to: 0)

        // Scrolling further past top boundary (0) stays rock-solid with zero negative progress or interaction flicker.
        for _ in 0..<10 {
            model.applyContinuousDelta(-0.25, isMomentum: false, maxIndex: 10, reduceMotion: false) { _ in }
            XCTAssertEqual(model.progress, 0, accuracy: 0.0001)
            XCTAssertFalse(model.isInteracting)
        }
        model.animateTo(index: 0, maxIndex: 10, reduceMotion: false)
        XCTAssertEqual(model.progress, 0, accuracy: 0.0001)
        XCTAssertFalse(model.isInteracting)

        // Scrolling further past bottom boundary (10) stays rock-solid with zero overshoot or interaction flicker.
        model.jump(to: 10)
        for _ in 0..<10 {
            model.applyContinuousDelta(0.25, isMomentum: false, maxIndex: 10, reduceMotion: false) { _ in }
            XCTAssertEqual(model.progress, 10, accuracy: 0.0001)
            XCTAssertFalse(model.isInteracting)
        }
        model.animateTo(index: 10, maxIndex: 10, reduceMotion: false)
        XCTAssertEqual(model.progress, 10, accuracy: 0.0001)
        XCTAssertFalse(model.isInteracting)
    }

    func testStatusBarIconRendersArchivalCardBoxTemplate() throws {
        let active = ClipFlowStatusBarIcon.make(paused: false)
        let paused = ClipFlowStatusBarIcon.make(paused: true)
        XCTAssertEqual(active.size, NSSize(width: 18, height: 18))
        XCTAssertEqual(paused.size, NSSize(width: 18, height: 18))
        XCTAssertTrue(active.isTemplate)
        XCTAssertTrue(paused.isTemplate)
        XCTAssertNotNil(active.cgImage(forProposedRect: nil, context: nil, hints: nil))
        XCTAssertNotNil(paused.cgImage(forProposedRect: nil, context: nil, hints: nil))

        if let previewPath = ProcessInfo.processInfo.environment["CLIPFLOW_STATUS_ICON_PREVIEW"] {
            let canvasSize = NSSize(width: 480, height: 180)
            let canvas = NSImage(size: canvasSize, flipped: false) { _ in
                // Left half: Light Menu Bar (#F3EFE8); Right half: Dark Menu Bar (#1E2026)
                NSColor(srgbRed: 0.953, green: 0.937, blue: 0.910, alpha: 1).setFill()
                NSRect(x: 0, y: 0, width: 240, height: 180).fill()
                NSColor(srgbRed: 0.118, green: 0.125, blue: 0.149, alpha: 1).setFill()
                NSRect(x: 240, y: 0, width: 240, height: 180).fill()

                func drawTinted(_ img: NSImage, in rect: NSRect, color: NSColor) {
                    let copy = img.copy() as! NSImage
                    copy.isTemplate = false
                    let tinted = NSImage(size: rect.size, flipped: false) { r in
                        copy.draw(in: r)
                        color.setFill()
                        r.fill(using: .sourceAtop)
                        return true
                    }
                    tinted.draw(in: rect)
                }

                // Draw at 3x (54pt) and real 2x (36pt) for both active & paused on Light & Dark
                drawTinted(active, in: NSRect(x: 34, y: 66, width: 72, height: 72), color: NSColor(white: 0.10, alpha: 0.92))
                drawTinted(paused, in: NSRect(x: 134, y: 66, width: 72, height: 72), color: NSColor(white: 0.10, alpha: 0.92))
                drawTinted(active, in: NSRect(x: 58, y: 20, width: 24, height: 24), color: NSColor(white: 0.10, alpha: 0.92))
                drawTinted(paused, in: NSRect(x: 158, y: 20, width: 24, height: 24), color: NSColor(white: 0.10, alpha: 0.92))

                drawTinted(active, in: NSRect(x: 274, y: 66, width: 72, height: 72), color: NSColor(white: 0.98, alpha: 0.95))
                drawTinted(paused, in: NSRect(x: 374, y: 66, width: 72, height: 72), color: NSColor(white: 0.98, alpha: 0.95))
                drawTinted(active, in: NSRect(x: 298, y: 20, width: 24, height: 24), color: NSColor(white: 0.98, alpha: 0.95))
                drawTinted(paused, in: NSRect(x: 398, y: 20, width: 24, height: 24), color: NSColor(white: 0.98, alpha: 0.95))
                return true
            }
            if let tiff = canvas.tiffRepresentation,
               let rep = NSBitmapImageRep(data: tiff),
               let png = rep.representation(using: .png, properties: [:]) {
                try png.write(to: URL(fileURLWithPath: previewPath))
            }
        }
    }

    func testQuickPasteCarouselClickPastesImmediatelyWhileScrollingAndBrakesMomentum() throws {
        _ = NSApplication.shared
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 640, height: 320),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.orderFront(nil)
        defer { window.close() }

        let model = CarouselScrollModel()
        model.jump(to: 1)
        // Put the carousel mid-scroll / mid-momentum (`isInteracting == true`) at a fractional progress.
        model.applyContinuousDelta(0.38, isMomentum: false, maxIndex: 5, reduceMotion: false) { _ in }
        XCTAssertTrue(model.isInteracting)
        XCTAssertEqual(model.progress, 1.38, accuracy: 0.001)

        let monitor = CarouselPointerMonitorView(frame: NSRect(x: 0, y: 0, width: 640, height: 320))
        monitor.stageSize = CGSize(width: 640, height: 320)
        monitor.cardWidth = 188
        monitor.cardHeight = 256
        monitor.innerOffset = 118
        monitor.outerOffset = 195
        monitor.isInteracting = model.isInteracting
        monitor.focusedSlotDelta = 0
        window.contentView?.addSubview(monitor)
        defer { monitor.removeFromSuperview() }

        let ids = (0..<5).map { _ in UUID() }
        monitor.focusedTargetID = ids[1]
        monitor.targets = ids.enumerated().map { idx, id in
            CarouselHitTarget(id: id, delta: CGFloat(idx) - model.progress)
        }

        var brakeCount = 0
        var pasted: [(UUID, Bool)] = []
        monitor.onBrakeScroll = {
            brakeCount += 1
            model.stopImmediately()
        }
        monitor.onPasteCard = { id, plain in
            pasted.append((id, plain))
        }

        // Click the center-most moving card (index 1, delta = -0.38) while scrolling has NOT stopped.
        let centerCardX = 320 + QuickPasteFanDeckView.interpolatedX(slotDelta: -0.38, inner: 118, outer: 195)
        let centerClick = try XCTUnwrap(NSEvent.mouseEvent(
            with: .leftMouseDown,
            location: NSPoint(x: centerCardX, y: 160),
            modifierFlags: [],
            timestamp: 10,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: 1,
            clickCount: 1,
            pressure: 1
        ))
        XCTAssertTrue(monitor.handleLeftMouseDown(centerClick), "Clicking a card while scrolling must be consumed and never dismiss the panel")
        XCTAssertEqual(brakeCount, 1)
        XCTAssertFalse(model.isInteracting, "Click must immediately brake in-flight scrolling")
        XCTAssertTrue(model.ignoringMomentumTail, "Trailing momentum events must be ignored after click-brake")
        XCTAssertEqual(pasted.count, 1)
        XCTAssertEqual(pasted.first?.0, ids[1])
        XCTAssertEqual(pasted.first?.1, false)

        // Trailing momentum delta after click-brake must NOT shift progress.
        let frozenProgress = model.progress
        model.applyContinuousDelta(0.5, isMomentum: true, maxIndex: 5, reduceMotion: false) { _ in }
        XCTAssertEqual(model.progress, frozenProgress, accuracy: 0.0001)

        // Clicking a wing card (index 2, delta = +0.62) also pastes that exact wing card.
        let wingCardX = 320 + QuickPasteFanDeckView.interpolatedX(slotDelta: 0.62, inner: 118, outer: 195) + 50
        let wingClick = try XCTUnwrap(NSEvent.mouseEvent(
            with: .leftMouseDown,
            location: NSPoint(x: wingCardX, y: 160),
            modifierFlags: [.shift],
            timestamp: 11,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: 2,
            clickCount: 1,
            pressure: 1
        ))
        XCTAssertTrue(monitor.handleLeftMouseDown(wingClick))
        XCTAssertEqual(pasted.count, 2)
        XCTAssertEqual(pasted[1].0, ids[2])
        XCTAssertEqual(pasted[1].1, true, "Shift+click on a carousel card must trigger plain-text paste")
    }

    func testQuickPasteCarouselQueueButtonControlClickAndEmptySpaceRouting() throws {
        _ = NSApplication.shared
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 640, height: 320),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.orderFront(nil)
        defer { window.close() }

        let monitor = CarouselPointerMonitorView(frame: NSRect(x: 0, y: 0, width: 640, height: 320))
        monitor.stageSize = CGSize(width: 640, height: 320)
        monitor.cardWidth = 188
        monitor.cardHeight = 256
        monitor.innerOffset = 118
        monitor.outerOffset = 195
        monitor.isInteracting = false
        monitor.focusedSlotDelta = 0
        window.contentView?.addSubview(monitor)
        defer { monitor.removeFromSuperview() }

        let centerID = UUID()
        monitor.focusedTargetID = centerID
        monitor.targets = [CarouselHitTarget(id: centerID, delta: 0)]

        var pasted: [UUID] = []
        var toggled: [UUID] = []
        var pinned: [UUID] = []
        monitor.onPasteCard = { id, _ in pasted.append(id) }
        monitor.onToggleQueueCard = { id in toggled.append(id) }
        monitor.onTogglePinCard = { id in pinned.append(id) }

        // Center card top-left in flipped SwiftUI coords: x = 320 - 94 = 226, y = (160 - 10) - 128 = 22.
        // Pin button sits at card-local x in [72, 96], y in [220, 244] -> stage flipped (310, 254), AppKit y = 66.
        let pinClick = try XCTUnwrap(NSEvent.mouseEvent(
            with: .leftMouseDown,
            location: NSPoint(x: 310, y: 66),
            modifierFlags: [],
            timestamp: 19,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: 0,
            clickCount: 1,
            pressure: 1
        ))
        XCTAssertTrue(monitor.handleLeftMouseDown(pinClick))
        XCTAssertEqual(pinned, [centerID], "Clicking pin button must toggle pin instead of pasting")
        XCTAssertTrue(toggled.isEmpty)
        XCTAssertTrue(pasted.isEmpty)

        // Queue button (+) sits at card-local x in [100, 124], y in [220, 244] -> stage flipped (338, 254).
        // In AppKit bottom-up window coords: y = 320 - 254 = 66.
        let queueClick = try XCTUnwrap(NSEvent.mouseEvent(
            with: .leftMouseDown,
            location: NSPoint(x: 338, y: 66),
            modifierFlags: [],
            timestamp: 20,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: 1,
            clickCount: 1,
            pressure: 1
        ))
        XCTAssertTrue(monitor.handleLeftMouseDown(queueClick))
        XCTAssertEqual(toggled, [centerID], "Clicking + button must toggle Paste Stack instead of pasting")
        XCTAssertTrue(pasted.isEmpty)

        // Inspector source anchor resolves exact window rect and drives real expand morph (not identity).
        let proxy = QuickPasteFanProxy()
        proxy.monitor = monitor
        let anchor = try XCTUnwrap(proxy.sourceAnchor(for: centerID))
        let sourceRect = try XCTUnwrap(anchor.rectInWindow())
        XCTAssertEqual(sourceRect.width, 188, accuracy: 0.5)
        XCTAssertEqual(sourceRect.height, 256, accuracy: 0.5)
        let destination = CGRect(x: 140, y: 12, width: 360, height: 394)
        let openingTransform = InspectorShellTransform.resolve(
            progress: 0.0,
            sourceRectInWindow: sourceRect,
            destinationRectInWindow: destination,
            reduceMotion: false
        )
        XCTAssertNotEqual(openingTransform, .identity, "Quick Paste detail drawer must morph out of the source card")
        XCTAssertEqual(openingTransform.scaleX, 188.0 / 360.0, accuracy: 0.01)
        XCTAssertEqual(openingTransform.scaleY, 256.0 / 394.0, accuracy: 0.01)

        // Control+click must pass through untouched so macOS context menu opens.
        let controlClick = try XCTUnwrap(NSEvent.mouseEvent(
            with: .leftMouseDown,
            location: NSPoint(x: 320, y: 160),
            modifierFlags: [.control],
            timestamp: 21,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: 2,
            clickCount: 1,
            pressure: 1
        ))
        XCTAssertFalse(monitor.handleLeftMouseDown(controlClick))
        XCTAssertTrue(pasted.isEmpty)

        // Clicking empty transparent space far outside cards must pass through so backdrop dismisses HUD.
        let emptyClick = try XCTUnwrap(NSEvent.mouseEvent(
            with: .leftMouseDown,
            location: NSPoint(x: 16, y: 16),
            modifierFlags: [],
            timestamp: 22,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: 3,
            clickCount: 1,
            pressure: 1
        ))
        XCTAssertFalse(monitor.handleLeftMouseDown(emptyClick))
        XCTAssertTrue(pasted.isEmpty)
    }
}

private final class TestScrollWheelEvent: NSEvent {
    private let number: Int
    private let point: NSPoint
    private let dy: CGFloat
    private let dx: CGFloat

    init(windowNumber: Int, point: NSPoint, deltaY: CGFloat, deltaX: CGFloat = 0) {
        self.number = windowNumber
        self.point = point
        self.dy = deltaY
        self.dx = deltaX
        super.init()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override var type: NSEvent.EventType { .scrollWheel }
    override var windowNumber: Int { number }
    override var locationInWindow: NSPoint { point }
    override var hasPreciseScrollingDeltas: Bool { false }
    override var scrollingDeltaX: CGFloat { dx }
    override var scrollingDeltaY: CGFloat { dy }
    override var phase: NSEvent.Phase { [] }
    override var momentumPhase: NSEvent.Phase { [] }
}
