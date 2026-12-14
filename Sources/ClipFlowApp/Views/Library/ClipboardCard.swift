import AppKit
import SwiftUI

struct ClipThumbnailView: View {
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject var store: ClipFlowStore
    let item: ClipboardItem
    let height: CGFloat
    var cornerRadius: CGFloat = ClipFlowLayout.overlayRadius
    var expandsToContainer: Bool = true
    var showsDimensionLabel: Bool = true
    var contentMode: ContentMode = .fill
    var insetPreview: Bool = false

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(Color.black.opacity(0.10))

            previewContent

            if showsDimensionLabel, let dimension = item.imageDimensionText {
                Text(dimension)
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(
                        Capsule(style: .continuous)
                            .fill(Color.black.opacity(0.45))
                    )
                    .padding(12)
            }
        }
        .frame(maxWidth: expandsToContainer ? .infinity : nil)
        .frame(height: height)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .stroke(Color.white.opacity(0.12), lineWidth: 1)
        )
    }

    @ViewBuilder
    private var previewContent: some View {
        if !store.isRevealed(item) {
            previewPlaceholder(
                title: "图片预览已隐藏",
                icon: "lock.fill",
                tint: item.privacy.color
            )
        } else if let image = store.imagePreview(for: item) {
            Image(nsImage: image)
                .resizable()
                .aspectRatio(contentMode: contentMode)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(insetPreview ? 8 : 0)
        } else {
            previewPlaceholder(
                title: "图片不可用",
                icon: "photo.badge.exclamationmark",
                tint: ClipCategory.protected.tint
            )
        }
    }

    private func previewPlaceholder(title: String, icon: String, tint: Color) -> some View {
        VStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 22, weight: .semibold))
                .foregroundStyle(tint)
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(ClipFlowPalette.secondaryText(for: colorScheme))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            LinearGradient(
                colors: [Color.black.opacity(0.16), Color.black.opacity(0.06)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        )
    }
}

/// A separate hosting surface keeps highlight animation out of image/text layout.
struct CardSelectionChrome: View {
    let isSelected: Bool
    let tint: Color
    let palette: ClipFlowPalette
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        RoundedRectangle(cornerRadius: ClipFlowLayout.rowRadius, style: .continuous)
            .fill(isSelected ? palette.selectedRowFill : palette.rowFill)
            .overlay(RoundedRectangle(cornerRadius: ClipFlowLayout.rowRadius, style: .continuous)
                .strokeBorder(isSelected ? FolioTheme.sageAccent(for: colorScheme).opacity(0.48) : palette.rowBorder.opacity(0.64),
                    lineWidth: isSelected ? 1 : 0.65))
            .overlay(alignment: .leading) {
                Capsule().fill(FolioTheme.sageAccent(for: colorScheme)).frame(width: 3, height: isSelected ? 24 : 6)
                    .opacity(isSelected ? 1 : 0)
                    .padding(.leading, 9)
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

struct LibrarySelectionChrome: View {
    let itemID: ClipboardItem.ID
    let selection: HistorySelection
    let tint: Color
    let palette: ClipFlowPalette
    @ViewState private var isSelected = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        CardSelectionChrome(isSelected: isSelected, tint: tint, palette: palette)
            .animation(reduceMotion ? nil : ClipFlowMotion.rowSelection, value: isSelected)
            .onReceive(selection.$itemID.map { $0 == itemID }.removeDuplicates()) {
                if isSelected != $0 { isSelected = $0 }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

enum ClipboardCardSummary {
    /// Both the printed and spoken card must respect the same reveal state, including rich tables.
    @MainActor static func hiddenMessage(for item: ClipboardItem, store: ClipFlowStore) -> String? {
        if item.isExpired() || item.needsExplicitReveal || item.secretPayloadUnavailable == true || store.unlockingItemID == item.id {
            return store.displaySnippet(for: item)
        }
        guard !store.isRevealed(item) else { return nil }
        return item.isImage ? "图片预览已隐藏" : "内容已隐藏"
    }

    @MainActor static func accessibilitySummary(for item: ClipboardItem, store: ClipFlowStore, fallback: String) -> String {
        if let message = hiddenMessage(for: item, store: store) {
            return "\(item.sourceApp)，\(item.kind.label)，\(message)，\(item.timeLabel)"
        }
        let summary = plainFirstLine(of: String(store.displayFullText(for: item).prefix(1200)))
        let spoken = SpreadsheetPreview.spokenSummary(for: item) ?? (summary.isEmpty ? fallback : summary)
        return "\(item.sourceApp)，\(SpreadsheetPreview.typeLabel(for: item))，\(spoken)，\(item.timeLabel)"
    }

    /// First readable line, with Markdown markers removed so a heading is not shown as source.
    static func plainFirstLine(of text: String) -> String {
        for line in text.split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { continue }
            return readableLine(trimmed[...], removeListMarker: true)
        }
        return ""
    }

    /// Only strip structural markers. Literal fragments such as #527966, -12.5,
    /// file_name and the hash in a URL identify the copied text.
    static func readableLine(_ line: Substring, removeListMarker: Bool) -> String {
        var content = line
        let hashes = content.prefix(7).prefix(while: { $0 == "#" }).count
        if (1...6).contains(hashes), content.dropFirst(hashes).first == " " {
            content = content.dropFirst(hashes).drop(while: { $0 == " " })
        } else if removeListMarker, let first = content.first, "-*+>".contains(first),
                  content.dropFirst().first == " " {
            content = content.dropFirst().drop(while: { $0 == " " })
        }
        if content.count > 4, content.hasPrefix("**"), content.hasSuffix("**") {
            content = content.dropFirst(2).dropLast(2)
        }
        return String(content.isEmpty ? line : content)
    }
}

private struct LockedLibraryTools: View {
    @ObservedObject var hover: RowHoverState
    let pinned: Bool
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let layout = LibraryCardActionLayout.self
        let accent = FolioTheme.sageAccent(for: colorScheme)
        let shape = RoundedRectangle(cornerRadius: ClipFlowLayout.controlRadius, style: .continuous)
        HStack(spacing: layout.spacing) {
            ForEach(LockedLibraryTool.allCases, id: \.self) { tool in
                Image(systemName: tool == .pin ? (pinned ? "pin.slash" : "pin") : "arrow.up.left.and.arrow.down.right")
                    .font(.system(size: ClipFlowType.meta, weight: .medium))
                    .foregroundStyle(tool == .pin ? ClipFlowPalette.secondaryText(for: colorScheme) : accent)
                    .frame(width: LockedLibraryTool.buttonWidth, height: layout.buttonSize.height)
                    .background(tool == .pin ? Color.primary.opacity(0.06) : accent.opacity(0.14), in: shape)
                    .help(tool == .pin ? (pinned ? "取消置顶" : "置顶") : "查看详情")
            }
        }
        .padding(layout.padding)
        .background(FolioTheme.deckCardFill(depth: 0, for: colorScheme), in: shape)
        .overlay(shape.strokeBorder(FolioTheme.hairline(for: colorScheme), lineWidth: 1))
        .padding(.trailing, layout.trailingInset)
        .padding(.top, layout.topInset)
        .opacity(hover.isHovered ? 1 : 0)
        .offset(y: hover.isHovered || reduceMotion ? 0 : -2)
        .animation(reduceMotion ? nil : ClipFlowMotion.fade, value: hover.isHovered)
        .accessibilityHidden(true)
    }
}

struct ClipboardCard: View {
    let item: ClipboardItem
    let displayedSnippet: String
    let palette: ClipFlowPalette
    @ObservedObject var store: ClipFlowStore
    var hover: RowHoverState? = nil
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let hiddenMessage = ClipboardCardSummary.hiddenMessage(for: item, store: store)
        let grid = hiddenMessage == nil ? SpreadsheetPreview.grid(for: item) : nil
        let type = grid == nil ? item.kind.label : SpreadsheetPreview.tableLabel
        VStack(alignment: .leading, spacing: LibraryCardLayout.blockSpacing) {
            metadata(type: type, hidden: hiddenMessage != nil)
            if let hiddenMessage {
                Label(hiddenMessage, systemImage: "lock.fill")
                    .font(.system(size: ClipFlowType.body, weight: .medium))
                    .foregroundStyle(ClipFlowPalette.secondaryText(for: colorScheme))
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            } else if item.isImage {
                imageContent
            } else if let grid, grid.rows.count > 1 || grid.columnCount > 1 {
                SpreadsheetGridView(grid: grid, style: .inline)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                    .padding(.horizontal, 4)
                    .background(FolioTheme.recessedWell(for: colorScheme).opacity(0.56),
                                in: RoundedRectangle(cornerRadius: ClipFlowLayout.controlRadius, style: .continuous))
            } else if item.kind == .code {
                Text(String(store.displayFullText(for: item).prefix(1200)))
                    .font(.system(size: ClipFlowType.body, design: .monospaced))
                    .lineSpacing(3).lineLimit(6).multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .padding(.vertical, 4)
                    .background(FolioTheme.paperWell(code: true, scheme: colorScheme), in: RoundedRectangle(cornerRadius: 8))
            } else {
                Text(summaryLine)
                    .foregroundStyle(FolioTheme.paperInk)
                    .font(.system(size: ClipFlowType.cardTitle, weight: .medium))
                    .lineSpacing(1).lineLimit(2)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            }
        }
        // Symmetric breathing room: 9pt from left edge | 3pt bar | 10pt to content.
        .padding(.leading, 22)
        .padding(.trailing, ClipFlowLayout.space12)
        .padding(.vertical, LibraryCardLayout.contentPadding)
        .frame(maxWidth: .infinity)
        .frame(height: LibraryCardLayout.height(for: item), alignment: .top)
        .background(FolioTheme.paperWash(item.kind.tint), in: RoundedRectangle(cornerRadius: ClipFlowLayout.rowRadius, style: .continuous))
        .overlay(alignment: .topTrailing) {
            if let hover {
                if item.needsExplicitReveal {
                    LockedLibraryTools(hover: hover, pinned: item.pinned)
                } else {
                    LibraryCardActionBar(hover: hover, pasteStack: store.pasteStack, itemID: item.id, pinned: item.pinned)
                }
            }
        }
    }

    private func metadata(type: String, hidden: Bool) -> some View {
        let tags = hidden || item.isImage ? "" : item.labels.filter {
            $0 != item.sourceApp && $0 != item.kind.label && $0 != type && $0 != "受保护"
        }.prefix(2).joined(separator: " · ")
        return HStack(spacing: 6) {
            AppIconBadgeView(item: item, size: 15)
            Text(item.sourceApp).font(.system(size: ClipFlowType.meta, weight: .medium)).lineLimit(1)
            Text(type)
                .font(.system(size: ClipFlowType.mono, weight: .semibold))
                .foregroundStyle(item.kind.labelColor(for: colorScheme))
                .padding(.horizontal, 6).padding(.vertical, 2)
                .background(item.kind.tint.opacity(0.1), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                .fixedSize()
            if item.pinned { Image(systemName: "pin.fill").foregroundStyle(ClipCategory.pinned.labelColor(for: colorScheme)) }
            if !tags.isEmpty { Text(tags).lineLimit(1) }
            if item.isSensitive {
                Text(item.privacy == .standard ? "仅本机" : item.privacy.label)
                    .foregroundStyle(ClipCategory.protected.labelColor(for: colorScheme)).fixedSize()
            }
            Spacer(minLength: 4)
            Group {
                if item.autoExpire && item.expiresAt != nil {
                    ExpiryCountdownRing(item: item, compact: true)
                } else {
                    Text(item.timeLabel).lineLimit(1).monospacedDigit()
                }
            }
            .frame(minWidth: hover == nil ? nil : LibraryCardActionLayout.barSize.width, alignment: .trailing)
        }
        .font(.system(size: ClipFlowType.mono, weight: .medium))
        .foregroundStyle(ClipFlowPalette.secondaryText(for: colorScheme))
        .frame(height: LibraryCardLayout.metadataHeight)
    }

    @ViewBuilder private var imageContent: some View {
        let thumbHeight = LibraryImageThumbnail.height
        let thumbWidth = LibraryImageThumbnail.width(imageWidth: item.imageWidth, imageHeight: item.imageHeight)
        HStack(alignment: .center, spacing: ClipFlowLayout.space12) {
            ClipThumbnailView(store: store, item: item, height: thumbHeight,
                cornerRadius: ClipFlowLayout.controlRadius, expandsToContainer: false,
                showsDimensionLabel: false, contentMode: .fit, insetPreview: false)
                .frame(width: thumbWidth, height: thumbHeight)
            VStack(alignment: .leading, spacing: 6) {
                Text(item.title).font(.system(size: ClipFlowType.cardTitle, weight: .medium))
                    .lineLimit(2)
                tags
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(height: thumbHeight, alignment: .center)
    }

    private var tags: some View {
        Text(item.labels.filter { $0 != item.sourceApp && $0 != item.kind.label && $0 != "受保护" }.prefix(2).joined(separator: " · "))
            .font(.system(size: ClipFlowType.meta))
            .foregroundStyle(ClipFlowPalette.secondaryText(for: colorScheme))
            .lineLimit(1)
    }

    private var summaryLine: String {
        let line = ClipboardCardSummary.plainFirstLine(of: String(store.displayFullText(for: item).prefix(1200)))
        return line.isEmpty ? displayedSnippet : line
    }
}

