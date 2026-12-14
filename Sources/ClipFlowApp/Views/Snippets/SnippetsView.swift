import AppKit
import SwiftUI

struct SensitiveSnippetConfirmation: ViewModifier {
    @ObservedObject var store: ClipFlowStore

    func body(content: Content) -> some View {
        content.confirmationDialog(
            SnippetLibrary.sensitiveConfirmationTitle,
            isPresented: Binding(
                get: { store.sensitiveSnippetPrompt != nil },
                set: { if !$0 { store.cancelSensitiveSnippetSave() } }
            ),
            titleVisibility: .visible
        ) {
            Button("存为片段") { store.confirmSensitiveSnippetSave() }
            Button("取消", role: .cancel) {}
        } message: {
            Text(SnippetLibrary.sensitiveConfirmationMessage)
        }
    }
}

struct SnippetEditorDraft: Identifiable, Equatable {
    let id: UUID
    var existingID: UUID?
    var title: String
    var category: String
    var body: String

    static func creating() -> SnippetEditorDraft {
        SnippetEditorDraft(id: UUID(), existingID: nil, title: "", category: "", body: "")
    }

    static func editing(_ snippet: SavedSnippet) -> SnippetEditorDraft {
        SnippetEditorDraft(
            id: snippet.id,
            existingID: snippet.id,
            title: snippet.title,
            category: snippet.category ?? "",
            body: snippet.body
        )
    }
}

struct SnippetsView: View {
    var reservesTrafficLights = false
    @ObservedObject var store: ClipFlowStore
    var initialEditor: SnippetEditorDraft?
    var onToggleEdgeDock: (() -> Void)? = nil
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var searchFocused: Bool
    @State private var editor: SnippetEditorDraft?
    @State private var selectedID: UUID?
    @State private var pendingDelete: SavedSnippet?

    private var rows: [SavedSnippet] { store.snippets(matching: store.snippetSearch) }
    private var searching: Bool {
        !store.snippetSearch.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        let palette = ClipFlowPalette.resolve(for: colorScheme)
        let visibleRows = rows
        VStack(alignment: .leading, spacing: 10) {
            header
            HStack(spacing: 8) {
                FolioListHeading(title: searching ? "搜索结果" : "常用片段", count: "\(visibleRows.count) 个")
                Spacer(minLength: 4)
                Text("不随历史清理")
                    .font(.system(size: ClipFlowType.meta))
                    .foregroundStyle(ClipFlowPalette.secondaryText(for: colorScheme))
                    .lineLimit(1)
                Label(store.iCloudSyncEnabled ? "普通片段同步已开" : "仅本机", systemImage: store.iCloudSyncEnabled ? "icloud" : "desktopcomputer")
                    .font(.system(size: ClipFlowType.meta, weight: .medium))
                    .foregroundStyle(ClipFlowPalette.secondaryText(for: colorScheme))
                    .lineLimit(1)
                    .help("片段不随历史清理。受保护记录存为片段后，仅以明文留在本机。")
            }
            .frame(height: 24)
            if visibleRows.isEmpty {
                emptyState
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                snippetList(visibleRows, palette: palette)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, reservesTrafficLights ? 8 : 14)
        .padding(.bottom, 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .sheet(item: $editor) { draft in
            let localOnly = draft.existingID.flatMap { store.snippet(withID: $0) }?.localOnly == true
            SnippetEditorSheet(draft: draft, palette: palette, localOnly: localOnly) { editor = nil } onSave: { draft in
                save(draft)
                editor = nil
            }
        }
        .confirmationDialog(
            "删除这个片段？",
            isPresented: Binding(
                get: { pendingDelete != nil },
                set: { if !$0 { pendingDelete = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("删除片段", role: .destructive) {
                if let pendingDelete { store.deleteSnippet(pendingDelete.id) }
                pendingDelete = nil
            }
            Button("取消", role: .cancel) {}
        } message: {
            if let pendingDelete {
                Text(deleteMessage(pendingDelete))
            }
        }
        .onAppear {
            if editor == nil { editor = initialEditor }
            if selectedID == nil { selectedID = visibleRows.first?.id }
        }
        .onChangeBackward(of: visibleRows.map(\.id)) {
            if !visibleRows.contains(where: { $0.id == selectedID }) {
                selectedID = visibleRows.first?.id
            }
        }
        .background(
            ListKeyCommandMonitor(queryIsEmpty: store.snippetSearch.isEmpty, onCommand: handleKey)
                .frame(width: 0, height: 0)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        )
        .accessibilityElement(children: .contain)
        .accessibilityLabel("常用片段")
    }

    private var header: some View {
        HStack(spacing: 10) {
            if reservesTrafficLights {
                Spacer().frame(width: 60)
            }
            searchField
            Button {
                editor = .creating()
            } label: {
                Label("新建片段", systemImage: "plus")
            }
            .buttonStyle(FolioButtonStyle(prominence: .primary, height: 30, cornerRadius: 9))
            .fixedSize()
            .accessibilityLabel("新建片段")
            .accessibilityHint("填写标题和正文，保存后可反复粘贴")

            if let onToggleEdgeDock {
                Button(action: onToggleEdgeDock) {
                    Image(systemName: "sidebar.trailing")
                        .font(.system(size: ClipFlowType.meta, weight: .medium))
                        .foregroundStyle(ClipFlowPalette.secondaryText(for: colorScheme))
                }
                .buttonStyle(FolioButtonStyle(prominence: .secondary, height: 30, horizontalPadding: 9, cornerRadius: 9))
                .help("收起至屏幕右侧书签耳")
            }
        }
    }

    private var searchField: some View {
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(searchFocused ? FolioTheme.sageAccent(for: colorScheme) : ClipFlowPalette.secondaryText(for: colorScheme))
                .accessibilityHidden(true)
            TextField("搜索标题、内容或分类…", text: $store.snippetSearch)
                .textFieldStyle(.plain)
                .focused($searchFocused)
                .accessibilityLabel("搜索片段")
            if !store.snippetSearch.isEmpty {
                Button(action: clearSearch) { Image(systemName: "xmark.circle.fill").frame(width: 20, height: 24) }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("清除片段搜索")
                    .help("清除搜索")
            }
        }
        .font(.system(size: ClipFlowType.body))
        .padding(.horizontal, 10)
        .frame(minWidth: 0, maxWidth: .infinity)
        .frame(height: 30)
        .background(FolioTheme.recessedWell(for: colorScheme), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous)
            .strokeBorder(searchFocused ? FolioTheme.sageAccent(for: colorScheme) : FolioTheme.hairline(for: colorScheme),
                          lineWidth: searchFocused ? 1.4 : 0.75))
        .animation(reduceMotion ? nil : ClipFlowMotion.press, value: searchFocused)
    }

    private func clearSearch() {
        store.snippetSearch = ""
        searchFocused = true
    }

    private var emptyState: some View {
        VStack(spacing: ClipFlowLayout.space12) {
            ZStack {
                ForEach(0..<3) { index in
                    let sheet = RoundedRectangle(cornerRadius: 6, style: .continuous)
                    sheet.fill(FolioTheme.deckCardFill(depth: 2 - index, for: colorScheme))
                        .overlay(sheet.strokeBorder(FolioTheme.hairline(for: colorScheme), lineWidth: 0.8))
                        .shadow(color: .black.opacity(0.09), radius: 2, y: 2)
                        .frame(width: 42, height: 50)
                        .rotationEffect(.degrees(index == 2 ? 0 : (index == 0 ? -16 : 16)), anchor: .bottom)
                }
                Image(systemName: searching ? "magnifyingglass" : "text.quote")
                    .font(.system(size: 19, weight: .medium))
                    .foregroundStyle(FolioTheme.sageAccent(for: colorScheme))
            }
            .padding(.bottom, 6)
            .accessibilityHidden(true)
            Text(searching ? "没有匹配的片段" : "还没有常用片段")
                .font(.system(size: 16, weight: .semibold))
            Text(searching ? "试试更短的关键词，或按分类搜索。" : "把地址、签名和常用回复存为片段。\n清理剪贴历史时，这些片段会保留。")
                .font(.system(size: 12))
                .foregroundStyle(ClipFlowPalette.secondaryText(for: colorScheme))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            if searching {
                Button("清除搜索", action: clearSearch)
                    .buttonStyle(FolioButtonStyle(prominence: .tonalAccent))
            }
        }
        .padding(ClipFlowLayout.space24)
        .accessibilityElement(children: .contain)
    }

    private func snippetList(_ visibleRows: [SavedSnippet], palette: ClipFlowPalette) -> some View {
        ScrollViewReader { proxy in
            List {
                ForEach(visibleRows) { snippet in
                    SnippetRow(snippet: snippet, palette: palette,
                        canMoveUp: !searching && visibleRows.first?.id != snippet.id,
                        canMoveDown: !searching && visibleRows.last?.id != snippet.id,
                        isSelected: selectedID == snippet.id,
                        onSelect: { selectedID = snippet.id },
                        onEdit: { selectedID = snippet.id; editor = .editing(snippet) },
                        onMoveUp: { store.moveSnippet(id: snippet.id, by: -1) },
                        onMoveDown: { store.moveSnippet(id: snippet.id, by: 1) },
                        onDelete: { pendingDelete = snippet })
                        .id(snippet.id)
                        .snippetListRowChrome()
                }
                .onMove { offsets, destination in
                    guard !searching else { return }
                    store.moveSnippets(from: offsets, to: destination)
                }
            }
            .listStyle(.plain)
            .scrollContentBackgroundHiddenCompat()
            .background(SnippetListHighlightDisabler())
            .accessibilityLabel("常用片段列表")
            .onChangeBackward(of: selectedID) {
                if let selectedID, visibleRows.contains(where: { $0.id == selectedID }) {
                    proxy.scrollTo(selectedID)
                }
            }
        }
    }

    private func save(_ draft: SnippetEditorDraft) {
        if let existingID = draft.existingID {
            guard store.updateSnippet(id: existingID, title: draft.title, body: draft.body, category: draft.category) else { return }
            selectedID = existingID
        } else if let created = store.createSnippet(title: draft.title, body: draft.body, category: draft.category) {
            selectedID = created.id
        }
        if searching, !rows.contains(where: { $0.id == selectedID }) {
            selectedID = rows.first?.id
        }
    }

    private func deleteMessage(_ snippet: SavedSnippet) -> String {
        if snippet.localOnly {
            return "此片段只保存在这台 Mac 上。删除后不能恢复。"
        }
        return "“\(snippet.title)”会从本机删除。若已开启文稿同步，其他 Mac 上的同一片段也会删除。此操作不能撤销。"
    }

    private func handleKey(_ command: ListKeyCommand) -> Bool {
        switch command {
        case .moveUp, .moveDown:
            return moveSelection(by: command == .moveUp ? -1 : 1)
        case .activate:
            guard let snippet = rows.first(where: { $0.id == selectedID }) ?? rows.first else { return false }
            selectedID = snippet.id
            editor = .editing(snippet)
            return true
        case .reorder(let direction):
            guard !searching, let selectedID else { return false }
            store.moveSnippet(id: selectedID, by: direction)
            return true
        case .toggleDetails, .pasteIndex, .pastePlain, .showHistory, .showSnippets:
            return false
        }
    }

    private func moveSelection(by direction: Int) -> Bool {
        let ids = rows.map(\.id)
        guard !ids.isEmpty else { return false }
        let next: Int
        if let selectedID, let current = ids.firstIndex(of: selectedID) {
            next = min(max(current + direction, 0), ids.count - 1)
        } else {
            next = direction < 0 ? ids.count - 1 : 0
        }
        selectedID = ids[next]
        return true
    }
}

private struct SnippetRow: View {
    let snippet: SavedSnippet
    let palette: ClipFlowPalette
    let canMoveUp: Bool
    let canMoveDown: Bool
    let isSelected: Bool
    let onSelect: () -> Void
    let onEdit: () -> Void
    let onMoveUp: () -> Void
    let onMoveDown: () -> Void
    let onDelete: () -> Void
    @ViewState private var copied = false
    @ViewState private var feedback: Task<Void, Never>?
    @ViewState private var hovering = false
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var preview: String? {
        guard !snippet.localOnly else { return "编辑时查看正文" }
        let text = snippet.body.prefix(1200)
        let first = text.prefix(while: { !$0.isNewline })
        guard first.trimmingCharacters(in: .whitespaces) == snippet.title else { return String(text) }
        let rest = text[first.endIndex...].drop(while: \.isNewline)
        return rest.isEmpty ? nil : String(rest)
    }

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(snippet.localOnly ? "私密片段" : snippet.title)
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                    if !snippet.localOnly, let category = snippet.category, category != snippet.title {
                        Text(category)
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(FolioTheme.sageAccent(for: colorScheme))
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(FolioTheme.sageAccent(for: colorScheme).opacity(0.08), in: RoundedRectangle(cornerRadius: 5))
                            .lineLimit(1)
                            .frame(maxWidth: 112, alignment: .leading)
                    }
                    if snippet.localOnly {
                        Label("仅本机", systemImage: "lock.fill")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(ClipCategory.protected.labelColor(for: colorScheme))
                    }
                }
                if let preview {
                    Text(preview)
                        .font(.system(size: ClipFlowType.body, design: !snippet.localOnly && snippet.category == "代码" ? .monospaced : .default))
                        .foregroundStyle(ClipFlowPalette.secondaryText(for: colorScheme))
                        .lineSpacing(2)
                        .lineLimit(2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .onTapGesture(perform: onEdit)
            .help("编辑片段（回车）")
            .accessibilityAddTraits(.isButton)
            .accessibilityHint("编辑片段")

            actions
        }
        .padding(.leading, 22)
        .padding(.trailing, 12)
        .padding(.vertical, 12)
        .background {
            let shape = RoundedRectangle(cornerRadius: ClipFlowLayout.rowRadius, style: .continuous)
            shape.fill(FolioTheme.paperWash(FolioTheme.sageAccent(for: colorScheme)))
                .opacity(isSelected ? 1 : (hovering ? 0.65 : 0))
                .animation(reduceMotion ? nil : ClipFlowMotion.paperHover, value: hovering)
                .allowsHitTesting(false)
        }
        .background(CardSelectionChrome(isSelected: isSelected, tint: ClipCategory.all.tint, palette: palette)
            .shadow(color: .black.opacity(hovering ? 0.10 : 0), radius: 3, y: 2)
            .animation(reduceMotion ? nil : ClipFlowMotion.paperHover, value: hovering)
            .animation(reduceMotion ? nil : ClipFlowMotion.rowSelection, value: isSelected))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(snippet.localOnly ? "私密片段，仅本机" : SnippetLibrary.accessibilityLabel(for: snippet))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityAction(named: "编辑", onEdit)
        .accessibilityAction(named: "粘贴", paste)
        .accessibilityAction(named: "上移") { if canMoveUp { onMoveUp() } }
        .accessibilityAction(named: "下移") { if canMoveDown { onMoveDown() } }
        .accessibilityAction(named: "删除", onDelete)
        .contextMenu { menuItems }
    }

    private var actions: some View {
        let showsPaste = isSelected || hovering
        return HStack(spacing: 4) {
            Button("粘贴", action: paste)
                .buttonStyle(FolioButtonStyle(prominence: .tonalAccent, height: 26, horizontalPadding: 10))
                .opacity(showsPaste ? 1 : 0)
                .offset(y: showsPaste || reduceMotion ? 0 : 2)
                .animation(reduceMotion ? nil : ClipFlowMotion.paperHover, value: showsPaste)
                .disabled(!showsPaste)
                .allowsHitTesting(showsPaste)
                .accessibilityHidden(!showsPaste)
                .help("粘贴片段")
            PaperTool(symbol: copied ? "checkmark" : "doc.on.doc",
                      title: copied ? "片段已复制" : "复制片段", emphasized: copied) {
                guard ClipFlowRuntime.shared.copySnippet(snippet) else { return }
                onSelect()
                feedback?.cancel()
                copied = true
                feedback = Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 1_100_000_000)
                    if !Task.isCancelled { copied = false }
                }
            }
            .onDisappear { feedback?.cancel(); copied = false }
            Menu { menuItems } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(ClipFlowPalette.secondaryText(for: colorScheme))
                    .frame(width: 30, height: 30)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .frame(width: 30, height: 30)
            .help("更多操作")
            .accessibilityLabel(snippet.localOnly ? "私密片段的操作" : "\(snippet.title)的操作")
        }
        .fixedSize()
    }

    @ViewBuilder private var menuItems: some View {
        Button("粘贴片段", action: paste)
        Button("编辑", action: onEdit)
        if canMoveUp { Button("上移", action: onMoveUp) }
        if canMoveDown { Button("下移", action: onMoveDown) }
        Divider()
        Button("删除", role: .destructive, action: onDelete)
    }

    private func paste() {
        onSelect()
        ClipFlowRuntime.shared.pasteSnippet(snippet)
    }
}

struct SnippetEditorSheet: View {
    @State var draft: SnippetEditorDraft
    let palette: ClipFlowPalette
    let localOnly: Bool
    let onCancel: () -> Void
    let onSave: (SnippetEditorDraft) -> Void
    @Environment(\.colorScheme) private var colorScheme

    private var canSave: Bool { SnippetLibrary.hasBody(draft.body) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(draft.existingID == nil ? "新建片段" : "编辑片段")
                    .font(.system(size: 16, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                if localOnly {
                    Label("仅本机明文保存", systemImage: "desktopcomputer")
                        .font(.system(size: ClipFlowType.meta, weight: .medium))
                        .foregroundStyle(ClipCategory.protected.labelColor(for: colorScheme))
                }
            }
            HStack(spacing: 12) {
                field("标题", prompt: "留空使用正文第一行", text: $draft.title)
                    .accessibilityLabel("片段标题")
                field("分类", prompt: "可选，如地址", text: $draft.category)
                    .frame(width: 140)
                    .accessibilityLabel("片段分类")
            }
            HStack {
                Text("正文").font(.system(size: ClipFlowType.body, weight: .medium))
                Spacer()
                Text(canSave ? "\(draft.body.count) 字" : SnippetLibrary.emptyBodyStatus)
                    .font(.system(size: ClipFlowType.meta)).monospacedDigit()
            }
            .foregroundStyle(ClipFlowPalette.secondaryText(for: colorScheme))
            TextEditor(text: $draft.body)
                .font(.system(size: 13))
                .frame(minHeight: 160)
                .scrollContentBackgroundHiddenCompat()
                .padding(8)
                .background(colorScheme == .dark ? palette.inputFill : Color.white,
                    in: RoundedRectangle(cornerRadius: ClipFlowLayout.rowRadius, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: ClipFlowLayout.rowRadius, style: .continuous)
                    .strokeBorder(palette.border, lineWidth: 1))
                .accessibilityLabel("片段正文")
            HStack {
                Button("取消", action: onCancel)
                    .buttonStyle(FolioButtonStyle(prominence: .secondary, height: 30))
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button("保存片段") { onSave(draft) }
                    .buttonStyle(FolioButtonStyle(prominence: .primary, height: 30))
                    .disabled(!canSave)
                    .opacity(canSave ? 1 : 0.5)
                    .keyboardShortcut(.defaultAction)
                    .accessibilityLabel("保存片段")
            }
        }
        .padding(20)
        .frame(width: 440)
        .background(FolioTheme.folioPage(for: colorScheme))
    }

    private func field(_ title: String, prompt: String, text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(ClipFlowPalette.secondaryText(for: colorScheme))
            TextField(prompt, text: text)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .padding(.horizontal, 10)
                .frame(height: ClipFlowLayout.controlHeight)
                .background(colorScheme == .dark ? palette.inputFill : Color.white,
                    in: RoundedRectangle(cornerRadius: ClipFlowLayout.controlRadius, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: ClipFlowLayout.controlRadius, style: .continuous)
                    .strokeBorder(palette.border, lineWidth: 1))
        }
    }
}

private extension View {
    @ViewBuilder func snippetListRowChrome() -> some View {
        if #available(macOS 13, *) {
            self.listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
        } else {
            self.listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
                .listRowBackground(Color.clear)
        }
    }
}

/// The plain list's full-row highlight is not the history card. Turn that highlight off.
private struct SnippetListHighlightDisabler: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { Disabler() }
    func updateNSView(_ nsView: NSView, context: Context) { (nsView as? Disabler)?.clearSelectionHighlight() }

    final class Disabler: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            clearSelectionHighlight()
        }
        override func layout() {
            super.layout()
            clearSelectionHighlight()
        }
        func clearSelectionHighlight() {
            var cursor: NSView? = self
            while let view = cursor {
                if let table = view as? NSTableView {
                    table.selectionHighlightStyle = .none
                    table.focusRingType = .none
                    return
                }
                cursor = view.superview
            }
        }
    }
}
