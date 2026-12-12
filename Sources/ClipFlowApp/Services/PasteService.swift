import AppKit

@MainActor
final class PasteService {
    private let store: ClipFlowStore
    private let pasteboard: NSPasteboard
    private let delivery: PasteDelivery
    private var pending: UUID?
    weak var monitor: ClipboardMonitor?

    init(
        store: ClipFlowStore,
        pasteboard: NSPasteboard = .general,
        delivery: PasteDelivery = .live
    ) {
        self.store = store
        self.pasteboard = pasteboard
        self.delivery = delivery
    }

    func pasteNext(preferredTarget: NSRunningApplication?) {
        pending = nil
        let stack = store.pasteStack
        guard let id = stack.queuedIDs.first else { return }
        store.purgeExpired()
        guard let item = store.item(withID: id) else {
            store.lastCaptureStatus = "队首已过期或已删除，未粘贴下一条"
            return
        }
        paste(item, preferredTarget: preferredTarget, queueRevision: stack.headRevision)
    }

    func paste(_ item: ClipboardItem, preferredTarget: NSRunningApplication?, plainText: Bool = false,
               queueRevision: Int? = nil) {
        pending = nil
        store.purgeExpired()
        guard let current = store.item(withID: item.id) else {
            store.lastCaptureStatus = "内容已过期或已删除"
            return
        }
        guard current == item else {
            store.lastCaptureStatus = "记录已变化，请重新选择"
            return
        }
        if item.needsExplicitReveal || item.secretPayloadUnavailable == true {
            store.lastCaptureStatus = item.secretPayloadUnavailable == true
                ? store.revealFailureMessage(for: item.id) : SensitivePayloadStore.lockedStatus
            return
        }
        if plainText && !PlainTextPaste.canPasteAsPlainText(item) {
            store.lastCaptureStatus = "这项内容不能粘贴为纯文本"
            return
        }
        guard restore(item, to: pasteboard, plainText: plainText) else {
            store.lastCaptureStatus = plainText
                ? "恢复纯文本失败"
                : (item.isImage ? "图片资源不可用，请重新复制一次" : "恢复剪贴内容失败")
            return
        }
        // Record the change before activating the target. Activation can spin the run loop,
        // and a poll in that window must not ingest this write as a new or reduced copy.
        notePasteboardWrite(of: item, plainText: plainText)

        dispatch(to: preferredTarget, plain: plainText, item: item, queueRevision: queueRevision)
    }

    func pastePlainText(_ text: String, preferredTarget: NSRunningApplication?, announcingPlain: Bool = false,
                        snippet: SavedSnippet? = nil) {
        pending = nil
        guard SnippetLibrary.hasBody(text) else {
            store.lastCaptureStatus = SnippetLibrary.emptyBodyStatus
            return
        }
        if let snippet, store.snippet(withID: snippet.id) != snippet || snippet.body != text {
            store.lastCaptureStatus = "片段已变化，请重新选择"
            return
        }
        guard PlainTextPaste.write(text, to: pasteboard) else {
            store.lastCaptureStatus = announcingPlain ? "恢复纯文本失败" : "恢复剪贴内容失败"
            return
        }
        monitor?.ignoreCurrentPasteboardUpdate()
        dispatch(to: preferredTarget, plain: announcingPlain, snippet: snippet)
    }

    private func dispatch(to preferred: NSRunningApplication?, plain: Bool,
                          item: ClipboardItem? = nil, queueRevision: Int? = nil,
                          snippet: SavedSnippet? = nil) {
        let request = UUID()
        pending = request
        let revision = pasteboard.changeCount
        let target = preferred ?? delivery.defaultTarget()
        // This check can run a nested event loop. A newer action always wins.
        let trusted = store.isAccessibilityTrusted(prompt: false)
        guard pending == request else { return }
        guard pasteboard.changeCount == revision else {
            pending = nil
            store.lastCaptureStatus = "剪贴板已变化，未发送粘贴请求"
            return
        }
        guard trusted else {
            pending = nil
            if let item, queueRevision == store.pasteStack.headRevision { store.pasteStack.markManual(item.id) }
            store.notePasteBlockedByAccessibility()
            return
        }
        let window = target.flatMap(delivery.focusedWindow)
        guard pending == request else { return }
        if window == nil && (item?.isSensitive == true || snippet?.localOnly == true) {
            pending = nil
            if let item, queueRevision == store.pasteStack.headRevision { store.pasteStack.markManual(item.id) }
            store.lastCaptureStatus = "无法确认受保护内容的目标窗口，请手动粘贴"
            return
        }
        guard let target, delivery.activate(target) else {
            guard pending == request else { return }
            pending = nil
            store.lastCaptureStatus = "无法确认目标应用，未发送粘贴请求"
            return
        }
        guard pending == request else { return }
        store.lastCaptureStatus = "正在确认粘贴目标"
        delivery.schedule { [weak self] in
            guard let self, self.pending == request else { return }
            defer { if self.pending == request { self.pending = nil } }
            let stack = self.store.pasteStack
            let stillTrusted = self.store.isAccessibilityTrusted(prompt: false)
            guard self.pending == request else { return }
            guard self.pasteboard.changeCount == revision else {
                self.store.lastCaptureStatus = "剪贴板已变化，未发送粘贴请求"
                return
            }
            guard stillTrusted else {
                if let item, queueRevision == stack.headRevision { stack.markManual(item.id) }
                self.store.notePasteBlockedByAccessibility()
                return
            }
            if let item, self.store.item(withID: item.id) != item {
                self.store.lastCaptureStatus = "条目已变化或过期，未发送粘贴请求"
                return
            }
            if let snippet, self.store.snippet(withID: snippet.id) != snippet {
                self.store.lastCaptureStatus = "片段已变化，未发送粘贴请求"
                return
            }
            if let queueRevision, queueRevision != stack.headRevision || stack.queuedIDs.first != item?.id {
                self.store.lastCaptureStatus = "队首已变化，未发送粘贴请求"
                return
            }
            if let window {
                guard let current = self.delivery.focusedWindow(target), CFEqual(window, current) else {
                    self.store.lastCaptureStatus = "目标窗口已变化，未发送粘贴请求"
                    return
                }
            }
            guard item?.isExpired() != true, self.pasteboard.changeCount == revision,
                  self.delivery.isFrontmost(target) else {
                self.store.lastCaptureStatus = "剪贴板或目标应用已变化，未发送粘贴请求"
                return
            }
            guard self.pending == request else { return }
            self.pending = nil
            guard self.delivery.send(target) else {
                self.store.lastCaptureStatus = "无法发送粘贴请求"
                return
            }
            if let item, queueRevision == stack.headRevision { stack.advance(item.id) }
            let name = target.localizedName ?? "目标应用"
            self.store.lastCaptureStatus = plain ? "已向 \(name) 发送纯文本粘贴请求" : "已向 \(name) 发送粘贴请求"
        }
    }

    @discardableResult
    func copyPlainText(_ text: String) -> Bool {
        pending = nil
        guard SnippetLibrary.hasBody(text) else {
            store.lastCaptureStatus = SnippetLibrary.emptyBodyStatus
            return false
        }
        defer { monitor?.ignoreCurrentPasteboardUpdate() }
        guard PlainTextPaste.write(text, to: pasteboard) else {
            store.lastCaptureStatus = "复制到剪贴板失败"
            return false
        }
        store.lastCaptureStatus = "已复制到剪贴板，可在目标输入框中手动粘贴"
        return true
    }

    @discardableResult
    func copyToClipboard(_ item: ClipboardItem, plainText: Bool = false) -> Bool {
        pending = nil
        store.purgeExpired()
        guard let item = store.item(withID: item.id) else {
            store.lastCaptureStatus = "内容已过期或已删除"
            return false
        }
        if item.needsExplicitReveal || item.secretPayloadUnavailable == true {
            store.lastCaptureStatus = item.secretPayloadUnavailable == true
                ? store.revealFailureMessage(for: item.id) : SensitivePayloadStore.lockedStatus
            return false
        }
        if plainText && !PlainTextPaste.canPasteAsPlainText(item) {
            store.lastCaptureStatus = "这项内容不能复制为纯文本"
            return false
        }
        guard restore(item, to: pasteboard, plainText: plainText) else {
            store.lastCaptureStatus = plainText
                ? "复制纯文本失败"
                : (item.isImage ? "图片资源不可用，请重新复制一次" : "复制到剪贴板失败")
            return false
        }
        notePasteboardWrite(of: item, plainText: plainText)

        store.lastCaptureStatus = plainText
            ? "已复制纯文本到剪贴板，可在目标输入框中手动粘贴"
            : "已复制到剪贴板，可在目标输入框中手动粘贴"
        return true
    }

    /// Puts the original representations back and does not send a paste keystroke.
    @discardableResult
    func copyOriginalToClipboard(_ item: ClipboardItem) -> Bool {
        guard copyToClipboard(item) else { return false }
        store.lastCaptureStatus = SpreadsheetClipboard.copyOnlyStatus
        return true
    }

    /// Inserting and overwriting are different user intents. Never retry with Command-V.
    func insertIntoExcel(
        _ item: ClipboardItem,
        shift: SpreadsheetShift,
        runner: @MainActor (String) -> ExcelInsertOutcome = ExcelAppleScript.run
    ) {
        pending = nil
        guard let live = store.item(withID: item.id), live == item else {
            store.lastCaptureStatus = "内容已变化、过期或已删除，未插入"
            return
        }
        guard live.secretPayloadUnavailable != true, SpreadsheetClipboard.hasTabularData(live),
              let grid = SpreadsheetInsertRange.measure(tsv: live.fullText) else {
            store.lastCaptureStatus = "没有可插入的表格内容"
            return
        }
        guard ExcelAvailability.isRunning(), let excel = ExcelAvailability.application(), !excel.isTerminated else {
            store.lastCaptureStatus = "Excel 不可用，未插入。请打开工作簿后重试。"
            return
        }
        let formats = SpreadsheetReplay.cells(in: live.extraTypes ?? [], htmlData: live.htmlData,
                                              rows: grid.rows, columns: grid.columns)
        let script = ExcelCellInserter.transaction(grid: grid, shift: shift, formats: formats)
        guard store.item(withID: live.id) == live, restore(live, to: pasteboard) else {
            store.lastCaptureStatus = "无法准备剪贴内容，未插入"
            return
        }
        monitor?.noteSpreadsheetPasteboardWrite()
        guard !excel.isTerminated, ExcelAvailability.application() == excel else {
            store.lastCaptureStatus = "Excel 会话已变化，未插入"
            return
        }
        switch runner(script) {
        case .inserted:
            store.lastCaptureStatus = "已在 Excel 中插入 \(grid.rows)×\(grid.columns) 个单元格（\(shift.statusWord)）并粘贴"
        case .notPermitted:
            store.lastCaptureStatus = "未获得控制 Excel 的权限，已停止。请检查工作表。"
        case .failed:
            store.lastCaptureStatus = "无法确认 Excel 插入结果，请先检查工作表。未自动重试。"
        case .pasteFailed:
            store.lastCaptureStatus = "已插入单元格，粘贴未确认。请检查工作表，勿重复插入。"
        case .formatFailed:
            store.lastCaptureStatus = "已插入并粘贴，格式恢复未完成。请检查单元格格式。"
        }
    }

    func restore(_ item: ClipboardItem, to pasteboard: NSPasteboard, plainText: Bool = false) -> Bool {
        guard !item.needsExplicitReveal, item.secretPayloadUnavailable != true else { return false }
        if plainText {
            guard PlainTextPaste.canPasteAsPlainText(item) else { return false }
            return PlainTextPaste.write(item.fullText, to: pasteboard)
        }
        if item.isImage {
            guard let imageData = store.imageData(for: item),
                  let image = NSImage(data: imageData) else {
                return false
            }

            pasteboard.clearContents()
            if pasteboard.writeObjects([image]) {
                return true
            }

            return pasteboard.setData(imageData, forType: .png)
        }

        let snapshot = ClipboardRepresentations.Snapshot(
            rtfData: item.rtfData,
            htmlData: item.htmlData,
            fileURLs: item.fileURLs ?? [],
            extraTypes: item.extraTypes ?? []
        )
        return ClipboardRepresentations.write(plainText: item.fullText, snapshot: snapshot, to: pasteboard)
    }

    private func notePasteboardWrite(of item: ClipboardItem, plainText: Bool) {
        if !plainText && SpreadsheetImageFollowUp.isSpreadsheetTextItem(item) {
            monitor?.noteSpreadsheetPasteboardWrite()
        } else {
            monitor?.ignoreCurrentPasteboardUpdate()
        }
    }
}
