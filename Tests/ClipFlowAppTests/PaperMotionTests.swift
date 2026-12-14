import AppKit
import SwiftUI
import XCTest
@testable import ClipFlowApp

@MainActor
final class PaperMotionTests: XCTestCase {
    func testDismissBeforeFirstRefreshCancelsDeferredOpening() async throws {
        let motion = PaperFanMotion()
        motion.present(reduced: false)
        motion.stop()
        try await Task.sleep(nanoseconds: 65_000_000)
        XCTAssertEqual(motion.opening, 0)
        motion.present(reduced: false)
        motion.target(1, reduced: true)
        try await Task.sleep(nanoseconds: 65_000_000)
        XCTAssertEqual(motion.opening, 1)
        XCTAssertEqual(motion.focus, 1)
    }

    func testFreshCopyDoesNotReadAsFuture() {
        let row = ClipboardClassifier.makeItem(text: "纸页", sourceApp: "Demo", sourceBundleID: nil,
                                               autoProtectSecrets: true, existingItem: nil)
        XCTAssertEqual(row.timeLabel, "刚刚")
    }

    func testBendPeaksMidwayAndReturnsToFlat() {
        for i in 0...100 {
            let t = CGFloat(i) / 100
            let a = PaperMotion.Lift(t, reduced: false)
            let b = PaperMotion.Lift(1 - t, reduced: false)
            XCTAssertEqual(a.bend, b.bend, accuracy: 1e-8)
            XCTAssertGreaterThanOrEqual(a.rise, a.spread)
            XCTAssertGreaterThanOrEqual(a.spread, a.ink - 0.03)
            XCTAssertLessThanOrEqual(a.bend, 1)
        }
        XCTAssertEqual(PaperMotion.Lift(0.5, reduced: false).bend, 1)
        XCTAssertEqual(PaperMotion.Lift(-1, reduced: false).bend, 0)
        XCTAssertEqual(PaperMotion.Lift(2, reduced: false).bend, 0)
        XCTAssertEqual(PaperMotion.unit(.nan), 0)
    }

    func testReducedMotionKeepsSheetsFlatAndFinishesOnce() {
        let card = CardExtractionModel(), id = UUID()
        card.expand(itemID: id, reduceMotion: true)
        XCTAssertTrue(card.isExpanded)
        XCTAssertEqual(card.progress, 1)
        var completed = 0
        card.collapse(reduceMotion: true) { completed += 1 }
        XCTAssertEqual(completed, 1)
        XCTAssertFalse(card.isActive)
        for p: CGFloat in [0, 0.4, 0.7, 1] {
            let lift = PaperMotion.Lift(p, reduced: true)
            XCTAssertEqual(lift.bend + lift.retreat, 0)
            let wing = PaperFanPose(slot: -2, focus: 1, inner: 121, outer: 187, opening: p, reduced: true)
            XCTAssertEqual(wing.y, 0)
            XCTAssertEqual(wing.degrees, 0)
            XCTAssertEqual(wing.x, -187, accuracy: 0.01)
        }
    }

    func testCenterRemainsTheLandingAnchorBeforeFirstDisplayTick() {
        func rect(_ progress: CGFloat) -> CGRect {
            let pose = PaperFanPose(slot: 0, focus: 0, inner: 125, outer: 191,
                                    opening: progress, reduced: false)
            let size = CGSize(width: 188, height: 250)
            return CGRect(origin: .zero, size: size).applying(
                pose.transform(stage: CGSize(width: 640, height: 302), card: size))
        }
        for frame in 0...60 { XCTAssertEqual(rect(CGFloat(frame) / 60), rect(1)) }
    }

    func testFanProjectionRoundTripsOnBothSidesDuringMotion() {
        let stage = CGSize(width: 640, height: 302)
        let size = CGSize(width: 188, height: 256)
        for slot: CGFloat in [0.25, 1, 1.75, 2] {
            for step in 0...30 {
                let p = CGFloat(step) / 30
                let right = PaperFanPose(slot: slot, focus: p, inner: 125, outer: 191, opening: p, reduced: false)
                let left = PaperFanPose(slot: -slot, focus: -p, inner: 125, outer: 191, opening: p, reduced: false)
                XCTAssertEqual(right.x, -left.x, accuracy: 1e-8)
                XCTAssertEqual(right.degrees, -left.degrees, accuracy: 1e-8)
                for pose in [right, left] {
                    let m = pose.transform(stage: stage, card: size)
                    let point = CGPoint(x: 113, y: 232)
                    let resolved = point.applying(m).applying(m.inverted())
                    XCTAssertEqual(resolved.x, point.x, accuracy: 1e-8)
                    XCTAssertEqual(resolved.y, point.y, accuracy: 1e-8)
                }
            }
        }
    }

    #if DEBUG
    /// Opt-in native frame export. No general pasteboard, installed app or actual documents.
    func testExportPaperFrames() throws {
        guard let path = ProcessInfo.processInfo.environment["CLIPFLOW_PAPER_FRAMES"] else {
            throw XCTSkip("Set CLIPFLOW_PAPER_FRAMES to export the paper study")
        }
        _ = NSApplication.shared
        let output = URL(fileURLWithPath: path)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let name = "PaperFrames." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        defer {
            defaults.removePersistentDomain(forName: name)
            try? FileManager.default.removeItem(at: dir)
        }
        let store = ClipFlowStore(storageDirectory: dir, defaults: defaults, syncDirectory: dir,
                                  payloadRepository: MemorySensitivePayloadRepository(),
                                  accessibility: RecordingAccessibilityTrust(trusted: false))
        defer { store.flushPendingPersistenceForTests() }
        for (text, source) in [
            ("周五 14:00 设计评审", "日历"),
            ("https://github.com/FOREST227/ClipFlow", "Safari"),
            ("let pages = history.prefix(5)\nfor page in pages {\n    print(page.title)\n}", "Xcode"),
            ("纸张样本\n\n棉纸   120 g\n米白   160 g\n牛皮   180 g", "文本编辑"),
            ("# 六月刊 · 校样\n\n## 今日安排\n\n- 核对扉页的标题和日期\n- 选一张暖白的内页纸\n- 把最后一页留给读者\n\n## 印刷备注\n\n封面用松绿色，装订线留出 12 毫米。\n\n周五之前，送两份校样到工作室。", "备忘录"),
            ("封面配色 · 松绿与暖白", "预览"),
            ("印刷数量\t初版\t再版\n六月刊\t240\t80", "Microsoft Excel")
        ] { store.ingestCopiedText(text, sourceApp: source, sourceBundleID: nil) }
        let rows = store.items.enumerated().map { index, row in
            var copy = row
            copy.createdAt = Date().addingTimeInterval(-Double(3 + index * 4) * 60 - 8)
            copy.capturedAt = copy.createdAt
            return copy
        }
        let selected = try XCTUnwrap(rows.first(where: { $0.sourceApp == "备忘录" }))
        store.select(selected)
        let extraction = CardExtractionModel()
        let proxy = QuickPasteFanProxy()
        let hover = CarouselHoverState()
        let bounds = CGRect(x: 0, y: 0, width: 800, height: 600)
        let window = NSWindow(contentRect: bounds, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.ignoresMouseEvents = true
        window.appearance = NSAppearance(named: .aqua)
        defer { window.close() }
        func host<V: View>(_ view: V, title: String, caption: String) -> NSView {
            let stage = VStack(spacing: 0) {
                HStack {
                    Text("剪流").bold()
                    Text(" /  " + title)
                    Spacer()
                    Text(caption).font(.system(size: 12, weight: .medium, design: .monospaced))
                }
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(Color(red: 0.16, green: 0.33, blue: 0.27))
                .padding(.horizontal, 42).frame(height: 64)
                view.frame(width: 728, height: 508)
                Spacer(minLength: 0)
            }
            .frame(width: bounds.width, height: bounds.height)
            .background(Color(red: 0.937, green: 0.927, blue: 0.897))
            .environment(\.colorScheme, .light)
            let host = NSHostingView(rootView: stage)
            host.frame = bounds
            window.contentView = host
            RunLoop.main.run(until: Date().addingTimeInterval(0.35))
            return host
        }
        func save(_ host: NSView, _ name: String) throws {
            RunLoop.main.run(until: Date().addingTimeInterval(0.018))
            host.layoutSubtreeIfNeeded()
            let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: rep)
            try XCTUnwrap(rep.representation(using: .png, properties: [:]))
                .write(to: output.appendingPathComponent(name + ".png"))
        }
        let deck = host(FolioTimeDeckView(items: rows, store: store, selection: store.historySelection,
            pasteStack: store.pasteStack, extraction: extraction, palette: .resolve(for: .light),
            onInspectOverlay: { _ in }, onPasteItem: { _ in }).frame(width: 602, height: 494),
            title: "抽出与归位", caption: "01    340 ms  /  245 ms")
        for i in 0...21 {
            extraction.sample(itemID: selected.id, travel: min(1, CGFloat(i) / 60 / PaperMotion.open), expanding: true)
            try save(deck, "lift-\(i)")
        }
        for i in 1...15 {
            extraction.sample(itemID: selected.id, travel: max(0, 1 - CGFloat(i) / 60 / PaperMotion.close), expanding: false)
            try save(deck, "rest-\(i)")
        }
        let fan = host(QuickPasteFanDeckView(items: rows, store: store, selection: store.historySelection,
            pasteStack: store.pasteStack, hoverState: hover, fanProxy: proxy, isSearchActive: false,
            onSelectCenter: { _ in }, onPaste: { _ in }, onInspect: { _, _ in },
            onOpenLibrary: {}, onToggleSearch: {}).frame(width: 636, height: 350),
            title: "展开与翻找", caption: "02    280 ms  /  150 ms")
        let motion = try XCTUnwrap(proxy.motionProbe)
        for i in 0...Int(ceil(PaperMotion.spread * 60)) {
            motion.sample(opening: CGFloat(i) / 60 / PaperMotion.spread, focus: 0)
            try save(fan, "fan-\(i)")
        }
        var start: CGFloat = 0
        for (index, end) in [CGFloat(1), 0, -1, 0].enumerated() {
            for i in 1...9 {
                let t = PaperMotion.release(CGFloat(i) / 60 / PaperMotion.hover)
                motion.sample(opening: 1, focus: start + (end - start) * t)
                try save(fan, "focus-\(index)-\(i)")
            }
            start = end
        }
    }
    #endif
}

final class PaperDynamicsTests: XCTestCase {
    func testRateIncreasesWithPaceButStaysBounded() {
        let steady = PaperMotion.springRate(distance: 1, velocity: 0)
        XCTAssertGreaterThan(PaperMotion.springRate(distance: -1, velocity: -10), steady)
        XCTAssertGreaterThan(PaperMotion.springRate(distance: 3, velocity: 0), steady)
        XCTAssertEqual(PaperMotion.springRate(distance: 100, velocity: 900), 37)
        XCTAssertLessThan(PaperMotion.focusDuration(reversing: true, distance: 1),
                          PaperMotion.focusDuration(reversing: false, distance: 1))
    }

    func testSingleStepSettlesWithoutOvershootAtMultipleRefreshRates() {
        for hz in [60, 90, 120] {
            var d: CGFloat = 1
            var v: CGFloat = 0
            let dt = CGFloat(1) / CGFloat(hz)
            for _ in 0..<(hz / 3) {
                let old = d
                (d, v) = PaperMotion.springStep(distance: d, velocity: v, dt: dt)
                XCTAssertLessThanOrEqual(d, old)
                XCTAssertGreaterThanOrEqual(d, 0)
            }
            XCTAssertLessThan(d, 0.006)
            XCTAssertLessThan(abs(v), 0.08)
        }
    }
}
