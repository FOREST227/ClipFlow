import Combine

/// Selection changes are independent of clipboard content and settings.
@MainActor
final class HistorySelection: ObservableObject {
    @Published var itemID: ClipboardItem.ID? {
        didSet { if oldValue != itemID { pendingListScrollID = nil } }
    }
    // Opening the library can precede both creation of the list and a filter update.
    // Retain just this explicit jump, never a normal selection or a private payload.
    private(set) var pendingListScrollID: ClipboardItem.ID?

    func selectForLibrary(_ id: ClipboardItem.ID, mode: LibraryViewMode) {
        select(id, reveal: false)
        pendingListScrollID = mode == .list ? id : nil
        revealRequests.send(id)
    }

    func didShowListRow(_ id: ClipboardItem.ID) {
        if pendingListScrollID == id { pendingListScrollID = nil }
    }

    /// Keyboard navigation asks the owning list to scroll; pointer selection never does.
    let revealRequests = PassthroughSubject<ClipboardItem.ID, Never>()

    func select(_ id: ClipboardItem.ID, reveal: Bool) {
        if itemID != id { itemID = id }
        if reveal { revealRequests.send(id) }
    }

    /// Moves within `ids`, clamping at both ends. Returns the newly selected id.
    @discardableResult
    func move(by offset: Int, in ids: [ClipboardItem.ID]) -> ClipboardItem.ID? {
        guard !ids.isEmpty else { return nil }
        let next: Int
        if let itemID, let current = ids.firstIndex(of: itemID) {
            next = min(max(current + offset, 0), ids.count - 1)
        } else {
            next = offset < 0 ? ids.count - 1 : 0
        }
        select(ids[next], reveal: true)
        return ids[next]
    }
}
