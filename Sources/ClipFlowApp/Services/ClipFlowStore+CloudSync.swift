import SwiftUI

extension ClipFlowStore {
    func setICloudSyncEnabled(_ enabled: Bool) {
        cloudSyncGeneration += 1
        if enabled {
            iCloudSyncEnabled = true
            defaults.set(true, forKey: Keys.iCloudSyncEnabled)
            refreshPermissionReport(showEvenIfHealthy: false)
            Task { [weak self] in
                self?.enableICloudSyncIfPossible(announceResult: true)
            }
        } else {
            pendingCloudSyncTask?.cancel()
            cloudSyncLoopTask?.cancel()
            iCloudSyncEnabled = false
            defaults.set(false, forKey: Keys.iCloudSyncEnabled)
            activeCloudSyncTask?.cancel()
            iCloudSyncPhase = activeCloudSyncTask == nil ? .disabled : .stopping
            lastCaptureStatus = activeCloudSyncTask == nil ? "已关闭文稿目录同步" : "正在停止文稿目录同步"
        }
    }

    var iCloudSyncStatusValue: String { iCloudSyncPhase.statusLabel }

    func iCloudSyncTint(for colorScheme: ColorScheme) -> Color {
        switch iCloudSyncPhase {
        case .disabled, .pending:
            return ClipFlowPalette.secondaryText(for: colorScheme)
        case .syncing, .stopping:
            return ClipCategory.pinned.labelColor(for: colorScheme)
        case .active:
            return ClipCategory.images.labelColor(for: colorScheme)
        case .unavailable, .failed, .partial:
            return ClipCategory.protected.labelColor(for: colorScheme)
        }
    }

    var iCloudSyncDetail: String {
        switch iCloudSyncPhase {
        case .disabled:
            return "仅将普通纯文本、图片和可同步片段写入“文稿/ClipFlow”。如果系统已开启 iCloud Drive 的“桌面与文稿文件夹”，这些内容会随系统同步。富文本格式、原生表格数据、文件引用和受保护片段仅留本机。"
        case .stopping:
            return "已停止新任务，正在等待已有的文件操作结束。已写出的副本不会被撤回。"
        case .partial:
            return "文稿目录仅完成部分同步，请检查常用片段文件或尚未到达的图片。"
        case .pending:
            return "本机有待同步的内容，正在等待下一次同步。"
        case .syncing:
            return "正在合并本机与“文稿/ClipFlow”中的历史和常用片段。"
        case .active:
            if let iCloudLastSyncedAt {
                return "文稿目录已同步，上次完成于 \(Self.syncFormatter.string(from: iCloudLastSyncedAt))。受保护内容，以及从敏感记录保存的片段，不会写入“文稿/ClipFlow”。"
            }
            return "已启用文稿目录同步。若系统已开启文稿同步，普通历史和常用片段会随系统在设备间同步。富文本格式、原生表格数据、文件引用和受保护片段仅留本机。"
        case .unavailable:
            return cloudSyncCoordinator.resolveAvailabilityDescription() ?? "当前无法访问“文稿/ClipFlow”。"
        case .failed(let message):
            return message
        }
    }

    func isEligibleForICloudSync(_ item: ClipboardItem) -> Bool {
        SensitivePayloadStore.canMirror(item)
    }

    func rememberCloudDeletion(for removedItems: [ClipboardItem]) {
        let now = Date()
        var updated = localSyncTombstones
        var changed = false
        for item in removedItems where isEligibleForICloudSync(item) {
            updated[item.id] = now
            changed = true
        }
        // One write, even when a lower limit drops hundreds of rows.
        if changed {
            localSyncTombstones = updated
        }
    }

    func enableICloudSyncIfPossible(announceResult: Bool) {
        guard iCloudSyncEnabled, historyLoadError == nil else { return }
        startCloudSyncLoop()
        runICloudSync(announceSuccess: announceResult)
    }

    private func startCloudSyncLoop() {
        cloudSyncLoopTask?.cancel()
        cloudSyncLoopTask = Task { [weak self] in
            while !Task.isCancelled {
                do {
                    try await Task.sleep(nanoseconds: 25_000_000_000)
                } catch {
                    return
                }
                guard !Task.isCancelled else { return }
                self?.refreshICloudSyncIfNeeded()
            }
        }
    }

    private func refreshICloudSyncIfNeeded() {
        guard iCloudSyncEnabled else { return }
        runICloudSync(announceSuccess: false)
    }

    func scheduleICloudSync() {
        if iCloudSyncEnabled && activeCloudSyncTask == nil { iCloudSyncPhase = .pending }
        pendingCloudSyncTask?.cancel()
        pendingCloudSyncTask = Task { [weak self] in
            do {
                try await Task.sleep(nanoseconds: 900_000_000)
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            self?.refreshICloudSyncIfNeeded()
        }
    }

    private func runICloudSync(announceSuccess: Bool) {
        guard iCloudSyncEnabled, historyLoadError == nil else { return }
        guard activeCloudSyncTask == nil else {
            syncRequestedWhileRunning = true
            return
        }

        iCloudSyncPhase = .syncing
        let snapshot = items
        let tombstones = localSyncTombstones
        let revision = itemsRevision
        let snippetReadable = snippetLoadError == nil
        let snippetSnapshot = syncableSnippets
        let snippetTombstoneSnapshot = snippetTombstones
        let snippetRevision = snippetsRevision
        let generation = cloudSyncGeneration
        let coordinator = cloudSyncCoordinator
        let worker = cloudSyncWorker
        let limit = maxItems
        activeCloudSyncTask = Task { [weak self] in
            let result: Result<ClipFlowCloudSyncResult, Error>
            do {
                result = .success(try await worker.synchronize(
                    using: coordinator, localItems: snapshot, tombstones: tombstones, maxItems: limit
                ))
            } catch {
                result = .failure(error)
            }
            // A snippet-file problem must not turn off history sync.
            let snippetResult: Result<ClipFlowSnippetSyncResult, Error>?
            if case .success = result, snippetReadable, !Task.isCancelled {
                do {
                    snippetResult = .success(try await worker.synchronizeSnippets(
                        using: coordinator, localSnippets: snippetSnapshot, tombstones: snippetTombstoneSnapshot
                    ))
                } catch {
                    snippetResult = .failure(error)
                }
            } else {
                snippetResult = nil
            }
            guard let self else { return }
            self.activeCloudSyncTask = nil
            let itemsChanged = self.itemsRevision != revision
            let snippetsChanged = self.snippetsRevision != snippetRevision
            let needsFollowUp = self.syncRequestedWhileRunning || itemsChanged || snippetsChanged
                || self.cloudSyncGeneration != generation
            self.syncRequestedWhileRunning = false
            guard self.iCloudSyncEnabled else {
                self.iCloudSyncPhase = .disabled
                self.lastCaptureStatus = "已关闭文稿目录同步"
                self.cleanupOrphanedImageFiles()
                return
            }
            guard self.cloudSyncGeneration == generation else {
                self.cleanupOrphanedImageFiles()
                self.scheduleICloudSync()
                return
            }
            switch result {
            case .success(let result):
                // A copy/delete/pin performed during disk I/O must not be overwritten
                // by the older snapshot. Reconcile it in the next serialized run.
                if !itemsChanged {
                    self.applyCloudItems(result.localItems)
                    self.localSyncTombstones = result.tombstones
                    // Local-only rows are not in the merged snapshot. Apply the
                    // same quota after tombstones are in place so a follow-up
                    // sync cannot resurrect what this limit just removed.
                    self.trimItemsToLimit()
                }
                var snippetsFailed = !snippetReadable
                if !snippetsChanged, let snippetResult {
                    switch snippetResult {
                    case .success(let synced):
                        self.applyCloudSnippets(synced.snippets, tombstones: synced.tombstones)
                    case .failure:
                        snippetsFailed = true
                    }
                }
                // A background download may have recreated an asset deleted
                // during this run, even when its stale snapshot is discarded.
                self.cleanupOrphanedImageFiles()
                if snippetsFailed || result.cloudItems.count != result.localItems.count {
                    self.iCloudSyncPhase = .partial
                    self.lastCaptureStatus = self.iCloudSyncDetail
                } else if !needsFollowUp {
                    self.iCloudLastSyncedAt = Date()
                    self.defaults.set(self.iCloudLastSyncedAt, forKey: Keys.iCloudLastSyncedAt)
                    self.iCloudSyncPhase = .active
                    if announceSuccess { self.lastCaptureStatus = "已开启文稿目录同步" }
                }
                if needsFollowUp { self.scheduleICloudSync() }
            case .failure(let error):
                if itemsChanged || snippetsChanged {
                    self.cleanupOrphanedImageFiles()
                    self.scheduleICloudSync()
                } else {
                    self.handleICloudSyncFailure((error as? ClipFlowCloudSyncError) ?? .writeFailed)
                }
            }
        }
    }

    private func handleICloudSyncFailure(_ error: ClipFlowCloudSyncError) {
        cloudSyncGeneration += 1
        pendingCloudSyncTask?.cancel()
        cloudSyncLoopTask?.cancel()
        iCloudSyncEnabled = false
        defaults.set(false, forKey: Keys.iCloudSyncEnabled)

        switch error {
        case .unavailable:
            iCloudSyncPhase = .unavailable
            lastCaptureStatus = cloudSyncCoordinator.resolveAvailabilityDescription() ?? "无法访问“文稿”目录"
        case .invalidState, .writeFailed:
            iCloudSyncPhase = .failed(error.errorDescription ?? "文稿目录同步失败")
            lastCaptureStatus = error.errorDescription ?? "文稿目录同步失败"
        }
    }

    func persistLocalSyncTombstones() {
        guard let data = try? JSONEncoder().encode(localSyncTombstones) else { return }
        defaults.set(data, forKey: Keys.iCloudSyncTombstones)
    }

    private static let syncFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh-Hans")
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter
    }()
}
