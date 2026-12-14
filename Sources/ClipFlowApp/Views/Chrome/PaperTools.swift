import SwiftUI

/// A tool is ink until approached. The hit rectangle never shrinks with its symbol.
struct PaperTool: View {
    let symbol: String
    let title: String
    var emphasized = false
    let action: () -> Void
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduced
    @ViewState private var hovering = false
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(emphasized || hovering ? FolioTheme.sageAccent(for: scheme)
                                 : ClipFlowPalette.secondaryText(for: scheme))
                .frame(width: 30, height: 30)
                .background(FolioTheme.sageAccent(for: scheme).opacity(emphasized ? 0.14 : (hovering ? 0.09 : 0)),
                            in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(reduced ? nil : ClipFlowMotion.press, value: hovering)
        .accessibilityLabel(title)
        .help(title)
    }
}

/// Do not infer a masked value's length, or render a screenshot of its original contents.
struct ProtectedPaperFace: View {
    let item: ClipboardItem
    @ObservedObject var store: ClipFlowStore
    var isQuickPaste = false
    var compact = false
    @Environment(\.colorScheme) private var scheme
    private var detail: String {
        if store.unlockingItemID == item.id { return "正在读取这一条记录…" }
        if item.secretPayloadUnavailable == true { return store.revealFailureMessage(for: item.id) }
        if isQuickPaste && item.needsExplicitReveal { return "打开活页夹后，可单独授权查看这条记录。" }
        if store.isLegacyLocked(item) { return "点「导入旧记录」只处理这一条，系统可能单独询问授权。" }
        if store.transientPrivateIDs.contains(item.id) { return "仅暂存于内存。退出应用后将不再保留。" }
        return item.autoExpire ? "仅存本机，到期后自动移除。" : "仅存本机，不参与文稿同步。"
    }
    private var heading: String {
        item.secretPayloadUnavailable == true ? "暂时无法显示" : "内容已隐藏"
    }

    @ViewBuilder var body: some View {
        if compact {
            VStack(spacing: 6) {
                Label(heading, systemImage: "lock.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(FolioTheme.sageAccent(for: scheme))
                Text(detail).font(.system(size: 12))
                    .fixedSize(horizontal: false, vertical: true)
                    .foregroundStyle(ClipFlowPalette.secondaryText(for: scheme))
                    .multilineTextAlignment(.center)
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityElement(children: .combine)
        } else {
            fullFace
        }
    }

    private var fullFace: some View {
        VStack(spacing: 10) {
            Spacer(minLength: 0)
            ZStack {
                ForEach(0..<3, id: \.self) { index in
                    let angle = Double(index - 1) * 10
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(FolioTheme.deckCardFill(depth: 2 - index, for: scheme))
                        .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(FolioTheme.strongHairline(for: scheme).opacity(0.55)))
                        .frame(width: 46, height: 32)
                        .rotationEffect(.degrees(angle))
                        .offset(x: CGFloat(index - 1) * 5, y: CGFloat(index - 1) * 2)
                }
                Image(systemName: "lock.fill").foregroundStyle(FolioTheme.sageAccent(for: scheme))
            }
            .frame(height: 46).accessibilityHidden(true)
            Text(heading)
                .font(.system(size: 15, weight: .semibold))
            Text(detail).font(.system(size: 12))
                .multilineTextAlignment(.center)
                .foregroundStyle(ClipFlowPalette.secondaryText(for: scheme))
                .frame(maxWidth: 300)
            Spacer(minLength: 0)
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(FolioTheme.recessedWell(for: scheme).opacity(0.45), in: RoundedRectangle(cornerRadius: 11))
        .accessibilityElement(children: .combine)
    }
}

/// Both detail presentations describe the same policy, even while a private entry
/// is still in memory or a pinned entry is due to expire.
struct PaperRecordInfo {
    let storage: String
    let retention: String

    init(item: ClipboardItem, transient: Bool) {
        storage = transient ? "仅暂存于内存" : (item.localOnly ? "仅存本机" : "普通历史")
        if item.autoExpire && item.expiresAt != nil {
            retention = "复制后 5 分钟"
        } else if transient {
            retention = "退出时清除"
        } else {
            retention = item.pinned ? "不计入条数上限" : "按历史上限清理"
        }
    }
}
