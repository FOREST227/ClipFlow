import AppKit
import Combine
import Foundation
import ServiceManagement

@MainActor
final class ClipFlowStore: ObservableObject {
    static let shared = ClipFlowStore()

    @Published var searchText = "" {
        didSet { ensureSelectionStillValid() }
    }
    @Published var selectedCategory: ClipCategory = .all {
        didSet { ensureSelectionStillValid() }
    }
    let queryIndex = HistoryQueryIndex()
    let historySelection = HistorySelection()
    let pasteStack = PasteStackState()
    @Published var libraryViewMode: LibraryViewMode {
        didSet { defaults.set(libraryViewMode.rawValue, forKey: Keys.libraryViewMode) }
    }
    var selectedItemID: ClipboardItem.ID? {
        get { historySelection.itemID }
        set {
            guard historySelection.itemID != newValue else { return }
            historySelection.itemID = newValue
        }
    }
    private(set) var capturePolicyRevision = 0
    @Published var capturePaused: Bool {
        didSet {
            if oldValue != capturePaused { capturePolicyRevision += 1 }
            defaults.set(capturePaused, forKey: Keys.capturePaused)
        }
    }
    @Published var appearanceMode: ClipFlowAppearance {
        didSet { defaults.set(appearanceMode.rawValue, forKey: Keys.appearanceMode) }
    }
    @Published var autoProtectSecrets: Bool {
        didSet { defaults.set(autoProtectSecrets, forKey: Keys.autoProtectSecrets) }
    }
    @Published var sensitiveAutoExpireEnabled: Bool {
        didSet {
            defaults.set(sensitiveAutoExpireEnabled, forKey: Keys.sensitiveAutoExpireEnabled)
            items = items.map { $0.applyingExpirationPolicy(enabled: sensitiveAutoExpireEnabled) }
            purgeExpired()
        }
    }
    @Published var launchAtLogin: Bool
    /// True when macOS registered the login item but still needs the user to allow it.
    @Published private(set) var launchAtLoginNeedsApproval = false
    /// Shown in Settings after a failed change. Nil while the system status speaks for itself.
    @Published private(set) var launchAtLoginNotice: String?
    @Published var iCloudSyncEnabled: Bool
    @Published var excludedBundleIDs: [String] {
        didSet {
            if oldValue != excludedBundleIDs { capturePolicyRevision += 1 }
            defaults.set(excludedBundleIDs, forKey: Keys.excludedBundleIDs)
        }
    }
    @Published var revealedItemIDs: Set<UUID> = []
    @Published private(set) var unlockingItemID: UUID?
    private(set) var pendingReveal: Task<Void, Never>?
    // Session only: never encode diagnostic state into the record or sync it.
    private var revealIssues: [UUID: RevealIssue] = [:]

    func revealFailureMessage(for id: UUID) -> String {
        revealIssues[id]?.message ?? SensitivePayloadStore.unreadableStatus
    }

    // No waiting list: while the system dialog is open, taps cannot schedule a second prompt.
    func isLegacyLocked(_ item: ClipboardItem) -> Bool {
        guard item.needsExplicitReveal, let account = item.secretPayloadRef, let vault else { return false }
        return vault.requiresLegacyImport(account)
    }

    func requestReveal(_ locked: ClipboardItem, importLegacy: Bool = false) {
        guard unlockingItemID == nil, permissionBusy == nil, locked.needsExplicitReveal,
              let account = locked.secretPayloadRef, !locked.isExpired() else { return }
        if isLegacyLocked(locked) && !importLegacy {
            lastCaptureStatus = "旧记录需单独授权，请右键选择「导入这条旧记录」"
            return
        }
        if let vault, !vault.ready {
            lastCaptureStatus = "请在「设置 → 隐私 → 权限中心」解锁私密库"
            rerunPermissionCheck()
            return
        }
        unlockingItemID = locked.id
        lastCaptureStatus = "正在读取所选记录"
        pendingReveal = Task { [weak self] in
            guard let self else { return }
            defer {
                self.unlockingItemID = nil
                self.pendingReveal = nil
            }
            guard self.item(withID: locked.id) == locked else { return }
            let result = await RevealIssue.read(account: account, from: self.payloadRepository)
            guard let index = self.items.firstIndex(where: { $0.id == locked.id }),
                  self.items[index] == locked, !locked.isExpired() else { return }
            switch result {
            case .failure(let issue):
                self.revealIssues[locked.id] = issue
                self.items[index].secretPayloadUnavailable = true
                self.lastCaptureStatus = issue.message
                return
            case .success(let payload):
                self.revealIssues.removeValue(forKey: locked.id)
                do { try self.vault?.cacheLegacyIfNeeded(payload, account: account) }
                catch { self.vaultNotice = "本次可查看，但未成功转存。原记录已保留。" }
                self.items[index] = SensitivePayloadStore.revealed(
                    locked, payload: payload, digests: self.payloadDigests
                )
            }
            self.revealedItemIDs.insert(locked.id)
            self.lastCaptureStatus = "已显示所选记录"
        }
    }
    @Published var lastCaptureStatus: String = "准备就绪"
    @Published var iCloudSyncPhase: ClipFlowCloudSyncPhase = .disabled
    @Published var iCloudLastSyncedAt: Date?
    @Published var startupPermissionReport: ClipFlowPermissionReport?
    @Published var permissionBusy: PermissionFeature?
    @Published var vaultNotice: String?
    var vaultTask: Task<Void, Never>?
    var automationTask: Task<Void, Never>?
    var excelAuthorization: OSStatus?
    var requestedAccessibility: Bool { defaults.bool(forKey: Keys.requestedAccessibility) }
    var documentsAuthorized: Bool?
    var vault: PrivateHistoryVault? { payloadRepository as? PrivateHistoryVault }
    var initialSetupPending: Bool { !defaults.bool(forKey: Keys.permissionSetupComplete) }
    var vaultConfigured: Bool { defaults.bool(forKey: Keys.vaultConfigured) }
    var transientPrivateIDs: Set<UUID> = []
    let permissionDocumentsRoot: URL?

    /// Nil until the silent launch check. False means auto-paste must copy instead.
    @Published private(set) var accessibilityTrusted: Bool?
    @Published private(set) var quickPasteShortcut: ClipFlowShortcut
    @Published var shortcutError: String?
    @Published private(set) var isRecordingShortcut = false
    var registerShortcut: ((ClipFlowShortcut) -> String?)?
    var suspendShortcut: (() -> Void)?
    @Published var historyLoadError: String?
    @Published var snippetSearch = ""
    @Published var sensitiveSnippetPrompt: SensitiveSnippetPrompt?
    @Published var snippetLoadError: String?

    @Published private(set) var items: [ClipboardItem] = [] {
        didSet {
            itemsRevision += 1
            schedulePersistItems()
            ensureSelectionStillValid()
            let live = items.filter { !$0.isExpired() }
            if !transientPrivateIDs.isEmpty { transientPrivateIDs.formIntersection(live.map(\.id)) }
            if !revealIssues.isEmpty {
                let failedIDs = Set(live.lazy.filter { $0.secretPayloadUnavailable == true }.map(\.id))
                revealIssues = revealIssues.filter { failedIDs.contains($0.key) }
            }
            pasteStack.prune(validIDs: Set(live.map(\.id)))
            DetailTextPrewarmer.shared.retainVisibleIDs(Set(live.lazy.filter { !$0.isSensitive }.map(\.id)))
            if iCloudSyncEnabled && !isApplyingCloudSnapshot {
                scheduleICloudSync()
            }
        }
    }

    @Published var snippets: [SavedSnippet] = [] {
        didSet {
            snippetsRevision += 1
            schedulePersistSnippets()
            if iCloudSyncEnabled && !isApplyingCloudSnapshot {
                scheduleICloudSync()
            }
        }
    }

    @Published private(set) var historyItemLimit = HistoryRetention.defaultLimit {
        didSet {
            defaults.set(historyItemLimit, forKey: Keys.historyItemLimit)
            imagePreviewCache.countLimit = historyItemLimit + 20
        }
    }

    /// Unpinned rows kept. Pinned rows are extra and are not evicted to meet this.
    var maxItems: Int { historyItemLimit }

    let integrations = ClipFlowCatalog.integrations

    let defaults: UserDefaults
    let fileManager = FileManager.default
    let persistenceQueue = DispatchQueue(label: "ClipFlow.persistence", qos: .userInitiated)
    let imagePreviewCache = NSCache<NSString, NSImage>()
    var inFlightPrewarmFilenames: Set<String> = []
    let historyURL: URL
    let historyWriter: HistoryFileWriter
    let snippetsURL: URL
    let snippetWriter: HistoryFileWriter
    let payloadRepository: SensitivePayloadRepository
    let payloadDigests = SensitivePayloadDigest()
    let imagesDirectoryURL: URL
    let cloudSyncCoordinator: ClipFlowCloudSyncCoordinator
    var pendingPersistWorkItem: DispatchWorkItem?
    var pendingSnippetPersist: DispatchWorkItem?
    var localSyncTombstones: [UUID: Date] = [:] {
        didSet { persistLocalSyncTombstones() }
    }
    var cloudSyncLoopTask: Task<Void, Never>?
    var pendingCloudSyncTask: Task<Void, Never>?
    let cloudSyncWorker = ClipFlowCloudSyncWorker()
    var activeCloudSyncTask: Task<Void, Never>?
    var cloudSyncGeneration = 0
    var syncRequestedWhileRunning = false
    var isApplyingCloudSnapshot = false
    var itemsRevision = 0
    var snippetsRevision = 0
    var snippetTombstones: [UUID: Date] = [:] {
        didSet { persistSnippetTombstones() }
    }
    private let accessibility: any AccessibilityTrustChecking

    init(
        storageDirectory: URL? = nil,
        defaults: UserDefaults = .standard,
        syncDirectory: URL? = nil,
        payloadRepository: SensitivePayloadRepository? = nil,
        accessibility: any AccessibilityTrustChecking = AccessibilityTrust.system
    ) {
        self.defaults = defaults
        self.permissionDocumentsRoot = syncDirectory
        self.accessibility = accessibility
        appearanceMode = ClipFlowAppearance.load(from: defaults)
        libraryViewMode = defaults.string(forKey: Keys.libraryViewMode).flatMap(LibraryViewMode.init(rawValue:)) ?? .deck
        quickPasteShortcut = ClipFlowShortcut.load(from: defaults)
        let appSupport = storageDirectory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("ClipFlow", isDirectory: true) ?? URL(fileURLWithPath: NSTemporaryDirectory())

        self.payloadRepository = payloadRepository ?? PrivateHistoryVault(
            directory: appSupport.appendingPathComponent("PrivateHistory-v1", isDirectory: true))
        try? FileManager.default.createDirectory(at: appSupport, withIntermediateDirectories: true)
        historyURL = appSupport.appendingPathComponent("history.json")
        historyWriter = HistoryFileWriter(url: historyURL)
        snippetsURL = appSupport.appendingPathComponent("snippets.json")
        snippetWriter = HistoryFileWriter(url: snippetsURL)
        imagesDirectoryURL = appSupport.appendingPathComponent("images", isDirectory: true)
        try? FileManager.default.createDirectory(at: imagesDirectoryURL, withIntermediateDirectories: true)
        let loadedHistoryLimit = HistoryRetention.normalized(defaults.object(forKey: Keys.historyItemLimit) as? Int)
        imagePreviewCache.countLimit = loadedHistoryLimit + 20
        imagePreviewCache.totalCostLimit = 64 * 1024 * 1024
        cloudSyncCoordinator = ClipFlowCloudSyncCoordinator(localImagesDirectoryURL: imagesDirectoryURL, documentsDirectoryURL: syncDirectory)

        capturePaused = defaults.object(forKey: Keys.capturePaused) as? Bool ?? false
        autoProtectSecrets = defaults.object(forKey: Keys.autoProtectSecrets) as? Bool ?? true
        sensitiveAutoExpireEnabled = defaults.object(forKey: Keys.sensitiveAutoExpireEnabled) as? Bool ?? true
        let loginStatus = Self.currentLaunchAtLoginStatus()
        launchAtLogin = loginStatus.isOn
        launchAtLoginNeedsApproval = loginStatus == .needsApproval
        iCloudSyncEnabled = defaults.object(forKey: Keys.iCloudSyncEnabled) as? Bool ?? false
        excludedBundleIDs = defaults.stringArray(forKey: Keys.excludedBundleIDs) ?? PasswordManagerApps.bundleIDs
        iCloudLastSyncedAt = defaults.object(forKey: Keys.iCloudLastSyncedAt) as? Date
        localSyncTombstones = Self.decodeTombstones(from: defaults.data(forKey: Keys.iCloudSyncTombstones))
        snippetTombstones = Self.decodeTombstones(from: defaults.data(forKey: Keys.snippetSyncTombstones))
        items = loadItems()
        snippets = loadSnippets()
        // Property observers do not run while initializing, so publish the loaded limit explicitly.
        historyItemLimit = loadedHistoryLimit
        cleanupOrphanedImageFiles()
        trimItemsToLimit()
        selectedItemID = items.first?.id
    }

    func start() {
        schedulePersistItems()
        prewarmQuickPasteAssets(limit: 12)
        runStartupPermissionCheck()
        if vaultConfigured { openPrivateHistory(interactive: false) }
        if iCloudSyncEnabled {
            Task { [weak self] in
                self?.enableICloudSyncIfPossible(announceResult: false)
            }
        }
    }

    @discardableResult
    func setQuickPasteShortcut(_ shortcut: ClipFlowShortcut) -> Bool {
        if let error = shortcut.validationError {
            shortcutError = error
            return false
        }
        guard let registerShortcut else {
            shortcutError = "快捷键服务尚未就绪，请重启应用后重试。"
            return false
        }
        if let error = registerShortcut(shortcut) {
            shortcutError = error
            return false
        }
        quickPasteShortcut = shortcut
        defaults.set(try? JSONEncoder().encode(shortcut), forKey: ClipFlowShortcut.defaultsKey)
        shortcutError = nil
        lastCaptureStatus = "快捷键已设为 \(shortcut.displayName)"
        return true
    }

    func beginShortcutRecording() -> Bool {
        guard !isRecordingShortcut else { return false }
        guard registerShortcut != nil, suspendShortcut != nil else {
            shortcutError = "快捷键服务尚未就绪，请重启应用后重试。"
            return false
        }
        suspendShortcut?()
        isRecordingShortcut = true
        shortcutError = nil
        return true
    }

    func endShortcutRecording() {
        guard isRecordingShortcut else { return }
        isRecordingShortcut = false
        if let error = registerShortcut?(quickPasteShortcut) {
            shortcutError = "快捷键未能恢复：\(error)"
        }
    }

    func togglePin(_ itemID: UUID) {
        guard let index = items.firstIndex(where: { $0.id == itemID }) else { return }
        items[index].pinned.toggle()
        items[index].pinnedAt = Date()
        lastCaptureStatus = items[index].pinned ? "已置顶到快速粘贴" : "已取消快速置顶"
    }

    func delete(_ itemID: UUID) {
        if let item = items.first(where: { $0.id == itemID }) {
            rememberCloudDeletion(for: [item])
            removeStoredAssetIfNeeded(for: item)
        }
        items.removeAll { $0.id == itemID }
        revealedItemIDs.remove(itemID)
        lastCaptureStatus = "已删除该条内容"
    }

    func clearHistory() {
        let pinned = items.filter(\.pinned)
        rememberCloudDeletion(for: items.filter { !$0.pinned })
        items.filter { !$0.pinned }.forEach(removeStoredAssetIfNeeded)
        items = pinned
        revealedItemIDs.removeAll()
        lastCaptureStatus = pinned.isEmpty ? "历史记录已清空" : "历史记录已清空，已保留置顶内容"
    }

    /// Persists a supported history limit. A lower limit trims immediately;
    /// the settings page confirms that deletion before calling this.
    func applyHistoryItemLimit(_ limit: Int) {
        let resolved = HistoryRetention.normalized(limit)
        guard resolved != historyItemLimit else { return }
        let removedCount = HistoryRetention.removalCount(in: items, limit: resolved)
        historyItemLimit = resolved
        trimItemsToLimit()
        if removedCount > 0 {
            flushPendingPersistence()
        }
        lastCaptureStatus = HistoryRetention.appliedStatus(limit: resolved, removedCount: removedCount)
    }

    func ingestCopiedText(
        _ text: String,
        sourceApp: String,
        sourceBundleID: String?,
        richContent: ClipboardRepresentations.Snapshot = .empty
    ) {
        guard !text.isEmpty else { return }
        guard text.count <= 20_000 else {
            lastCaptureStatus = "已跳过过大的剪贴内容"
            return
        }

        purgeExpired()

        let recentSourceBundleIDs = OTPDetector.recentSourceBundleIDs(in: items)
        let existingIndex = items.firstIndex { !$0.isImage && $0.fullText == text }
        let existing = existingIndex.map { items[$0] }
        var item = ClipboardClassifier.makeItem(
            text: text,
            sourceApp: sourceApp,
            sourceBundleID: sourceBundleID,
            autoProtectSecrets: autoProtectSecrets,
            existingItem: existing,
            recentSourceBundleIDs: recentSourceBundleIDs,
            richContent: richContent,
            hasLockedCode: items.contains { $0.needsExplicitReveal && $0.labels.contains("验证码") }
        ).applyingExpirationPolicy(enabled: sensitiveAutoExpireEnabled)

        if let vault, item.isSensitive && item.secretPayloadRef == nil {
            item.secretPayloadRef = PrivateHistoryVault.prefix + item.id.uuidString
            if !vault.ready { transientPrivateIDs.insert(item.id) }
        }
        publishCapture(item, replacing: existingIndex)
        if transientPrivateIDs.contains(item.id) {
            lastCaptureStatus = "私密库未启用或尚未解锁，这条内容仅暂存于内存"
        } else if lastCaptureStatus != SensitivePayloadStore.keychainWriteFailure {
            lastCaptureStatus = "已从 \(sourceApp) 捕获新内容"
        }
        // Pre-render Code, Markdown, and Tables off the main thread immediately on capture!
        DetailTextPrewarmer.shared.prewarm(items: [item], store: self, priority: .userInitiated)
    }

    func ingestCopiedImage(
        _ imageData: Data,
        size: CGSize,
        sourceApp: String,
        sourceBundleID: String?,
        signature precomputedSignature: String? = nil
    ) {
        guard !imageData.isEmpty else { return }
        guard imageData.count <= 25_000_000 else {
            lastCaptureStatus = "已跳过过大的图片"
            return
        }

        purgeExpired()

        let signature = precomputedSignature ?? ClipboardImageEncoder.signature(for: imageData)
        let existingIndex = items.firstIndex { $0.imageSignature == signature }
        let existing = existingIndex.map { items[$0] }
        let itemID = existing?.id ?? UUID()
        let imageFilename = "\(itemID.uuidString).png"
        let imageURL = imagesDirectoryURL.appendingPathComponent(imageFilename)

        do {
            try imageData.write(to: imageURL, options: [.atomic])
        } catch {
            lastCaptureStatus = "保存图片失败"
            return
        }

        imagePreviewCache.removeObject(forKey: imageFilename as NSString)

        if let existing, existing.imageFilename != imageFilename {
            removeStoredAssetIfNeeded(for: existing)
        }

        let item = ClipboardClassifier.makeImageItem(
            imageFilename: imageFilename,
            imageSignature: signature,
            imageSize: size,
            sourceApp: sourceApp,
            sourceBundleID: sourceBundleID,
            existingItem: existing
        ).applyingExpirationPolicy(enabled: sensitiveAutoExpireEnabled)

        publishCapture(item, replacing: existingIndex)
        lastCaptureStatus = "已从 \(sourceApp) 捕获图片"
        prewarmQuickPasteAssets(limit: 6)
    }

    private func publishCapture(_ item: ClipboardItem, replacing index: Int?) {
        if let index {
            let previous = items[index]
            if item.isSensitive {
                revealedItemIDs.remove(item.id)
                if isEligibleForICloudSync(previous) {
                    rememberCloudDeletion(for: [previous])
                }
            }
            // Publish the final order once. The items observer prunes the paste queue.
            var updated = items
            updated.remove(at: index)
            updated.insert(item, at: 0)
            items = updated
        } else {
            items.insert(item, at: 0)
            trimItemsToLimit()
        }
        if pasteStack.autoCollectEnabled {
            pasteStack.enqueue(item.id)
        }
        selectedItemID = selectedItemID ?? item.id
    }

    /// Saved exclusions plus every password-manager id, so an older saved list still skips those apps.
    var effectiveExcludedBundleIDs: Set<String> {
        Set(excludedBundleIDs).union(PasswordManagerApps.bundleIDs)
    }

    func isExcluded(bundleID: String?) -> Bool {
        guard let bundleID else { return false }
        return effectiveExcludedBundleIDs.contains(bundleID)
    }

    func updateExcludedApps(from rawValue: String) {
        let cleaned = ExcludedAppRules.lines(in: rawValue)
        excludedBundleIDs = cleaned.isEmpty ? PasswordManagerApps.bundleIDs : cleaned
    }

    func resetExcludedAppsToDefaults() {
        excludedBundleIDs = PasswordManagerApps.bundleIDs
    }

    var launchAtLoginDetail: String {
        if let launchAtLoginNotice { return launchAtLoginNotice }
        if launchAtLoginNeedsApproval { return LaunchAtLoginStatus.approvalDetail }
        return LaunchAtLoginStatus.standardDetail
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        guard #available(macOS 13, *) else {
            applyLaunchAtLogin(.unsupported, failed: false)
            lastCaptureStatus = LaunchAtLoginStatus.unsupportedDetail
            return
        }
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            let status = LaunchAtLoginStatus.resolve(SMAppService.mainApp.status)
            applyLaunchAtLogin(status, failed: false)
            defaults.set(status.isOn, forKey: Keys.launchAtLogin)
            lastCaptureStatus = enabled ? "已开启开机自动启动" : "已关闭开机自动启动"
        } catch {
            applyLaunchAtLogin(LaunchAtLoginStatus.resolve(SMAppService.mainApp.status), failed: true)
            lastCaptureStatus = LaunchAtLoginStatus.registrationFailed
        }
    }

    /// Records the login-item result without calling ServiceManagement. Settings reads this directly.
    func applyLaunchAtLogin(_ status: LaunchAtLoginStatus, failed: Bool) {
        launchAtLogin = status.isOn
        launchAtLoginNeedsApproval = status == .needsApproval
        if failed {
            launchAtLoginNotice = LaunchAtLoginStatus.registrationFailed
        } else if status == .unsupported {
            launchAtLoginNotice = LaunchAtLoginStatus.unsupportedDetail
        } else {
            launchAtLoginNotice = nil
        }
    }

    func dismissStartupPermissionReport() {
        defaults.set(true, forKey: Keys.permissionSetupComplete)
        startupPermissionReport = nil
    }

    func rerunPermissionCheck() {
        refreshPermissionReport(showEvenIfHealthy: true)
    }

    /// Only an explicit Permission Center action may ask macOS to show authorization UI.
    @discardableResult
    func isAccessibilityTrusted(prompt: Bool) -> Bool {
        let trusted = accessibility.isTrusted(prompt: prompt)
        accessibilityTrusted = trusted
        return trusted
    }

    func requestAccessibilityPermissionPrompt() {
        guard accessibilityTrusted != true else { return }
        defaults.set(true, forKey: Keys.requestedAccessibility)
        _ = isAccessibilityTrusted(prompt: true)
        refreshPermissionReport(showEvenIfHealthy: true)
    }

    /// Auto-paste could not run. The content is already back on the clipboard.
    func notePasteBlockedByAccessibility() {
        accessibilityTrusted = false
        lastCaptureStatus = "已复制回剪贴板。请在“系统设置 → 隐私与安全性 → 辅助功能”中允许 ClipFlow，或在目标输入框手动粘贴。"
        if startupPermissionReport != nil { rebuildPermissionCenter() }
    }

    func purgeExpired(at now: Date = Date()) {
        let expiredItems = items.filter { $0.isExpired(at: now) }
        guard !expiredItems.isEmpty else { return }
        let expiredIDs = Set(expiredItems.map(\.id))
        expiredItems.forEach(removeStoredAssetIfNeeded)
        items.removeAll { expiredIDs.contains($0.id) }
        revealedItemIDs.subtract(expiredIDs)
        lastCaptureStatus = "已清理过期的敏感内容"
    }

    func trimItemsToLimit() {
        let split = HistoryRetention.partition(items, limit: maxItems)
        guard !split.removed.isEmpty else { return }
        rememberCloudDeletion(for: split.removed)
        split.removed.forEach(removeStoredAssetIfNeeded)
        revealedItemIDs.subtract(split.removed.map(\.id))
        items = split.kept
    }

    func applyCloudItems(_ cloudItems: [ClipboardItem]) {
        let preservedLocalItems = items.filter { !isEligibleForICloudSync($0) }
        var combinedByID = Dictionary(uniqueKeysWithValues: preservedLocalItems.map { ($0.id, $0) })

        for item in cloudItems where combinedByID[item.id] == nil {
            combinedByID[item.id] = item
        }

        let combinedItems = sortItems(Array(combinedByID.values))
        guard combinedItems != items else { return }

        isApplyingCloudSnapshot = true
        items = combinedItems
        isApplyingCloudSnapshot = false
        cleanupOrphanedImageFiles()
    }

    func sortItems(_ items: [ClipboardItem]) -> [ClipboardItem] {
        items.sorted(by: ClipboardItemOrder.isBefore)
    }

    enum Keys {
        static let requestedAccessibility = "permissions.accessibility.requested"
        static let permissionSetupComplete = "permissions.setup.v1.completed"
        static let vaultConfigured = "privateHistory.v1.enabled"
        static let appearanceMode = "appearanceMode"
        static let libraryViewMode = "libraryViewMode"
        static let capturePaused = "capturePaused"
        static let autoProtectSecrets = "autoProtectSecrets"
        static let sensitiveAutoExpireEnabled = "sensitiveAutoExpireEnabled"
        static let launchAtLogin = "launchAtLogin"
        static let iCloudSyncEnabled = "iCloudSyncEnabled"
        static let iCloudLastSyncedAt = "iCloudLastSyncedAt"
        static let iCloudSyncTombstones = "iCloudSyncTombstones"
        static let snippetSyncTombstones = "snippetSyncTombstones"
        static let excludedBundleIDs = "excludedBundleIDs"
        static let historyItemLimit = "historyItemLimit"
    }

    private static func currentLaunchAtLoginStatus() -> LaunchAtLoginStatus {
        guard #available(macOS 13, *) else { return .unsupported }
        return LaunchAtLoginStatus.resolve(SMAppService.mainApp.status)
    }

    static func decodeTombstones(from data: Data?) -> [UUID: Date] {
        guard let data else { return [:] }
        return (try? JSONDecoder().decode([UUID: Date].self, from: data)) ?? [:]
    }

}
