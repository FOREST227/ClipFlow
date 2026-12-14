import SwiftUI

enum ClearHistoryConfirmation {
    static func message(unpinnedCount: Int) -> String {
        "清空未置顶的 \(unpinnedCount) 条，置顶保留"
    }

    static func canRequest(unpinnedCount: Int) -> Bool {
        unpinnedCount > 0
    }
}

struct LibraryView: View {
    @ObservedObject var store: ClipFlowStore
    let palette: ClipFlowPalette
    var deckExtraction: CardExtractionModel = CardExtractionModel()
    var onInspectFrom: ((ClipboardItem, InspectorSourceAnchor) -> Void)? = nil
    let onInspectItem: (ClipboardItem) -> Void
    @ViewState private var confirmsClearHistory = false
    @Environment(\.colorScheme) private var colorScheme

    private var unpinnedCount: Int { store.items.filter { !$0.pinned }.count }

    var body: some View {
        let items = store.filteredItems
        let searching = !store.searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        VStack(alignment: .leading, spacing: 10) {
            // Clean flush Folio subheader bar (equal left/right edges, no instructional caption clutter)
            HStack(spacing: 8) {
                FolioListHeading(title: searching ? "搜索结果" : store.selectedCategory.title,
                                 count: "\(items.count) 条")
                Spacer(minLength: 4)
                if store.libraryViewMode == .list, !items.isEmpty {
                    Button {
                        if let item = store.selectedItem { onInspectItem(item) }
                    } label: {
                        Label("详情", systemImage: "arrow.up.left.and.arrow.down.right")
                            .font(.system(size: ClipFlowType.meta, weight: .medium))
                            .frame(height: 24)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(FolioTheme.sageAccent(for: colorScheme))
                    .help("查看所选卡片详情（空格）")
                    .accessibilityLabel("查看所选卡片详情")
                }
                PasteStackSubheaderToggle(pasteStack: store.pasteStack)
                Menu {
                    Button("清空全部历史中的未置顶记录…", role: .destructive) { confirmsClearHistory = true }
                        .disabled(!ClearHistoryConfirmation.canRequest(unpinnedCount: unpinnedCount))
                } label: {
                    Image(systemName: "ellipsis.circle").font(.system(size: 15, weight: .medium))
                        .frame(width: 24, height: 24)
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .accessibilityLabel("历史记录管理")
                .help("管理历史记录")
                .confirmationDialog(
                    ClearHistoryConfirmation.message(unpinnedCount: unpinnedCount),
                    isPresented: $confirmsClearHistory,
                    titleVisibility: .visible
                ) {
                    Button("清空未置顶历史", role: .destructive) { store.clearHistory() }
                    Button("取消", role: .cancel) {}
                } message: {
                    Text("此操作会清理所有分类，不只当前筛选结果。置顶条目会保留。此操作不能撤销。")
                }
            }

            if items.isEmpty {
                EmptyLibraryView(store: store, palette: palette)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .fill(FolioTheme.recessedWell(for: colorScheme).opacity(0.45))
                    )
            } else if store.libraryViewMode == .deck {
                FolioTimeDeckView(
                    items: items,
                    store: store,
                    selection: store.historySelection,
                    pasteStack: store.pasteStack,
                    extraction: deckExtraction,
                    palette: palette,
                    onInspectFrom: onInspectFrom,
                    onInspectOverlay: onInspectItem,
                    onPasteItem: { item in
                        ClipFlowRuntime.shared.paste(item)
                    }
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                HistoryNativeList(
                    items: items,
                    revealedItemIDs: store.revealedItemIDs,
                    store: store,
                    palette: palette,
                    onInspectFrom: onInspectFrom,
                    onInspectItem: onInspectItem
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }
}

struct FolioListHeading: View {
    let title: String
    let count: String
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: ClipFlowLayout.space8) {
            Text(title).font(.system(size: ClipFlowType.sectionTitle, weight: .semibold))
            Text(count)
                .font(.system(size: ClipFlowType.body, weight: .medium)).monospacedDigit()
                .foregroundStyle(ClipFlowPalette.secondaryText(for: colorScheme))
        }
        .lineLimit(1)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

struct EmptyLibraryView: View {
    @ObservedObject var store: ClipFlowStore
    let palette: ClipFlowPalette
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let searching = !store.searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        VStack(spacing: ClipFlowLayout.space12) {
            Image(systemName: searching ? "magnifyingglass" : (store.items.isEmpty ? "book.closed" : store.selectedCategory.icon))
                .font(.system(size: 28, weight: .light))
                .foregroundStyle(store.selectedCategory.labelColor(for: colorScheme))
                .accessibilityHidden(true)
            Text(searching ? "没有匹配的卡片" : (store.items.isEmpty ? "活页夹尚无剪贴卡片" : "这个分类还没有卡片"))
                .font(.system(size: 15, weight: .semibold))
            Group {
                if searching {
                    Text("试试更短的关键词，或清除搜索条件。")
                } else if store.items.isEmpty && store.capturePaused {
                    Text("剪贴监听已暂停。恢复监听后，新复制的内容会出现在这里。")
                } else if store.items.isEmpty {
                    (Text("复制文字、代码或图片后会自动归入叠卡盒。\n按 ")
                        + ShortcutGlyphLayout.text(for: store.quickPasteShortcut, pointSize: 12)
                        + Text(" 可随时呼出快速粘贴。"))
                        .accessibilityLabel("复制文字或图片后会出现在这里。按 \(store.quickPasteShortcut.displayName) 可随时快速回贴。")
                } else {
                    Text(store.selectedCategory.subtitle)
                }
            }
            .font(.system(size: 12))
            .foregroundStyle(ClipFlowPalette.secondaryText(for: colorScheme))
            .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            if searching {
                Button("清除搜索") { store.searchText = "" }
                    .buttonStyle(FolioButtonStyle(prominence: .tonalAccent))
            } else if !store.items.isEmpty {
                Button("查看全部卡片") { store.searchText = ""; store.selectedCategory = .all }
                    .buttonStyle(FolioButtonStyle(prominence: .tonalAccent))
            }
        }
        .padding(ClipFlowLayout.space24)
    }
}
