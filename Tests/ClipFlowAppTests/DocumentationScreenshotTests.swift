import AppKit
import SwiftUI
import XCTest
@testable import ClipFlowApp

/// Opt-in export of real app views with synthetic data for the README.
@MainActor
final class DocumentationScreenshotTests: XCTestCase {
    func testExportScreenshots() throws {
        guard let destination = ProcessInfo.processInfo.environment["CLIPFLOW_SCREENSHOT_DIR"] else {
            throw XCTSkip("Set CLIPFLOW_SCREENSHOT_DIR to export documentation screenshots")
        }
        _ = NSApplication.shared
        let oldAppearance = NSApp.appearance
        NSApp.appearance = NSAppearance(named: .aqua)
        defer { NSApp.appearance = oldAppearance }
        let oldPolicy = NSApp.activationPolicy()
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        defer { NSApp.setActivationPolicy(oldPolicy) }
        let output = URL(fileURLWithPath: destination)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "DocumentationScreenshot.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: temp) }
        let store = ClipFlowStore(storageDirectory: temp, defaults: defaults, syncDirectory: temp,
                                  payloadRepository: MemorySensitivePayloadRepository(),
                                  accessibility: RecordingAccessibilityTrust(trusted: true))
        let oldIcon = NSApp.applicationIconImage
        if let root = ProcessInfo.processInfo.environment["CLIPFLOW_PROJECT_DIR"] {
            NSApp.applicationIconImage = NSImage(contentsOfFile: root + "/assets/icon/ClipFlow-icon-1024.png")
        }
        defer { NSApp.applicationIconImage = oldIcon }
        let texts = [
            ("设计稿确认后，记得同步更新使用文档。", "备忘录"),
            ("https://github.com/FOREST227/ClipFlow", "Safari"),
            ("Get-ChildItem -Path . -Recurse\n    | Where-Object { $_.Extension -eq '.swift' }", "终端"),
            ("func greeting(_ name: String) -> String {\n    return \"你好，\\(name)！\"\n}\n\nprint(greeting(\"ClipFlow\"))", "Xcode"),
            ("周五发布清单\n• 检查快捷键与自动粘贴\n• 更新功能截图\n• 整理版本说明", "备忘录"),
            ("# 项目笔记\n\n## 本周安排\n- 完成界面调整\n- 整理使用说明\n\n**所有记录，随时找回。**", "文本编辑")
        ]
        for (text, app) in texts { store.ingestCopiedText(text, sourceApp: app, sourceBundleID: nil) }
        store.ingestCopiedText(
            "模块\t耗时\t状态\n索引检索\t7.1 ms\t通过\n叠卡渲染\t120 Hz\t通过\n离线预热\t0 ms\t就绪",
            sourceApp: "Microsoft Excel",
            sourceBundleID: "com.microsoft.Excel",
            richContent: ClipboardRepresentations.Snapshot(
                rtfData: nil, htmlData: nil, fileURLs: [],
                extraTypes: [ClipboardPasteboardType(type: "com.microsoft.Excel.xml", data: Data([1]))]
            )
        )
        store.ingestCopiedText("您的登录验证码是 482910，5 分钟内有效", sourceApp: "信息", sourceBundleID: "com.apple.MobileSMS")
        let swiftText = """
        import AppKit
        import Combine

        final class ClipboardMonitor: ObservableObject {
            @Published var items: [ClipboardItem] = []
            private let pasteboard = NSPasteboard.general

            func captureLatest() {
                guard let text = pasteboard.string(
                    forType: .string
                ) else { return }
                print("已归入活页叠卡：\\(text.prefix(24))")
            }
        }
        """
        store.ingestCopiedText(swiftText, sourceApp: "Xcode", sourceBundleID: "com.apple.dt.Xcode")
        if let swift = store.items.first(where: { $0.sourceApp == "Xcode" }) { store.togglePin(swift.id) }
        for candidate in store.items.prefix(3) where !candidate.isSensitive {
            store.pasteStack.enqueue(candidate.id)
        }
        let sample = NSImage(size: NSSize(width: 720, height: 400))
        sample.lockFocus()
        NSColor(srgbRed: 0.961, green: 0.945, blue: 0.910, alpha: 1).setFill()
        NSRect(x: 0, y: 0, width: 720, height: 400).fill()
        let cardPath = NSBezierPath(roundedRect: NSRect(x: 36, y: 36, width: 648, height: 328), xRadius: 24, yRadius: 24)
        NSColor(srgbRed: 0.996, green: 0.992, blue: 0.980, alpha: 1).setFill()
        cardPath.fill()
        NSColor(srgbRed: 0.855, green: 0.835, blue: 0.792, alpha: 1).setStroke()
        cardPath.lineWidth = 2
        cardPath.stroke()
        let accentBar = NSBezierPath(roundedRect: NSRect(x: 68, y: 278, width: 56, height: 8), xRadius: 4, yRadius: 4)
        NSColor(srgbRed: 0.220, green: 0.420, blue: 0.340, alpha: 1).setFill()
        accentBar.fill()
        ("ClipFlow 剪流" as NSString).draw(at: NSPoint(x: 68, y: 204), withAttributes: [
            .font: NSFont.systemFont(ofSize: 46, weight: .semibold),
            .foregroundColor: NSColor(srgbRed: 0.165, green: 0.161, blue: 0.153, alpha: 1)])
        ("温润陶纸叠卡匣 · 复制过的内容，随时找回。" as NSString).draw(at: NSPoint(x: 70, y: 146), withAttributes: [
            .font: NSFont.systemFont(ofSize: 24, weight: .medium),
            .foregroundColor: NSColor(srgbRed: 0.220, green: 0.420, blue: 0.340, alpha: 1)])
        sample.unlockFocus()
        let image = try XCTUnwrap(NSBitmapImageRep(data: try XCTUnwrap(sample.tiffRepresentation)))
        store.ingestCopiedImage(try XCTUnwrap(image.representation(using: .png, properties: [:])),
            size: sample.size, sourceApp: "预览", sourceBundleID: nil)
        let imageItem = try XCTUnwrap(store.items.first(where: \.isImage))
        if let swift = store.items.first(where: { $0.sourceApp == "Xcode" }) {
            store.select(swift)
        }
        // Last created sorts first. These stay out of history and use demo text only.
        store.createSnippet(
            title: "Swift 模板",
            body: "func greeting(_ name: String) -> String {\n    return \"你好，\\(name)！\"\n}",
            category: "代码")
        store.createSnippet(title: "常用回复", body: "收到，我看完后回复你。", category: "回复")
        store.createSnippet(
            title: "邮件签名",
            body: "ClipFlow 剪流\n复制过的内容，随时找回。",
            category: "签名")
        store.createSnippet(
            title: "公司地址",
            body: "上海市徐汇区漕溪北路 18 号\n3 楼前台",
            category: "地址")
        store.lastCaptureStatus = "正在监听系统剪贴板"
        // Rows render their relative time once; items under a second old read "0秒后".
        RunLoop.main.run(until: Date().addingTimeInterval(1.1))

        func save(_ view: NSView, name: String) throws {
            view.layoutSubtreeIfNeeded()
            let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: bitmap)
            try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
                .write(to: output.appendingPathComponent(name + ".png"))
        }
        func export<V: View>(_ view: V, size: NSSize, name: String,
            prepare: ((NSView) throws -> Void)? = nil) throws {
            let host = NSHostingController(rootView: view.environment(\.locale, Locale(identifier: "zh-Hans"))
                .preferredColorScheme(.light))
            let window = NSWindow(contentViewController: host)
            window.isReleasedWhenClosed = false
            window.setContentSize(size)
            window.appearance = NSAppearance(named: .aqua)
            window.makeKeyAndOrderFront(nil)
            defer { window.close() }
            RunLoop.main.run(until: Date().addingTimeInterval(1))
            try prepare?(host.view)
            RunLoop.main.run(until: Date().addingTimeInterval(0.5))
            try save(host.view, name: name)
        }
        let controller = MainWindowController(store: store, locale: Locale(identifier: "zh-Hans"))
        let window = try XCTUnwrap(controller.window)
        window.setContentSize(NSSize(width: ClipFlowLayout.libraryWidth, height: ClipFlowLayout.libraryHeight))
        window.appearance = NSAppearance(named: .aqua)
        window.makeKeyAndOrderFront(nil)
        defer { window.close() }
        RunLoop.main.run(until: Date().addingTimeInterval(1.5))
        try save(try XCTUnwrap(window.contentView?.superview), name: "history")
        NSApp.appearance = NSAppearance(named: .darkAqua)
        window.appearance = NSAppearance(named: .darkAqua)
        RunLoop.main.run(until: Date().addingTimeInterval(1.2))
        try save(try XCTUnwrap(window.contentView?.superview), name: "folio-dark")

        NSApp.appearance = NSAppearance(named: .aqua)
        window.appearance = NSAppearance(named: .aqua)
        store.libraryViewMode = .list
        RunLoop.main.run(until: Date().addingTimeInterval(0.8))
        try save(try XCTUnwrap(window.contentView?.superview), name: "folio-list")
        store.libraryViewMode = .deck

        controller.navigation.select(.snippets)
        RunLoop.main.run(until: Date().addingTimeInterval(1.5))
        try save(try XCTUnwrap(window.contentView?.superview), name: "snippets")
        controller.navigation.selectSettings(.general)
        RunLoop.main.run(until: Date().addingTimeInterval(1.2))
        try save(try XCTUnwrap(window.contentView?.superview), name: "settings")
        let backdrop = FolioTheme.spineGutter(for: .light)
        let centerShowcaseItem = store.quickPasteItems.dropFirst(2).first?.id
        try export(QuickPastePanelView(store: store, preferredTargetName: "Xcode",
            onPaste: { _ in }, onOpenLibrary: {}, onClose: {}, initialMode: .fan,
            initialSelectionID: centerShowcaseItem)
                .padding(12).background(backdrop),
            size: NSSize(width: QuickPastePanelLayout.floatingCarouselWidth + 24,
                         height: QuickPastePanelLayout.floatingCarouselHeight + 24),
            name: "quick-paste-fan")
        // NSPopover's compositor-owned edge is not included by cacheDisplay.
        // Supply its rounded presentation frame around the unmodified app content.
        let menuHeight = ceil(NSHostingController(rootView: MenuBarView(store: store)
            .environment(\.locale, Locale(identifier: "zh-Hans"))).view.fittingSize.height)
        try export(MenuBarView(store: store)
            .frame(width: 360, height: menuHeight)
            .clipShape(RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Color.black.opacity(0.16), lineWidth: 1))
            .shadow(color: Color.black.opacity(0.12), radius: 6, y: 3)
            .padding(12).background(backdrop),
            size: NSSize(width: 384, height: menuHeight + 24), name: "menu")

        let codeText = """
        import Foundation

        struct ClipboardEntry {
            let title: String
            let content: String

            func summary() -> String {
                String(content.prefix(80))
            }
        }

        let entry = ClipboardEntry(
            title: "项目笔记",
            content: "复制过的内容，随时找回。"
        )
        print(entry.summary())

        let entries = [entry]
        let titles = entries.map { $0.title }
        for title in titles {
            print(title)
        }
        """
        let markdownText = """
        # 项目笔记

        - 完成界面调整
        - 整理使用说明

        | 功能 | 状态 |
        | --- | --- |
        | 快速粘贴 | 已完成 |
        | 图片缩放 | 已完成 |

        **复制过的内容，随时找回。**

        ---

        下一步：整理版本说明，检查下载链接。

        ## 发布检查

        - 检查快捷键
        - 检查历史记录
        - 检查图片缩放
        - 更新下载页面
        - 整理使用反馈
        """
        let code = ClipboardClassifier.makeItem(text: codeText, sourceApp: "Xcode",
            sourceBundleID: nil, autoProtectSecrets: false, existingItem: nil)
        let markdown = ClipboardClassifier.makeItem(text: markdownText, sourceApp: "文本编辑",
            sourceBundleID: nil, autoProtectSecrets: false, existingItem: nil)
        RunLoop.main.run(until: Date().addingTimeInterval(1.1))
        func detail(_ item: ClipboardItem, preferMarkdownPreview: Bool = false) -> some View {
            ZStack(alignment: .top) {
                Color.white
                LibraryInspectorOverlay(item: item, store: store, palette: .resolve(for: .light),
                    maxHeight: 576, contentWidth: 340, compactShadow: true,
                    preferMarkdownPreview: preferMarkdownPreview, onClose: {}).frame(width: 340)
                    .overlay(RoundedRectangle(cornerRadius: 22)
                        .strokeBorder(Color.black.opacity(0.16), lineWidth: 1))
                    .padding(24)
            }.frame(width: 388)
        }
        try export(detail(code), size: NSSize(width: 388, height: 624), name: "code-detail")
        // The 源码/预览 control is a SwiftUI pill, so the preview is selected up front.
        try export(detail(markdown, preferMarkdownPreview: true), size: NSSize(width: 388, height: 624), name: "markdown-preview")
        try export(detail(imageItem), size: NSSize(width: 388, height: 624), name: "image-detail") { root in
            let window = try XCTUnwrap(root.window)
            let drawer = try XCTUnwrap(InspectorViewLocator.view(named: InspectorAnchor.card, in: window))
            window.setContentSize(NSSize(width: 388, height: ceil(drawer.bounds.height) + 48))
        }

        // Additional opt-in checks keep the normal documentation export fast. All the
        // windows below share only the fixtures and the temporary defaults suite above.
        guard ProcessInfo.processInfo.environment["CLIPFLOW_DETAIL_SHOTS"] == "1" else { return }
        let compact = NSSize(width: ClipFlowLayout.libraryMinWidth, height: ClipFlowLayout.libraryMinHeight)
        window.setContentSize(compact)
        func savePage(_ name: String, dark: Bool = false) throws {
            NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            window.appearance = NSApp.appearance
            RunLoop.main.run(until: Date().addingTimeInterval(0.65))
            try save(try XCTUnwrap(window.contentView?.superview), name: name)
        }
        controller.navigation.selectSettings(.privacy)
        try savePage("privacy-compact")
        controller.navigation.settingsDraft.excludedAppsText += "\ncom.example.preview"
        try savePage("privacy-draft")
        controller.navigation.selectSettings(.sync)
        try savePage("sync-dark", dark: true)
        controller.navigation.select(.history)
        store.selectedCategory = .protected
        try savePage("protected-card")
        store.selectedCategory = .all
        let rows = store.filteredItems
        let table = try XCTUnwrap(rows.first(where: { $0.sourceApp == "Microsoft Excel" }))
        store.select(table)
        try savePage("table-compact")
        let middle = rows[rows.count / 2]
        store.select(middle)
        try savePage("deck-compact", dark: true)
        store.searchText = "此关键词没有命中"
        try savePage("search-empty")
        store.searchText = ""
        store.select(middle)
        let extraction = CardExtractionModel()
        extraction.expand(itemID: middle.id, reduceMotion: true)
        try export(FolioTimeDeckView(items: rows, store: store, selection: store.historySelection,
            pasteStack: store.pasteStack, extraction: extraction, palette: .resolve(for: .light),
            onInspectOverlay: { _ in }, onPasteItem: { _ in })
            .padding(16).background(FolioTheme.folioPage(for: .light)),
            size: NSSize(width: 560, height: 482), name: "extracted-detail")
        try export(QuickPastePanelView(store: store, preferredTargetName: "文本编辑",
            onPaste: { _ in }, onOpenLibrary: {}, onClose: {}, initialMode: .fan,
            initialSelectionID: middle.id).padding(12).background(backdrop),
            size: NSSize(width: QuickPastePanelLayout.floatingCarouselWidth + 24,
                         height: QuickPastePanelLayout.floatingCarouselHeight + 24), name: "fan-text")
    }
}
