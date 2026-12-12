import AppKit
import XCTest
@testable import ClipFlowApp

/// Opt-in: isolated AppKit test host, no live hotkey, no system pasteboard, no real destination.
@MainActor
final class IsolationBenchmarkTests: XCTestCase {
    func testPanelLayoutAndSearch() throws {
        guard ProcessInfo.processInfo.environment["CLIPFLOW_BENCHMARK"] == "1" else {
            throw XCTSkip("Set CLIPFLOW_BENCHMARK=1 for isolated Release benchmarks")
        }
        _ = NSApplication.shared
        let name = "ClipFlowBench." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let board = NSPasteboard.withUniqueName()
        defer {
            board.releaseGlobally()
            defaults.removePersistentDomain(forName: name)
            try? FileManager.default.removeItem(at: dir)
        }
        defaults.set(1000, forKey: ClipFlowStore.Keys.historyItemLimit)
        let seed = ClipboardClassifier.makeItem(text: "示例笔记", sourceApp: "Demo", sourceBundleID: nil,
                                               autoProtectSecrets: true, existingItem: nil)
        let rows = (0..<1000).map { i -> ClipboardItem in
            var row = seed
            row.id = UUID()
            row.createdAt = Date(timeIntervalSince1970: Double(1700000000 + i))
            row.capturedAt = row.createdAt
            row.fullText = String(repeating: "这是一段供检索的样本文字。", count: 16) + " note \(i)"
            return row
        }
        try JSONEncoder().encode(rows).write(to: dir.appendingPathComponent("history.json"))
        let store = ClipFlowStore(storageDirectory: dir, defaults: defaults, syncDirectory: dir,
                                  payloadRepository: MemorySensitivePayloadRepository(),
                                  accessibility: RecordingAccessibilityTrust(trusted: false))
        defer { store.flushPendingPersistenceForTests() }
        let service = PasteService(store: store, pasteboard: board, commitPaste: { _ in XCTFail() })
        let controller = QuickPastePanelController(store: store, pasteService: service, onOpenLibrary: {})
        func uptime() -> Double { ProcessInfo.processInfo.systemUptime * 1000 }
        func report(_ name: String, _ samples: [Double]) {
            let times = samples.sorted()
            let p95 = Int(ceil(Double(times.count) * 0.95)) - 1
            print(String(format: "ISOLATED %@ n=%d first=%.2f p50=%.2f p95=%.2f max=%.2f ms",
                         name, times.count, samples[0], times[(times.count - 1) / 2], times[p95], times.last!))
        }
        var times: [Double] = []
        for i in 0..<105 {
            let q = i % 2 == 0 ? "note 67" : "无匹配"
            let start = uptime()
            store.searchText = q
            let count = store.filteredItems.count
            let elapsed = uptime() - start
            XCTAssertEqual(count, i % 2 == 0 ? 11 : 0)
            if i >= 5 { times.append(elapsed) }
        }
        report("query1000", times)
        store.searchText = ""
        times = []
        for _ in 0...100 {
            try autoreleasepool {
                let start = uptime()
                controller.show(anchorAt: NSPoint(x: 420, y: 390), preferredTarget: nil)
                defer { controller.hide() }
                let panel = try XCTUnwrap(NSApp.windows.compactMap { $0 as? QuickPastePanel }.first { $0.isVisible })
                let view = try XCTUnwrap(panel.contentView)
                view.layoutSubtreeIfNeeded()
                panel.displayIfNeeded()
                times.append(uptime() - start)
                XCTAssertFalse(view.bounds.isEmpty)
            }
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
        print(String(format: "ISOLATED first_panel_layout=%.2f ms", times.removeFirst()))
        report("warm_panel_layout", times)
    }
}
