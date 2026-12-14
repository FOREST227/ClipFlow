import AppKit
import SwiftUI

private enum MarkdownDisplay: String, CaseIterable, Hashable {
    case source
    case preview

    var title: String {
        switch self {
        case .source: "源码"
        case .preview: "预览"
        }
    }

    var accessibilityIdentifier: String {
        switch self {
        case .source: "markdown-source"
        case .preview: "markdown-preview"
        }
    }
}

struct LibraryInspectorOverlay: View {
    let item: ClipboardItem
    @ObservedObject var store: ClipFlowStore
    let palette: ClipFlowPalette
    let maxHeight: CGFloat
    var contentWidth: CGFloat = 438
    var compactShadow = false
    var useBinderExtractMotion = false
    var onPasteAction: (() -> Void)? = nil
    var onPastePlainAction: (() -> Void)? = nil
    var onOpenProtected: (() -> Void)? = nil
    var sourceRectInWindow: CGRect? = nil
    var motion: InspectorMotionProgress? = nil
    @ViewState private var destinationRectInWindow: CGRect = .zero
    let onClose: () -> Void
    private var motionPreferences = InspectorMotionPreferences()
    private var reduceMotion: Bool { motionPreferences.reduceMotion }
    private var reduceTransparency: Bool { motionPreferences.reduceTransparency }
    @Environment(\.colorScheme) private var textColorScheme
    @ViewState private var showsMarkdownPreview = false
    @ViewState private var codeLanguage = "自动识别"
    private var showsSpreadsheetText: Bool {
        SpreadsheetClipboard.hasTabularData(item) || item.labels.contains("表格")
    }
    private var concealed: Bool { item.isSensitive && !store.isRevealed(item) }
    @ViewState private var showsInfo = false
    @ViewState private var copyFeedback: String?
    @ViewState private var measuredFooterHeight: CGFloat = 0
    @ViewState private var deleteTarget: ClipboardItem?

    private var unifiedWellColor: Color {
        textColorScheme == .dark
            ? Color(red: 0.110, green: 0.122, blue: 0.153)
            : Color(red: 0.965, green: 0.957, blue: 0.933)
    }

    private var unifiedWellNSColor: NSColor {
        textColorScheme == .dark
            ? NSColor(srgbRed: 0.110, green: 0.122, blue: 0.153, alpha: 1)
            : NSColor(srgbRed: 0.965, green: 0.957, blue: 0.933, alpha: 1)
    }

    // Explicit API: Swift 6.2 gives the synthesized memberwise initializer
    // private access because of the stored DynamicProperty preferences.
    init(item: ClipboardItem, store: ClipFlowStore, palette: ClipFlowPalette,
         maxHeight: CGFloat, contentWidth: CGFloat = 438, compactShadow: Bool = false,
         useBinderExtractMotion: Bool = false,
         onPasteAction: (() -> Void)? = nil, onPastePlainAction: (() -> Void)? = nil,
         onOpenProtected: (() -> Void)? = nil,
         sourceRectInWindow: CGRect? = nil,
         motion: InspectorMotionProgress? = nil,
         preferMarkdownPreview: Bool = false, onClose: @escaping () -> Void) {
        self.item = item
        _store = ObservedObject(wrappedValue: store)
        self.palette = palette
        self.maxHeight = maxHeight
        self.contentWidth = contentWidth
        self.compactShadow = compactShadow
        self.useBinderExtractMotion = useBinderExtractMotion
        self.onPasteAction = onPasteAction
        self.onPastePlainAction = onPastePlainAction
        self.onOpenProtected = onOpenProtected
        self.sourceRectInWindow = sourceRectInWindow
        self.motion = motion
        _showsMarkdownPreview = State(initialValue: preferMarkdownPreview)
        self.onClose = onClose
    }

    private var inset: CGFloat { contentWidth < 360 ? 12 : 16 }
    private var previewWidth: CGFloat { max(1, contentWidth - 2 * inset) }
    private let previewGap: CGFloat = 8
    private var drawerFooterHeight: CGFloat {
        if measuredFooterHeight > 1 { return measuredFooterHeight }
        return item.isSensitive ? 96 : 60
    }

    /// A short sheet stays about as tall as its rows. A long sheet stops at the pane and scrolls.
    private func naturalPreviewHeight(text: String, grid: SpreadsheetPreviewGrid?, usesRenderer: Bool) -> CGFloat {
        if concealed { return 174 }
        if item.isImage {
            guard let width = item.imageWidth, let height = item.imageHeight,
                  width > 0, height > 0, width.isFinite, height.isFinite else { return maxHeight }
            // The image canvas has an 8-point margin on every edge at its initial zoom.
            return max(164, ceil((previewWidth - 16) * CGFloat(height / width)) + 16)
        }
        if let grid {
            let caption: CGFloat = grid.overflowCaption == nil ? 0 : 26
            return max(96, CGFloat(grid.rows.count) * 34 + 20 + caption)
        }
        if usesRenderer { return maxHeight }
        let font = NSFont.systemFont(ofSize: 13)
        let bounds = (text as NSString).boundingRect(
            with: CGSize(width: max(160, previewWidth - 28), height: maxHeight),
            options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: font])
        let lines = max(1, ceil(bounds.height / (font.ascender - font.descender + font.leading)))
        return max(72, ceil(bounds.height) + 28 + (lines - 1) * 4)
    }

    var body: some View {
        // Build rich content and measure text once per content/state change, not per animation tick.
        let displayText = item.isImage || concealed ? "" : store.displayFullText(for: item)
        let table = concealed ? nil : SpreadsheetPreview.grid(for: item)
        let grid: SpreadsheetPreviewGrid? = table.flatMap { $0.rows.count > 1 || $0.columnCount > 1 ? $0 : nil }
        let markdown = grid == nil && !displayText.isEmpty && DetailTextFormat.isMarkdown(displayText)
        let usesRenderer = grid == nil && !concealed && (item.kind == .code || markdown)
        let secondRow = markdown && contentWidth < 500
        let headerHeight: CGFloat = secondRow ? 98 : 62
        let footerHeight = drawerFooterHeight
        let reserved = headerHeight + footerHeight + previewGap
        let desired = naturalPreviewHeight(text: displayText, grid: grid, usesRenderer: usesRenderer)
        let height = min(maxHeight, desired + reserved)
        let bodyHeight = max(1, height - reserved)
        let header = drawerHeader(table: table, usesRenderer: usesRenderer, markdown: markdown, secondRow: secondRow)
        let preview = drawerPreview(text: displayText, grid: grid, usesRenderer: usesRenderer, markdown: markdown, height: bodyHeight)
        let footer = drawerFooter
        return InspectorMotionSurface(motion: motion ?? .settled, reduceMotion: reduceMotion,
            reduceTransparency: reduceTransparency) { frame in
            let destination = CGRect(x: destinationRectInWindow.minX, y: destinationRectInWindow.minY,
                width: contentWidth, height: height)
            // Lay the shell out at its final size. Motion is a scale and offset, not a layout pass.
            let drawer = InspectorDrawerLayout.resolve(progress: 1,
                sourceRectInWindow: sourceRectInWindow, destinationRectInWindow: destination,
                footerHeight: footerHeight, reduceMotion: true)
            let p = min(1, max(0, frame.progress))
            let easeOut = 1 - pow(1 - p, 3)
            let returning = motion?.fanReturn
            let landing = returning?.frame(at: p, reduced: reduceMotion)
            let transform: InspectorShellTransform
            if let returning, let landing {
                transform = returning.transform(for: landing, destination: destination, reduced: reduceMotion)
            } else if useBinderExtractMotion {
                transform = InspectorShellTransform(
                    scaleX: reduceMotion ? 1 : (0.945 + 0.055 * easeOut),
                    scaleY: reduceMotion ? 1 : (0.945 + 0.055 * easeOut),
                    offset: CGSize(width: 0, height: reduceMotion ? 0 : 48 * (1 - easeOut))
                )
            } else {
                transform = InspectorShellTransform.resolve(progress: p,
                    sourceRectInWindow: sourceRectInWindow, destinationRectInWindow: destination,
                    reduceMotion: reduceMotion)
            }
            let coverRect = CGRect(x: drawer.shellRect.minX, y: drawer.coverTop,
                width: drawer.shellRect.width, height: drawer.coverHeight)
            let coverOpacity = landing?.paper ?? (useBinderExtractMotion
                ? (reduceMotion ? p : min(1, p * 3.0))
                : (reduceMotion ? frame.progress : min(1, frame.progress / 0.10)))
            let headerOpacity = landing?.header ?? (useBinderExtractMotion ? coverOpacity : frame.chromeOpacity)
            let bodyOpacity = landing?.content ?? (useBinderExtractMotion ? coverOpacity : frame.contentOpacity)
            let inkScaleY = landing?.inkScaleY(for: transform) ?? 1
            // Use the same normalized depth on both sides of an interrupted return.
            let light = reduceMotion ? CGFloat(1) : (landing?.depth ?? FanInspectorReturn.openingDepth(p))
            let lipTravel = reduceMotion ? CGFloat(0) : 6 * (1 - light)
            let bodyOffsetY = useBinderExtractMotion ? 0 : frame.contentOffsetY

            return ZStack(alignment: .topLeading) {
                DetailGlassBackground(cornerRadius: ClipFlowLayout.overlayRadius, compactShadow: compactShadow, elevation: light)
                    .overlay(
                        RoundedRectangle(cornerRadius: ClipFlowLayout.overlayRadius, style: .continuous)
                            .fill(FolioTheme.deckCardFill(depth: 0, for: textColorScheme))
                            .overlay(RoundedRectangle(cornerRadius: ClipFlowLayout.overlayRadius, style: .continuous)
                                .fill(FolioTheme.paperWash(item.kind.tint)))
                            .allowsHitTesting(false)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: ClipFlowLayout.overlayRadius, style: .continuous)
                            .strokeBorder(FolioTheme.sageAccent(for: textColorScheme).opacity(0.30), lineWidth: 0.9)
                    )
                    .frame(width: drawer.shellRect.width, height: drawer.shellRect.height)
                    .position(x: drawer.shellRect.midX, y: drawer.shellRect.midY)
                    .opacity(coverOpacity)

                ZStack(alignment: .topLeading) {
                    header
                        .padding(.horizontal, inset)
                        .frame(width: contentWidth, height: headerHeight, alignment: .leading)
                        .scaleEffect(x: 1, y: inkScaleY)
                        .opacity(headerOpacity)
                    preview
                        .frame(width: previewWidth, height: bodyHeight, alignment: .topLeading)
                        .scaleEffect(x: 1, y: inkScaleY)
                        .background(InspectorFrameReader(name: "ClipFlowInspector.preview"))
                        .opacity(bodyOpacity)
                        .offset(x: inset, y: headerHeight + bodyOffsetY)
                }
                .frame(width: contentWidth, height: height, alignment: .topLeading)
                .mask(Path(roundedRect: drawer.shellRect, cornerRadius: ClipFlowLayout.overlayRadius))

                ZStack(alignment: .topLeading) {
                    let lip = InspectorDrawerCoverShape(lipDepth: drawer.lipDepth).path(in: coverRect)
                    lip.fill(ClipFlowPalette.inspectorCover(for: textColorScheme))
                    lip.fill(LinearGradient(colors: [.white.opacity(textColorScheme == .dark ? 0.045 : 0.34), .clear],
                                            startPoint: .top, endPoint: .bottom))
                    lip.stroke(FolioTheme.strongHairline(for: textColorScheme).opacity(0.52), lineWidth: 0.85)
                    footer
                        .scaleEffect(x: 1, y: inkScaleY)
                        .opacity(bodyOpacity)
                        .allowsHitTesting(frame.contentOpacity > 0.8)
                        .accessibilityHidden(frame.contentOpacity <= 0.8)
                        .offset(x: drawer.shellRect.minX + inset, y: drawer.coverTop + 16)
                }
                .frame(width: contentWidth, height: height, alignment: .topLeading)
                // Flatten text into the cover before masking. Without this, button titles
                // stay in a second layer and the live window shows empty pills.
                .compositingGroup()
                .mask(InspectorDrawerCoverShape(lipDepth: drawer.lipDepth).path(in: coverRect))
                .offset(y: lipTravel)
                .opacity(coverOpacity)
            }
            .scaleEffect(x: transform.scaleX, y: transform.scaleY, anchor: .center)
            .offset(x: transform.offset.width, y: transform.offset.height)
        }
        .frame(width: contentWidth, height: height, alignment: .topLeading)
        .opacity(useBinderExtractMotion || sourceRectInWindow == nil || destinationRectInWindow.width > 0 ? 1 : 0)
        .background(InspectorFrameReader { rect in
            // Ignore transforms that only move the visual shell; the layout frame is the destination.
            if destinationRectInWindow != rect { destinationRectInWindow = rect }
        })
        .onPreferenceChange(InspectorFooterHeightKey.self) { next in
            let rounded = ceil(next)
            if rounded > 1, abs(rounded - measuredFooterHeight) > 0.5 {
                measuredFooterHeight = rounded
            }
        }
        .onChangeBackward(of: item.id) {
            showsInfo = false
            copyFeedback = nil
            showsMarkdownPreview = false
            codeLanguage = "自动识别"
            deleteTarget = nil
        }
        .confirmationDialog("删除这条剪贴卡片？", isPresented: Binding(
            get: { deleteTarget != nil },
            set: { if !$0 { deleteTarget = nil } }
        ), titleVisibility: .visible, presenting: deleteTarget) { target in
            Button("删除卡片", role: .destructive) {
                guard item.id == target.id, store.item(withID: target.id) != nil else { return }
                store.delete(target.id)
                onClose()
            }
            Button("取消", role: .cancel) {}
        } message: { target in
            Text(target.isSensitive ? "将删除此条受保护记录。此操作不能撤销。" : "「\(target.title)」将被永久移除，此操作不能撤销。")
        }
    }

    private func drawerHeader(table: SpreadsheetPreviewGrid?, usesRenderer: Bool, markdown: Bool, secondRow: Bool) -> some View {
        let title = markdown && item.title == item.kind.label ? "Markdown" : heading(isTable: table != nil)
        let metadata = headerMetadata(title: title, table: table)
        return VStack(spacing: 8) {
            HStack(spacing: 8) {
                AppIconBadgeView(item: item, size: 28)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 5) {
                        Text(title)
                            .font(.system(size: ClipFlowType.sectionTitle, weight: .semibold))
                            .lineLimit(1).help(title)
                        if item.pinned {
                            Image(systemName: "pin.fill")
                                .font(.system(size: ClipFlowType.mono))
                                .foregroundStyle(ClipCategory.pinned.labelColor(for: textColorScheme))
                                .accessibilityLabel("已置顶")
                        }
                    }
                    Text(metadata)
                        .font(.system(size: ClipFlowType.meta))
                        .foregroundStyle(ClipFlowPalette.secondaryText(for: textColorScheme))
                        .lineLimit(1).help(metadata)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if usesRenderer && !secondRow {
                    formatControls(markdown: markdown)
                }
                Button(action: onClose) {
                    HStack(spacing: 5) {
                        Image(systemName: "xmark").font(.system(size: 11, weight: .semibold))
                        if contentWidth >= 320 { Text("Esc") }
                    }
                }
                .buttonStyle(FolioButtonStyle(prominence: .secondary, height: 30, horizontalPadding: 9))
                .fixedSize()
                .background(InspectorFrameReader(name: "ClipFlowInspector.close"))
                .help("关闭详情，返回卡片 (Esc)")
                .accessibilityLabel("关闭详情")
            }
            if secondRow {
                HStack(spacing: 8) { formatControls(markdown: true, expanded: true) }
            }
        }
    }

    @ViewBuilder private func formatControls(markdown: Bool, expanded: Bool = false) -> some View {
        if markdown {
            ClipFlowPillPicker(
                options: MarkdownDisplay.allCases,
                selection: Binding(
                    get: { showsMarkdownPreview ? MarkdownDisplay.preview : .source },
                    set: { showsMarkdownPreview = $0 == .preview }
                ),
                accessibilityTitle: "显示方式",
                width: contentWidth < 320 ? 112 : 128,
                height: 28,
                title: \.title,
                optionAccessibilityLabel: \.title,
                accessibilityIdentifier: \.accessibilityIdentifier
            )
        }
        if expanded { Spacer(minLength: 0) }
        if !markdown || !showsMarkdownPreview {
            Picker("代码语言", selection: $codeLanguage) {
                ForEach(DetailTextFormat.languages, id: \.self) { Text($0).tag($0) }
            }
            .labelsHidden()
            .controlSize(.small)
            .frame(width: 108)
            .help("选择代码高亮语言")
        }
    }

    @ViewBuilder private func drawerPreview(text: String, grid: SpreadsheetPreviewGrid?, usesRenderer: Bool,
                                            markdown: Bool, height: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: ClipFlowLayout.rowRadius, style: .continuous)
        Group {
            if concealed {
                SoftEdgeScrollView(showsEdgeEffects: false) {
                    ProtectedPaperFace(item: item, store: store, isQuickPaste: onOpenProtected != nil, compact: height < 156)
                        .frame(minHeight: height)
                }
            } else if item.isImage {
                if let url = store.imageURL(for: item) {
                    ZoomableDetailImage(
                        url: url,
                        fillsHeight: false,
                        placeholder: store.cachedImagePreview(for: item),
                        canvasBackground: unifiedWellNSColor
                    )
                } else {
                    ClipThumbnailView(store: store, item: item, height: height,
                        cornerRadius: ClipFlowLayout.rowRadius,
                        showsDimensionLabel: false, contentMode: .fit, insetPreview: true)
                }
            } else if let grid {
                SpreadsheetGridView(grid: grid, style: .detail)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            } else if usesRenderer {
                codePreview(text: text, markdown: markdown)
            } else {
                SoftEdgeScrollView(showsEdgeEffects: false) {
                    Text(text)
                        .foregroundStyle(FolioTheme.paperInk)
                        .font(.system(size: 13, weight: .regular, design: showsSpreadsheetText ? .monospaced : .default))
                        .lineSpacing(4)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(14)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(item.isImage || grid != nil ? unifiedWellColor : FolioTheme.paperWell(code: item.kind == .code, scheme: textColorScheme))
        .clipShape(shape)
        .overlay(shape.strokeBorder(FolioTheme.hairline(for: textColorScheme), lineWidth: 1))
    }

    private func codePreview(text: String, markdown: Bool) -> some View {
        let preRendered = DetailTextPrewarmer.shared.cached(for: item, text: text, language: codeLanguage)
        let preview = markdown && showsMarkdownPreview
        return ZStack(alignment: .topLeading) {
            // Instant 0ms pre-rendered native underlay eliminates any WebView boot flash
            if let preRendered, preview, let blocks = preRendered.markdownBlocks, !blocks.isEmpty {
                NativeMarkdownDocumentView(blocks: blocks, dark: textColorScheme == .dark)
                    .padding(14)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            } else if let preRendered {
                Text(textColorScheme == .dark ? preRendered.dark : preRendered.light)
                    .font(.system(size: 12, weight: .regular, design: .monospaced))
                    .lineSpacing(4)
                    .padding(14)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
            DetailTextRenderer(text: text, markdown: preview,
                language: markdown && item.kind != .code && codeLanguage == "自动识别" ? "markdown" : codeLanguage,
                dark: textColorScheme == .dark)
        }
    }

    private var offersExcelInsert: Bool {
        ExcelInsertOffer.shouldOffer(item: item, bundleIDs: ExcelInsertContext.currentBundleIDs())
    }

    private var actionSet: InspectorActionSet {
        InspectorCommands.actions(
            pinned: item.pinned,
            canSaveSnippet: SnippetLibrary.canSave(item),
            showsReveal: item.privacy != .standard || item.needsExplicitReveal,
            revealed: store.isRevealed(item),
            hasRichText: PlainTextPaste.hasRichText(item),
            hasOriginalTypes: SpreadsheetClipboard.hasOriginalTypes(item),
            offersExcelInsert: offersExcelInsert
        )
    }

    private var drawerFooter: some View {
        VStack(alignment: .leading, spacing: 8) {
            if showsInfo {
                drawerInfo
                    .transition(reduceMotion ? .identity : .opacity.combined(with: .offset(y: 6)))
            }
            if let copyFeedback {
                Text(copyFeedback)
                    .font(.system(size: ClipFlowType.meta))
                    .foregroundStyle(ClipFlowPalette.secondaryText(for: textColorScheme))
                    .lineLimit(1).help(copyFeedback)
            }
            if item.isSensitive {
                HStack(spacing: 6) {
                    Label(item.autoExpire ? "仅存本机 · 自动过期" : "受保护 · 仅存本机", systemImage: "lock.shield")
                        .font(.system(size: ClipFlowType.meta, weight: .medium))
                        .foregroundStyle(ClipCategory.protected.labelColor(for: textColorScheme))
                    if item.autoExpire && item.expiresAt != nil { ExpiryCountdownRing(item: item, compact: true) }
                    Spacer(minLength: 0)
                    infoButton
                }
                drawerActions
            } else {
                HStack(spacing: 8) {
                    drawerActions
                    infoButton
                }
            }
        }
        .frame(width: previewWidth, alignment: .leading)
        .padding(.bottom, 12)
        .background(GeometryReader { proxy in
            Color.clear.preference(key: InspectorFooterHeightKey.self, value: proxy.size.height + 16)
        })
    }

    private var infoButton: some View {
        Button {
            withAnimation(reduceMotion ? nil : ClipFlowMotion.selection) { showsInfo.toggle() }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "info.circle").font(.system(size: 13, weight: .medium))
                if contentWidth >= 320 {
                    Text("更多信息").font(.system(size: ClipFlowType.meta, weight: .medium))
                    Image(systemName: "chevron.down")
                        .font(.system(size: ClipFlowType.mono, weight: .semibold))
                        .rotationEffect(.degrees(showsInfo ? 180 : 0))
                }
            }
            .foregroundStyle(showsInfo ? FolioTheme.sageAccent(for: textColorScheme)
                             : ClipFlowPalette.secondaryText(for: textColorScheme))
            .frame(minWidth: 30, minHeight: 28)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).fixedSize()
        .background(InspectorFrameReader(name: "ClipFlowInspector.info"))
        .help(showsInfo ? "收起更多信息" : "查看隐私、存储和保留策略")
        .accessibilityLabel(showsInfo ? "收起更多信息" : "展开更多信息")
    }

    private var drawerActions: some View {
        let set = actionSet
        return InspectorActionFlow(commands: set.commands, iconClusterCount: set.iconClusterCount) { command in
            commandButton(command, action: command.id == .more ? { showOverflowMenu() } : nil)
                .background(InspectorFrameReader(name: InspectorAnchor.action(command.id)))
        }
        .background(InspectorFrameReader(name: InspectorAnchor.actions))
    }

    private func commandButton(_ command: InspectorCommand, action: (() -> Void)? = nil) -> some View {
        let locked = item.needsExplicitReveal
        let transfer = command.id == .copy || command.id == .paste
        var face = command
        if locked {
            face.isPrimary = command.id == .reveal
            if transfer { face.title = "" }
            if command.id == .reveal {
                let legacy = store.isLegacyLocked(item)
                if onOpenProtected != nil {
                    face.title = "在活页夹中查看"
                    face.symbol = "rectangle.stack"
                    face.help = "打开活页夹，保持内容隐藏"
                } else {
                    face.title = legacy ? "导入旧记录" : "显示内容"
                    face.symbol = legacy ? "lock.open" : "eye"
                    face.help = legacy ? "只导入这条记录，系统可能单独询问授权" : "显示这条记录"
                }
                face.accessibilityLabel = face.title
            }
        }
        return InspectorCommandButton(
            command: face,
            fill: face.isPrimary ? FolioTheme.primaryAccent(for: textColorScheme) : palette.rowFill,
            foreground: face.isPrimary ? .white : Color.primary,
            border: face.isPrimary ? .clear : FolioTheme.hairline(for: textColorScheme),
            action: {
                if let action { action() } else { perform(command) }
            }
        )
        .disabled((locked && transfer) || (command.id == .reveal && store.unlockingItemID != nil))
    }

    private func showOverflowMenu() {
        let entries = InspectorCommands.overflowMenu(
            pinned: item.pinned,
            canSaveSnippet: SnippetLibrary.canSave(item),
            hasRichText: PlainTextPaste.hasRichText(item),
            canOpenURL: item.primaryURL != nil,
            canRevealInFinder: InspectorCommands.canRevealInFinder(item),
            hasOriginalTypes: SpreadsheetClipboard.hasOriginalTypes(item),
            offersExcelInsert: offersExcelInsert
        )
        InspectorOverflowMenu.present(entries: entries) { action in
            performOverflow(action)
        }
    }

    private func performOverflow(_ action: InspectorOverflowAction) {
        switch action.id {
        case .copyPlain:
            perform(.init(id: .copyPlain, title: action.title, symbol: action.symbol, accessibilityLabel: action.title))
        case .pastePlain:
            perform(.init(id: .pastePlain, title: action.title, symbol: action.symbol, accessibilityLabel: action.title))
        case .pin:
            store.togglePin(item.id)
        case .saveSnippet:
            store.requestSaveSnippet(fromItemID: item.id)
        case .openURL:
            if let url = item.primaryURL { NSWorkspace.shared.open(url) }
        case .revealInFinder:
            if let url = InspectorCommands.finderURL(for: item) {
                NSWorkspace.shared.activateFileViewerSelecting([url])
            }
        case .copyOriginal:
            perform(.init(id: .copyOriginal, title: action.title, symbol: action.symbol, accessibilityLabel: action.title))
        case .insertDown:
            perform(.init(id: .insertDown, title: action.title, symbol: action.symbol, accessibilityLabel: action.title))
        case .insertRight:
            perform(.init(id: .insertRight, title: action.title, symbol: action.symbol, accessibilityLabel: action.title))
        case .delete:
            deleteTarget = item
        }
    }

    private func perform(_ command: InspectorCommand) {
        switch command.id {
        case .copy:
            let copied = ClipFlowRuntime.shared.copyToClipboard(item)
            copyFeedback = copied ? "已复制到剪贴板" : store.lastCaptureStatus
        case .paste:
            if let onPasteAction { onPasteAction() }
            else { ClipFlowRuntime.shared.paste(item); onClose() }
        case .pin:
            store.togglePin(item.id)
        case .saveSnippet:
            store.requestSaveSnippet(fromItemID: item.id)
        case .reveal:
            if item.needsExplicitReveal, let onOpenProtected { onOpenProtected(); return }
            if store.isLegacyLocked(item) { store.requestReveal(item, importLegacy: true) }
            else { store.toggleReveal(item.id) }
        case .copyOriginal:
            let copied = ClipFlowRuntime.shared.copyOriginalToClipboard(item)
            copyFeedback = copied ? "已放回剪贴板，未粘贴" : store.lastCaptureStatus
        case .insertDown:
            ClipFlowRuntime.shared.insertIntoExcel(item, shift: .down)
            onClose()
        case .insertRight:
            ClipFlowRuntime.shared.insertIntoExcel(item, shift: .right)
            onClose()
        case .copyPlain:
            let copied = ClipFlowRuntime.shared.copyPlainText(item)
            copyFeedback = copied ? "已复制纯文本到剪贴板" : store.lastCaptureStatus
        case .pastePlain:
            if let onPastePlainAction { onPastePlainAction() }
            else { ClipFlowRuntime.shared.pastePlainText(item); onClose() }
        case .more:
            break
        }
    }

    private var drawerInfo: some View {
        let info = PaperRecordInfo(item: item, transient: store.transientPrivateIDs.contains(item.id))
        return VStack(spacing: 6) {
            infoRow("隐私级别", value: item.privacy.label)
            infoRow("存储方式", value: info.storage)
            infoRow("保留策略", value: info.retention)
        }
        .font(.system(size: ClipFlowType.meta, weight: .medium))
        .padding(.horizontal, 10).padding(.vertical, 8)
        .background(FolioTheme.recessedWell(for: textColorScheme), in: RoundedRectangle(cornerRadius: 9))
    }

    private func heading(isTable: Bool) -> String {
        if concealed { return "受保护的敏感内容" }
        if isTable && item.title == item.kind.label { return SpreadsheetPreview.tableLabel }
        if item.kind == .code, item.title == item.kind.label, codeLanguage == "自动识别",
           let language = item.labels.first(where: { $0 != item.sourceApp && DetailTextFormat.languages.contains($0.lowercased()) }) {
            return "\(language) 代码"
        }
        return item.title
    }

    private func headerMetadata(title: String, table: SpreadsheetPreviewGrid?) -> String {
        var labels = [item.sourceApp, item.timeLabel]
        guard !concealed else { return labels.joined(separator: " · ") }
        if let table {
            labels.append("\(table.rows.count + table.omittedRowCount) 行 × \(table.columnCount + table.omittedColumnCount) 列")
            return labels.joined(separator: " · ")
        }
        if let dim = item.imageDimensionText, !title.contains(dim) {
            labels.append(dim)
        }
        let type = item.kind.label
        if title != "Markdown" && !title.contains(type) && !labels.contains(type) { labels.append(type) }
        for label in item.labels where !label.isEmpty && !title.contains(label) && !labels.contains(label)
            && (title != "Markdown" || (label != "文本" && label != "长文本")) {
            labels.append(label)
        }
        return labels.joined(separator: " · ")
    }

    private func infoRow(_ title: String, value: String) -> some View {
        HStack { Text(title).foregroundStyle(ClipFlowPalette.secondaryText(for: textColorScheme)); Spacer(); Text(value) }
    }
}

private struct InspectorFooterHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

