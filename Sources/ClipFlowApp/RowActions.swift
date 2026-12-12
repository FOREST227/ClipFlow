import AppKit
import SwiftUI

/// One entry of a clipboard row's context menu.
enum ClipboardRowMenuEntry {
    case action(title: String, symbol: String, handler: () -> Void)
    case separator
}

@MainActor
enum ClipboardRowMenu {
    static func make(_ entries: [ClipboardRowMenuEntry]) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        for entry in entries {
            switch entry {
            case .separator:
                menu.addItem(.separator())
            case let .action(title, symbol, handler):
                menu.addItem(ClipboardRowMenuItem(title: title, symbol: symbol, handler: handler))
            }
        }
        return menu
    }

    /// Shared by the history list and the quick-paste panel. `leading` carries
    /// the surface-specific primary entries (details, paste).
    static func entries(for item: ClipboardItem, store: ClipFlowStore,
                        leading: [ClipboardRowMenuEntry],
                        excelBundleIDs: [String?]? = nil) -> [ClipboardRowMenuEntry] {
        let id = item.id
        var entries = leading
        entries.append(.action(title: "复制", symbol: "doc.on.doc") { [weak store] in
            guard let current = store?.item(withID: id) else { return }
            ClipFlowRuntime.shared.copyToClipboard(current)
        })
        if SpreadsheetClipboard.hasOriginalTypes(item) {
            entries.append(.action(title: SpreadsheetClipboard.copyOnlyTitle, symbol: "clipboard") { [weak store] in
                guard let current = store?.item(withID: id) else { return }
                ClipFlowRuntime.shared.copyOriginalToClipboard(current)
            })
        }
        let excelBundles = excelBundleIDs ?? ExcelInsertContext.currentBundleIDs()
        if ExcelInsertOffer.shouldOffer(item: item, bundleIDs: excelBundles) {
            entries.append(.action(title: SpreadsheetShift.down.menuTitle, symbol: "arrow.down.to.line") { [weak store] in
                guard let current = store?.item(withID: id) else { return }
                ClipFlowRuntime.shared.insertIntoExcel(current, shift: .down)
            })
            entries.append(.action(title: SpreadsheetShift.right.menuTitle, symbol: "arrow.right.to.line") { [weak store] in
                guard let current = store?.item(withID: id) else { return }
                ClipFlowRuntime.shared.insertIntoExcel(current, shift: .right)
            })
        }
        if PlainTextPaste.hasRichText(item) {
            entries.append(.action(title: PlainTextPaste.pasteTitle, symbol: "text.alignleft") { [weak store] in
                guard let current = store?.item(withID: id) else { return }
                ClipFlowRuntime.shared.pastePlainText(current)
            })
            entries.append(.action(title: PlainTextPaste.copyTitle, symbol: "doc.plaintext") { [weak store] in
                guard let current = store?.item(withID: id) else { return }
                ClipFlowRuntime.shared.copyPlainText(current)
            })
        }
        entries.append(.action(title: item.pinned ? "取消置顶" : "置顶",
            symbol: item.pinned ? "pin.slash" : "pin") { [weak store] in store?.togglePin(id) })
        if store.isLegacyLocked(item) {
            entries.append(.action(title: "导入这条旧记录", symbol: "lock.open") { [weak store] in
                guard let store, let current = store.item(withID: id), store.isLegacyLocked(current) else { return }
                store.requestReveal(current, importLegacy: true)
            })
        } else if item.privacy != .standard {
            entries.append(.action(title: store.isRevealed(item) ? "隐藏内容" : "显示内容",
                symbol: store.isRevealed(item) ? "eye.slash" : "eye") { [weak store] in store?.toggleReveal(id) })
        }
        if let url = item.primaryURL {
            entries.append(.action(title: "访问链接", symbol: "safari") { NSWorkspace.shared.open(url) })
        }
        if SnippetLibrary.canSave(item) {
            entries.append(.action(title: "存为片段", symbol: "text.badge.plus") { [weak store] in
                store?.requestSaveSnippet(fromItemID: id)
            })
        }
        entries.append(.separator)
        entries.append(.action(title: "删除条目", symbol: "trash") { [weak store] in store?.delete(id) })
        return entries
    }
}

private final class ClipboardRowMenuItem: NSMenuItem {
    private var handler: (() -> Void)?

    convenience init(title: String, symbol: String, handler: @escaping () -> Void) {
        self.init(title: title, action: #selector(ClipboardRowMenuItem.performHandler), keyEquivalent: "")
        self.handler = handler
        target = self
        image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
    }

    @objc private func performHandler() { handler?() }
}

/// Hover is published separately so it repaints only the action bar, never the card.
@MainActor
final class RowHoverState: ObservableObject {
    @Published var isHovered = false
    @Published private(set) var confirmedAction: LibraryCardAction?
    private var confirmationToken = 0

    /// Briefly swaps an action's icon for a checkmark.
    func confirm(_ action: LibraryCardAction) {
        confirmationToken += 1
        let token = confirmationToken
        confirmedAction = action
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            guard let self, self.confirmationToken == token else { return }
            self.confirmedAction = nil
        }
    }
}

enum LibraryCardAction: Int, CaseIterable {
    case copy, pin, queue, paste, delete

    /// Delete stays in the context menu and in VoiceOver actions.
    static let hoverActions: [LibraryCardAction] = [.copy, .pin, .queue, .paste]
}

/// The action bar is drawn by SwiftUI but clicked through the row's native
/// event handling, so both sides share this geometry.
enum LibraryCardActionLayout {
    static let buttonSize = CGSize(width: 24, height: 22)
    static let spacing: CGFloat = 3
    static let padding: CGFloat = 2
    static let trailingInset: CGFloat = 10
    static let topInset: CGFloat = 5

    static var barSize: CGSize {
        let count = CGFloat(LibraryCardAction.hoverActions.count)
        return CGSize(width: count * buttonSize.width + (count - 1) * spacing + 2 * padding,
            height: buttonSize.height + 2 * padding)
    }

    /// `point` is measured from the row's top-left corner.
    static func action(at point: CGPoint, rowWidth: CGFloat) -> LibraryCardAction? {
        let bar = CGRect(x: rowWidth - trailingInset - barSize.width, y: topInset,
            width: barSize.width, height: barSize.height)
        guard bar.minX >= 0, bar.contains(point) else { return nil }
        let x = point.x - bar.minX - padding
        guard x >= 0 else { return LibraryCardAction.hoverActions.first }
        let index = min(LibraryCardAction.hoverActions.count - 1, Int(x / (buttonSize.width + spacing)))
        return LibraryCardAction.hoverActions[index]
    }
}

enum HistoryPasteRouting {
    /// Same index rule as quick paste: ⌘1 is the first visible row.
    static func item(at index: Int, in items: [ClipboardItem]) -> ClipboardItem? {
        items.indices.contains(index) ? items[index] : nil
    }
}

struct LibraryCardActionBar: View {
    @ObservedObject var hover: RowHoverState
    @ObservedObject var pasteStack: PasteStackState
    let itemID: UUID
    let pinned: Bool
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var isQueued: Bool {
        pasteStack.contains(itemID)
    }

    var body: some View {
        let accent = FolioTheme.sageAccent(for: colorScheme)
        HStack(spacing: LibraryCardActionLayout.spacing) {
            ForEach(LibraryCardAction.hoverActions, id: \.self) { action in
                let confirmed = hover.confirmedAction == action
                let highlighted = confirmed || (action == .queue && isQueued) || action == .paste
                Image(systemName: confirmed ? "checkmark" : symbol(for: action))
                    .font(.system(size: 11, weight: confirmed || action == .paste ? .bold : .medium))
                    .foregroundStyle(
                        confirmed || (action == .queue && isQueued)
                            ? accent
                            : (action == .paste
                                ? accent
                                : (action == .delete ? ClipCategory.protected.tint : Color.primary.opacity(0.75)))
                    )
                    .frame(width: LibraryCardActionLayout.buttonSize.width,
                        height: LibraryCardActionLayout.buttonSize.height)
                    .background(
                        (highlighted ? accent.opacity(action == .paste ? 0.14 : 0.12) : Color.primary.opacity(0.06)),
                        in: RoundedRectangle(cornerRadius: ClipFlowLayout.controlRadius, style: .continuous)
                    )
                    .help(title(for: action))
            }
        }
        .padding(LibraryCardActionLayout.padding)
        .background(FolioTheme.deckCardFill(depth: 0, for: colorScheme),
            in: RoundedRectangle(cornerRadius: ClipFlowLayout.controlRadius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: ClipFlowLayout.controlRadius, style: .continuous)
            .strokeBorder(FolioTheme.hairline(for: colorScheme), lineWidth: 1))
        .padding(.trailing, LibraryCardActionLayout.trailingInset)
        .padding(.top, LibraryCardActionLayout.topInset)
        .opacity(hover.isHovered ? 1 : 0)
        .offset(y: hover.isHovered || reduceMotion ? 0 : -2)
        .animation(reduceMotion ? nil : ClipFlowMotion.fade, value: hover.isHovered)
        .animation(reduceMotion ? nil : ClipFlowMotion.fade, value: hover.confirmedAction)
        .accessibilityHidden(true)
    }

    private func symbol(for action: LibraryCardAction) -> String {
        switch action {
        case .copy: "doc.on.doc"
        case .pin: pinned ? "pin.slash" : "pin"
        case .queue: isQueued ? "checkmark.circle.fill" : "plus.circle"
        case .paste: "arrow.turn.down.left"
        case .delete: "trash"
        }
    }

    private func title(for action: LibraryCardAction) -> String {
        switch action {
        case .copy: "复制"
        case .pin: pinned ? "取消置顶" : "置顶"
        case .queue: isQueued ? "移出顺序粘贴" : "加入顺序粘贴"
        case .paste: "直接粘贴"
        case .delete: "删除条目"
        }
    }
}

enum ListKeyCommand: Equatable {
    case moveUp, moveDown, activate, pastePlain, toggleDetails
    case pasteIndex(Int)
    case showHistory
    case showSnippets
    case reorder(Int)

    /// - Parameters:
    ///   - isEditingText: a text field owns keyboard focus.
    ///   - isComposing: an input method has uncommitted text; every key belongs to it.
    ///   - queryIsEmpty: Space only reaches the list while the search field is empty.
    static func resolve(keyCode: UInt16, modifiers: NSEvent.ModifierFlags,
                        isEditingText: Bool, isComposing: Bool, queryIsEmpty: Bool,
                        allowHorizontalArrows: Bool = false) -> ListKeyCommand? {
        guard !isComposing else { return nil }
        let active = modifiers.intersection([.command, .option, .control, .shift])
        if active == .command, let index = digitKeyCodes.firstIndex(of: keyCode) {
            return .pasteIndex(index)
        }
        // ⇧↩ pastes the quick-paste selection as plain text. Keypad Return counts too.
        if active == .shift, keyCode == 36 || keyCode == 76 {
            return .pastePlain
        }
        if active == .control {
            switch keyCode {
            case 123: return .showHistory
            case 124: return .showSnippets
            default: break
            }
        }
        if active == .option, !isEditingText {
            switch keyCode {
            case 126: return .reorder(-1)
            case 125: return .reorder(1)
            default: break
            }
        }
        guard active.isEmpty else { return nil }
        switch keyCode {
        case 126: return .moveUp
        case 125: return .moveDown
        case 123: return allowHorizontalArrows && (!isEditingText || queryIsEmpty) ? .moveUp : nil
        case 124: return allowHorizontalArrows && (!isEditingText || queryIsEmpty) ? .moveDown : nil
        case 36, 76: return .activate
        case 49: return !isEditingText || queryIsEmpty ? .toggleDetails : nil
        default: return nil
        }
    }

    /// ANSI key codes for 1...9, independent of the active input source.
    private static let digitKeyCodes: [UInt16] = [18, 19, 20, 21, 23, 22, 26, 28, 25]
}

/// Window-scoped key handling that still works while the search field has focus.
struct ListKeyCommandMonitor: NSViewRepresentable {
    var queryIsEmpty = true
    var allowHorizontalArrows = false
    let onCommand: (ListKeyCommand) -> Bool
    @Environment(\.isEnabled) private var scopeEnabled

    func makeNSView(context: Context) -> ListKeyCommandView {
        let view = ListKeyCommandView()
        updateNSView(view, context: context)
        return view
    }
    func updateNSView(_ view: ListKeyCommandView, context: Context) {
        view.queryIsEmpty = queryIsEmpty
        view.allowHorizontalArrows = allowHorizontalArrows
        view.onCommand = onCommand
        view.scopeEnabled = scopeEnabled
    }
    static func dismantleNSView(_ view: ListKeyCommandView, coordinator: ()) { view.stop() }
}

final class ListKeyCommandView: NSView {
    var queryIsEmpty = true
    var allowHorizontalArrows = false
    var onCommand: (ListKeyCommand) -> Bool = { _ in false }
    var scopeEnabled = true
    private var monitor: Any?

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        stop()
        guard window != nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            self?.handle(event) == true ? nil : event
        }
    }

    @discardableResult
    func handle(_ event: NSEvent) -> Bool {
        guard scopeEnabled, !isHiddenOrHasHiddenAncestor, event.type == .keyDown,
              let window, window.isVisible, event.windowNumber == window.windowNumber else { return false }
        let editor = window.firstResponder as? NSTextView
        guard let command = ListKeyCommand.resolve(keyCode: event.keyCode, modifiers: event.modifierFlags,
            isEditingText: editor != nil, isComposing: editor?.hasMarkedText() == true,
            queryIsEmpty: queryIsEmpty, allowHorizontalArrows: allowHorizontalArrows) else { return false }
        // With Full Keyboard Access, Space activates the focused control.
        if command == .toggleDetails, editor == nil, window.firstResponder !== window,
           NSApp.isFullKeyboardAccessEnabled { return false }
        let previous = LibrarySearchFocus.eventWindow
        LibrarySearchFocus.eventWindow = window
        defer { LibrarySearchFocus.eventWindow = previous }
        return onCommand(command)
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }
}
