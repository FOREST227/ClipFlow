import AppKit
import SwiftUI
import XCTest
@testable import ClipFlowApp

/// Native fan, keyboard command handler and inspector, sampled with a manual clock.
/// Only the inspector clock is stepped. AppKit layout and other animations run normally.
@MainActor
final class FanDismissCaptureTests: XCTestCase {
    func testExportFanDismissal() throws {
        guard let path = ProcessInfo.processInfo.environment["CLIPFLOW_FAN_RETURN_DIR"], !path.isEmpty else {
            throw XCTSkip("Set CLIPFLOW_FAN_RETURN_DIR to export the fan inspector sequence")
        }
        _ = NSApplication.shared
        let context = try InspectorTestContext()
        defer { context.cleanup() }
        let notes = [
            ("日历", "周四上午\n图书馆开会\n午后去印厂取样"),
            ("信息", "取件提醒\n样书放在前台\n周五下班前取回"),
            ("预览", "封面配色\n松绿色书脊\n暖白色内页\n保留纸张纹理"),
            ("备忘录", "六月刊 · 最终校样\n\n核对篇名与作者署名\n确认目录与页码一致\n检查跨页插图的装订线\n\n送印前，把封面和内页\n分别交给编辑再看一遍。"),
            ("文本编辑", "周五的印刷清单\n\n封面选细纹棉纸\n内页选暖白书纸\n扉页留一行手写寄语\n\n样书先印两份。\n一份给作者，一份留在工作室。"),
            ("日历", "工作室开放日\n上午布置书架\n下午作者分享\n傍晚合影"),
            ("信息", "展签已送到\n记得带上样书\n和几张空白明信片")
        ]
        let now = Date()
        let rows = notes.enumerated().map { index, note in
            var row = ClipboardClassifier.makeItem(text: note.1, sourceApp: note.0, sourceBundleID: nil,
                                                    autoProtectSecrets: false, existingItem: nil)
            row.createdAt = now.addingTimeInterval(-Double(3 + index * 4) * 60 - 8)
            row.capturedAt = row.createdAt
            return row
        }
        // Populate the temporary store directly. No clipboard monitor or sync service starts.
        context.store.applyCloudItems(rows)
        XCTAssertEqual(context.store.hudItems(matching: "").map(\.id), rows.map(\.id))
        let output = URL(fileURLWithPath: path, isDirectory: true)
        for (name, index) in [("center", 3), ("wing", 4)] {
            try capture(store: context.store, center: rows[3].id, target: rows[index].id,
                        directory: output.appendingPathComponent(name, isDirectory: true))
        }
        try capture(store: context.store, center: rows[3].id, target: rows[3].id,
                    directory: output.appendingPathComponent("reduced", isDirectory: true), reduced: true)
        var short = ClipboardClassifier.makeItem(text: "明早九点见。", sourceApp: "信息", sourceBundleID: nil,
                                                autoProtectSecrets: false, existingItem: nil)
        short.createdAt = rows[3].createdAt
        short.capturedAt = short.createdAt
        var shortRows = rows
        shortRows[3] = short
        context.store.applyCloudItems(shortRows)
        try capture(store: context.store, center: short.id, target: short.id,
                    directory: output.appendingPathComponent("short", isDirectory: true))
    }

    private func capture(store: ClipFlowStore, center: UUID, target: UUID, directory: URL, reduced: Bool = false) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let driver = ManualInspectorDriver()
        let inspector = InspectorPresentation(driver: driver)
        let view = QuickPastePanelView(store: store, preferredTargetName: "备忘录",
            onPaste: { _ in XCTFail("Unexpected paste") }, onOpenLibrary: { XCTFail("Unexpected navigation") },
            onClose: { XCTFail("Only the inspector should close") }, inspector: inspector,
            initialMode: .fan, initialSelectionID: center)
            .padding(12).background(FolioTheme.spineGutter(for: .light))
            .environment(\.colorScheme, .light)
            .environment(\.locale, Locale(identifier: "zh-Hans"))
            .environment(\.inspectorMotionPolicy, InspectorMotionPolicy(reduceMotion: reduced, reduceTransparency: false))
        let bounds = NSRect(x: 0, y: 0, width: QuickPastePanelLayout.floatingCarouselWidth + 24,
                            height: QuickPastePanelLayout.floatingCarouselHeight + 24)
        let host = NSHostingView(rootView: view)
        host.frame = bounds
        let window = NSWindow(contentRect: bounds, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.ignoresMouseEvents = true
        window.appearance = NSAppearance(named: .aqua)
        window.contentView = host
        defer { inspector.reset(); window.close() }
        func pump(_ seconds: TimeInterval) {
            RunLoop.main.run(until: Date().addingTimeInterval(seconds))
            host.layoutSubtreeIfNeeded()
        }
        func save(_ name: String) throws {
            pump(0.018)
            let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
                .write(to: directory.appendingPathComponent(name + ".png"))
        }
        pump(0.45)
        let monitor = try XCTUnwrap(InspectorTestContext.descendants(host, CarouselPointerMonitorView.self).first)
        let keys = try XCTUnwrap(InspectorTestContext.descendants(host, ListKeyCommandView.self).first)
        InspectorTestContext.settle(until: { monitor.focusedTargetID == center && !monitor.isInteracting })
        XCTAssertEqual(monitor.focusedTargetID, center)
        if target != center {
            monitor.onHoverChanged(target)
            InspectorTestContext.settle(until: { monitor.focusedSlotDelta == 1 })
        }
        XCTAssertEqual(monitor.focusedTargetID, target)
        try save("idle")
        for (name, endpoint) in [("open", CGFloat(1)), ("close", CGFloat(0))] {
            let runCount = driver.runs.count
            XCTAssertTrue(keys.onCommand(.toggleDetails))
            XCTAssertEqual(inspector.snapshot.itemID, target)
            XCTAssertNotNil(inspector.snapshot.sourceRectInWindow)
            XCTAssertEqual(driver.runs.count, runCount + 1)
            let run = try XCTUnwrap(driver.runs.last)
            XCTAssertEqual(run.to, endpoint)
            let steps = Int(ceil(run.duration * 60))
            print("\(directory.lastPathComponent) \(name) duration=\(run.duration) steps=\(steps)")
            for step in 0...steps {
                let fraction = step == steps ? 1 : CGFloat(Double(step) / (run.duration * 60))
                driver.emit(run.from + (run.to - run.from) * fraction)
                try save(name + String(format: "-%03d", step))
            }
            XCTAssertTrue(inspector.blocksBackground)
            driver.finishLatest()
            let finished = Date()
            if endpoint == 1 {
                pump(0.30)
                try save("opened")
            } else {
                try save("closed")
                pump(max(0, 0.30 - Date().timeIntervalSince(finished) - 0.018))
                try save("settled")
            }
        }
        XCTAssertEqual(inspector.snapshot.phase, .closed)
        XCTAssertEqual(monitor.focusedTargetID, target)
    }
}
