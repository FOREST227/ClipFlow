import AppKit
import Combine
import SwiftUI

/// Document positions for the history list. Row heights are fixed, so a later
/// layout pass cannot invent a new frame for an item that is already on screen.
enum HistoryRowGeometry {
    static func place(items: [ClipboardItem], width: CGFloat) -> (frames: [CGRect], height: CGFloat) {
        var frames: [CGRect] = []
        var y: CGFloat = 0
        for (index, item) in items.enumerated() {
            let height = LibraryCardLayout.height(for: item)
            frames.append(CGRect(x: 0, y: y, width: max(1, width), height: height))
            y += height
            if index + 1 < items.count { y += LibraryCardLayout.spacing }
        }
        return (frames, y)
    }
}

/// One hosting view per item. `LazyVStack` on Xcode 26.3 allocates a new
/// `LibraryInteractiveHostingView` when the inspector lays out, even for a row
/// that already intersects the clip. This list creates a view only the first
/// time that row intersects the clip, then keeps that same view.
struct HistoryNativeList: NSViewRepresentable {
    let items: [ClipboardItem]
    let revealedItemIDs: Set<UUID>
    let store: ClipFlowStore
    let palette: ClipFlowPalette
    var onInspectFrom: ((ClipboardItem, InspectorSourceAnchor) -> Void)?
    let onInspectItem: (ClipboardItem) -> Void
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorScheme) private var colorScheme

    func makeNSView(context: Context) -> HistoryRowScrollView { HistoryRowScrollView() }

    func updateNSView(_ view: HistoryRowScrollView, context: Context) {
        view.apply(items: items, revealedItemIDs: revealedItemIDs, store: store, palette: palette,
            enabled: isEnabled, colorScheme: colorScheme, onInspectFrom: onInspectFrom,
            onInspectItem: onInspectItem)
    }
}

@MainActor
final class HistoryRowScrollView: NSScrollView {
    private let document = HistoryRowDocument()
    private var revealObservation: AnyCancellable?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        drawsBackground = false
        contentView.drawsBackground = false
        borderType = .noBorder
        hasVerticalScroller = true
        hasHorizontalScroller = false
        autohidesScrollers = true
        documentView = document
        contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification,
            object: contentView, queue: nil) { [weak self] _ in
            MainActor.assumeIsolated { self?.document.materialize() }
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func apply(items: [ClipboardItem], revealedItemIDs: Set<UUID>, store: ClipFlowStore,
        palette: ClipFlowPalette, enabled: Bool, colorScheme: ColorScheme,
        onInspectFrom: ((ClipboardItem, InspectorSourceAnchor) -> Void)?,
        onInspectItem: @escaping (ClipboardItem) -> Void) {
        if revealObservation == nil {
            revealObservation = store.historySelection.revealRequests.sink { [weak self] id in
                self?.document.materialize(scrollingTo: id)
            }
        }
        document.apply(items: items, revealedItemIDs: revealedItemIDs, store: store, palette: palette,
            enabled: enabled, colorScheme: colorScheme, onInspectFrom: onInspectFrom,
            onInspectItem: onInspectItem)
    }
}

@MainActor
final class HistoryRowDocument: NSView {
    private(set) var items: [ClipboardItem] = []
    private var revealedItemIDs: Set<UUID> = []
    private var store: ClipFlowStore?
    private var palette = ClipFlowPalette.resolve(for: .light)
    private var enabled = true
    private var colorScheme: ColorScheme = .light
    private var onInspectFrom: ((ClipboardItem, InspectorSourceAnchor) -> Void)?
    private var onInspectItem: (ClipboardItem) -> Void = { _ in }
    private var rows: [UUID: LibraryInteractiveHostingView] = [:]
    private var rendered: [UUID: ClipboardItem] = [:]
    private var renderedReveal: [UUID: Bool] = [:]
    private var materializing = false

    override var isFlipped: Bool { true }

    func apply(items: [ClipboardItem], revealedItemIDs: Set<UUID>, store: ClipFlowStore,
        palette: ClipFlowPalette, enabled: Bool, colorScheme: ColorScheme,
        onInspectFrom: ((ClipboardItem, InspectorSourceAnchor) -> Void)?,
        onInspectItem: @escaping (ClipboardItem) -> Void) {
        self.items = items
        self.revealedItemIDs = revealedItemIDs
        self.store = store
        self.palette = palette
        self.enabled = enabled
        self.colorScheme = colorScheme
        self.onInspectFrom = onInspectFrom
        self.onInspectItem = onInspectItem
        let live = Set(items.map(\.id))
        for id in Array(rows.keys) where !live.contains(id) {
            rows[id]?.removeFromSuperview()
            rows[id] = nil
            rendered[id] = nil
            renderedReveal[id] = nil
        }
        for row in rows.values { row.interactionEnabled = enabled }
        materialize()
    }

    override func layout() {
        super.layout()
        materialize()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        materialize()
    }

    func materialize(scrollingTo requestedID: UUID? = nil) {
        guard !materializing, let store, let scroll = enclosingScrollView else { return }
        materializing = true
        defer { materializing = false }
        let origin = scroll.contentView.bounds.origin
        let clip = scroll.contentView.bounds
        let width = clip.width > 1 ? clip.width : max(bounds.width, 1)
        let placed = HistoryRowGeometry.place(items: items, width: width)
        let height = max(placed.height, clip.height)
        if abs(frame.width - width) > 0.5 || abs(frame.height - height) > 0.5 {
            setFrameSize(NSSize(width: width, height: height))
        }
        if scroll.contentView.bounds.origin != origin {
            scroll.contentView.scroll(to: origin)
            scroll.reflectScrolledClipView(scroll.contentView)
        }
        // Use the newly laid-out rows, even if the previous filter did not contain the target.
        // A subsequent bounds notification must not override the user's own scroll position.
        let selection = store.historySelection
        if enabled, window != nil, clip.height > 1, clip.width > 1,
           let id = requestedID ?? selection.pendingListScrollID, id == selection.itemID,
           let index = items.firstIndex(where: { $0.id == id }) {
            let row = placed.frames[index]
            if row.minY < clip.minY || row.maxY > clip.maxY {
                let target = row.minY < clip.minY ? row.minY : row.maxY - clip.height
                let y = min(max(0, target), max(0, height - clip.height))
                scroll.contentView.scroll(to: NSPoint(x: 0, y: y))
                scroll.reflectScrolledClipView(scroll.contentView)
            }
            let viewport = scroll.contentView.bounds
            if row.minY >= viewport.minY - 1, row.maxY <= viewport.maxY + 1 {
                selection.didShowListRow(id)
            }
        }
        let visible = scroll.contentView.bounds
        for (item, rowFrame) in zip(items, placed.frames) {
            let revealed = store.isRevealed(item)
            if let row = rows[item.id] {
                if row.frame != rowFrame { row.frame = rowFrame }
                bind(row, item: item, revealed: revealed, store: store)
            } else if rowFrame.intersects(visible) {
                let row = LibraryInteractiveHostingView()
                row.frame = rowFrame
                rows[item.id] = row
                addSubview(row)
                bind(row, item: item, revealed: revealed, store: store)
            }
        }
    }

    private func bind(_ row: LibraryInteractiveHostingView, item: ClipboardItem, revealed: Bool,
        store: ClipFlowStore) {
        row.interactionEnabled = enabled
        guard rendered[item.id] != item || renderedReveal[item.id] != revealed else { return }
        rendered[item.id] = item
        renderedReveal[item.id] = revealed
        let id = item.id
        row.identifier = NSUserInterfaceItemIdentifier(id.uuidString)
        row.lockedHeight = LibraryCardLayout.height(for: item)
        row.pinActionTitle = item.pinned ? "取消置顶" : "置顶"
        let snippet = store.displaySnippet(for: item)
        row.accessibilitySummary = ClipboardCardSummary.accessibilitySummary(for: item, store: store, fallback: snippet)
        let inspect = InspectorSourceAnchor.callback(for: row,
            fallback: { [weak self] in self?.inspect(id) },
            anchored: { [weak self] source in self?.inspect(id, source: source) })
        row.update(
            rootView: AnyView(ClipboardCard(item: item, displayedSnippet: snippet, palette: palette,
                store: store, hover: row.hover).environment(\.colorScheme, colorScheme)),
            selectionView: AnyView(LibrarySelectionChrome(itemID: id, selection: store.historySelection,
                tint: item.kind.tint, palette: palette).environment(\.colorScheme, colorScheme)),
            needsExplicitReveal: item.needsExplicitReveal,
            onSelect: { [weak self] in self?.select(id) },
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

    private func select(_ id: UUID) {
        guard let store, let item = store.item(withID: id) else { return }
        store.select(item)
    }

    private func inspect(_ id: UUID, source: InspectorSourceAnchor? = nil) {
        guard let item = items.first(where: { $0.id == id }) ?? store?.item(withID: id) else { return }
        if let source, let onInspectFrom { onInspectFrom(item, source) }
        else { onInspectItem(item) }
    }

}
