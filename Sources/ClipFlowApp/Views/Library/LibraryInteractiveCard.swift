import AppKit
import SwiftUI

/// SwiftUI draws these two tools. The native row uses the very same slots for clicks.
enum LockedLibraryTool: CaseIterable {
    case pin, inspect

    static let buttonWidth: CGFloat = 30
    static var width: CGFloat {
        let layout = LibraryCardActionLayout.self
        return 2 * layout.padding + 2 * buttonWidth + layout.spacing
    }

    static func hit(at point: CGPoint, rowWidth: CGFloat) -> Self? {
        let layout = LibraryCardActionLayout.self
        let bar = CGRect(x: rowWidth - layout.trailingInset - width, y: layout.topInset,
                         width: width, height: layout.barSize.height)
        guard bar.minX >= 0, bar.contains(point) else { return nil }
        return point.x < bar.midX ? .pin : .inspect
    }
}

/// Both list hosts resolve the current item again at the moment of dispatch.
@MainActor
enum LibraryRowActions {
    static func perform(_ action: LibraryCardAction, id: UUID, store: ClipFlowStore) -> Bool {
        guard let item = store.item(withID: id) else { return false }
        guard !item.needsExplicitReveal || action == .pin || action == .delete else { return false }
        switch action {
        case .copy: return ClipFlowRuntime.shared.copyToClipboard(item)
        case .pin: store.togglePin(id)
        case .queue: store.pasteStack.toggle(id)
        case .paste: ClipFlowRuntime.shared.paste(item)
        case .delete: store.delete(id)
        }
        return true
    }

    static func menu(id: UUID, store: ClipFlowStore, inspect: @escaping () -> Void) -> [ClipboardRowMenuEntry] {
        guard let item = store.item(withID: id) else { return [] }
        let details = ClipboardRowMenuEntry.action(title: "查看详情", symbol: "arrow.up.left.and.arrow.down.right", handler: inspect)
        if item.needsExplicitReveal {
            let legacy = store.isLegacyLocked(item)
            return [
                details,
                .action(title: item.pinned ? "取消置顶" : "置顶", symbol: item.pinned ? "pin.slash" : "pin") { [weak store] in
                    store?.togglePin(id)
                },
                .action(title: legacy ? "导入这条旧记录" : "显示内容", symbol: legacy ? "lock.open" : "eye") { [weak store] in
                    guard let store, let current = store.item(withID: id), current.needsExplicitReveal,
                          store.isLegacyLocked(current) == legacy else { return }
                    store.requestReveal(current, importLegacy: legacy)
                },
                .separator,
                .action(title: "删除条目", symbol: "trash") { [weak store] in store?.delete(id) }
            ]
        }
        return ClipboardRowMenu.entries(for: item, store: store, leading: [
            details,
            .action(title: "粘贴", symbol: "arrow.down.doc") { [weak store] in
                guard let store else { return }
                _ = perform(.paste, id: id, store: store)
            }
        ])
    }
}

struct LibraryInteractiveCard: NSViewRepresentable {
    @Environment(\.isEnabled) private var isEnabled
    let item: ClipboardItem
    let store: ClipFlowStore
    let displayedSnippet: String
    let palette: ClipFlowPalette
    var onInspectFrom: ((InspectorSourceAnchor) -> Void)? = nil
    let onSelect: () -> Void
    let onInspect: () -> Void

    func makeNSView(context: Context) -> LibraryInteractiveHostingView {
        let view = LibraryInteractiveHostingView()
        configure(view)
        return view
    }

    func updateNSView(_ nsView: LibraryInteractiveHostingView, context: Context) {
        configure(nsView)
    }

    private func configure(_ view: LibraryInteractiveHostingView) {
        let id = item.id
        view.interactionEnabled = isEnabled
        view.identifier = NSUserInterfaceItemIdentifier(id.uuidString)
        let inspect = InspectorSourceAnchor.callback(for: view, fallback: onInspect, anchored: onInspectFrom)
        view.accessibilitySummary = ClipboardCardSummary.accessibilitySummary(for: item, store: store, fallback: displayedSnippet)
        view.pinActionTitle = item.pinned ? "取消置顶" : "置顶"
        view.lockedHeight = LibraryCardLayout.height(for: item)
        view.update(
            rootView: AnyView(
                ClipboardCard(
                    item: item,
                    displayedSnippet: displayedSnippet,
                    palette: palette,
                    store: store,
                    hover: view.hover
                )
            ),
            selectionView: AnyView(LibrarySelectionChrome(itemID: id,
                selection: store.historySelection, tint: item.kind.tint, palette: palette)),
            needsExplicitReveal: item.needsExplicitReveal,
            onSelect: onSelect,
            onInspect: inspect,
            onAction: { [weak store] action in
                guard let store else { return false }
                return LibraryRowActions.perform(action, id: id, store: store)
            },
            menuProvider: { [weak store] in
                guard let store else { return [] }
                return LibraryRowActions.menu(id: id, store: store, inspect: inspect)
            }
        )
    }
}

final class LibraryInteractiveHostingView: ClipboardRowHitView {
    private(set) var contentRevision = 0
    var accessibilitySummary = ""
    var pinActionTitle = "置顶"
    var lockedHeight: CGFloat = 0
    let hover = RowHoverState()
    private let selectionHostingView = NSHostingView(rootView: AnyView(EmptyView()))
    private let hostingView = NSHostingView(rootView: AnyView(EmptyView()))
    private var onSelect: () -> Void = {}
    private var onInspect: () -> Void = {}
    private var needsExplicitReveal = false
    private var onAction: ((LibraryCardAction) -> Bool)?
    private var hoverTrackingArea: NSTrackingArea?
    private static weak var lastClickedRow: LibraryInteractiveHostingView?
    private static var lastClickedIdentifier: NSUserInterfaceItemIdentifier?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)

        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
        setAccessibilityElement(true)
        setAccessibilityRole(.group)

        selectionHostingView.translatesAutoresizingMaskIntoConstraints = false
        selectionHostingView.wantsLayer = true
        selectionHostingView.layer?.backgroundColor = NSColor.clear.cgColor
        addSubview(selectionHostingView)
        NSLayoutConstraint.activate([
            selectionHostingView.leadingAnchor.constraint(equalTo: leadingAnchor),
            selectionHostingView.trailingAnchor.constraint(equalTo: trailingAnchor),
            selectionHostingView.topAnchor.constraint(equalTo: topAnchor),
            selectionHostingView.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])

        hostingView.translatesAutoresizingMaskIntoConstraints = false
        hostingView.wantsLayer = true
        hostingView.layer?.backgroundColor = NSColor.clear.cgColor
        addSubview(hostingView)

        NSLayoutConstraint.activate([
            hostingView.leadingAnchor.constraint(equalTo: leadingAnchor),
            hostingView.trailingAnchor.constraint(equalTo: trailingAnchor),
            hostingView.topAnchor.constraint(equalTo: topAnchor),
            hostingView.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func update(
        rootView: AnyView,
        selectionView: AnyView? = nil,
        needsExplicitReveal: Bool = false,
        onSelect: @escaping () -> Void,
        onInspect: @escaping () -> Void,
        onAction: ((LibraryCardAction) -> Bool)? = nil,
        menuProvider: (() -> [ClipboardRowMenuEntry])? = nil
    ) {
        contentRevision += 1
        hostingView.rootView = rootView
        if let selectionView { selectionHostingView.rootView = selectionView }
        self.onSelect = onSelect
        self.onInspect = onInspect
        self.needsExplicitReveal = needsExplicitReveal
        self.onAction = onAction
        self.menuProvider = menuProvider ?? { [] }
        if onAction == nil { setHovered(false) }
        refreshAccessibilityActions()
    }

    override var fittingSize: NSSize {
        guard lockedHeight > 0 else { return super.fittingSize }
        let width = bounds.width > 1 ? bounds.width : super.fittingSize.width
        return NSSize(width: width, height: lockedHeight)
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .group }
    override func accessibilityLabel() -> String? { accessibilitySummary }
    override func accessibilityChildren() -> [Any]? { [] }
    override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
        interactionEnabled ? rowAccessibilityActions : nil
    }

    private var rowAccessibilityActions: [NSAccessibilityCustomAction] = []

    private func refreshAccessibilityActions() {
        guard onAction != nil else {
            rowAccessibilityActions = []
            return
        }
        func action(_ title: String, _ command: LibraryCardAction) -> NSAccessibilityCustomAction {
            NSAccessibilityCustomAction(name: title) { [weak self] in self?.perform(command) ?? false }
        }
        let pin = action(pinActionTitle, .pin)
        let delete = action("删除", .delete)
        if needsExplicitReveal {
            let inspect = NSAccessibilityCustomAction(name: "查看详情") { [weak self] in
                guard let self, self.interactionEnabled else { return false }
                self.openDetails()
                return true
            }
            rowAccessibilityActions = [inspect, pin, delete]
        } else {
            rowAccessibilityActions = [action("复制", .copy), pin, action("加入或移出顺序粘贴", .queue), action("粘贴", .paste), delete]
        }
    }

    private func perform(_ action: LibraryCardAction) -> Bool {
        guard interactionEnabled, !needsExplicitReveal || action == .pin || action == .delete else { return false }
        return onAction?(action) ?? false
    }

    /// Opens the detail drawer from this row (double click, middle click, menu, keyboard).
    override func openDetails() {
        guard interactionEnabled else { return }
        onInspect()
    }

    override func mouseDown(with event: NSEvent) {
        guard !redirectLeftClickIfNeeded(event) else { return }
        if needsExplicitReveal, let point = hoverPoint(for: event),
           let tool = LockedLibraryTool.hit(at: point, rowWidth: bounds.width) {
            Self.lastClickedRow = nil
            setHovered(false)
            switch tool {
            case .pin: _ = perform(.pin)
            case .inspect: openDetails()
            }
            return
        }
        if !needsExplicitReveal, let point = hoverPoint(for: event),
           let action = LibraryCardActionLayout.action(at: point, rowWidth: bounds.width) {
            Self.lastClickedRow = nil
            if action == .copy || action == .queue {
                if perform(action) { hover.confirm(action) }
            }
            // Pinning, pasting, and deleting move rows or switch focus under a resting pointer.
            else { setHovered(false); _ = perform(action) }
            return
        }
        // AppKit's click count belongs to the event sequence, not this item:
        // both clicks must land on the same row showing the same item.
        let isDoubleClick = event.clickCount == 2 && Self.lastClickedRow === self
            && Self.lastClickedIdentifier == identifier
        Self.lastClickedRow = isDoubleClick ? nil : self
        Self.lastClickedIdentifier = identifier
        onSelect()
        if isDoubleClick { openDetails() }
    }

    private func hoverPoint(for event: NSEvent) -> CGPoint? {
        guard interactionEnabled, onAction != nil, hover.isHovered,
              let window, event.windowNumber == window.windowNumber else { return nil }
        let point = convert(event.locationInWindow, from: nil)
        return CGPoint(x: point.x, y: isFlipped ? point.y : bounds.height - point.y)
    }

    override func rightMouseDown(with event: NSEvent) {
        guard interactionEnabled else { return }
        Self.lastClickedRow = nil
        guard let menu = contextMenu() else { return }
        onSelect()
        Self.presentContextMenu(menu, event, self)
    }

    override func otherMouseDown(with event: NSEvent) {
        guard interactionEnabled else { return }
        if event.buttonNumber == 2 {
            openDetails()
        } else {
            super.otherMouseDown(with: event)
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? { contextMenu() }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverTrackingArea { removeTrackingArea(hoverTrackingArea) }
        let area = NSTrackingArea(rect: .zero,
            options: [.mouseEnteredAndExited, .mouseMoved, .activeInKeyWindow, .inVisibleRect],
            owner: self, userInfo: nil)
        addTrackingArea(area)
        hoverTrackingArea = area
    }

    override func mouseEntered(with event: NSEvent) { setHovered(true) }
    override func mouseMoved(with event: NSEvent) { setHovered(true) }
    override func mouseExited(with event: NSEvent) { setHovered(false) }
    override func rowInteractionWasDisabled() { setHovered(false) }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { setHovered(false) }
    }

    // Tracking areas do not follow content scrolled under a resting pointer.
    override func scrollWheel(with event: NSEvent) {
        setHovered(false)
        super.scrollWheel(with: event)
    }

    private func setHovered(_ hovered: Bool) {
        let next = hovered && interactionEnabled && onAction != nil
        if hover.isHovered != next { hover.isHovered = next }
    }
}

