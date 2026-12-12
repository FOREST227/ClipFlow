import AppKit
import ApplicationServices
import Foundation

extension ClipFlowStore {
    func runStartupPermissionCheck() {
        _ = isAccessibilityTrusted(prompt: false)
        if initialSetupPending { rebuildPermissionCenter() }
    }

    func refreshPermissionReport(showEvenIfHealthy: Bool) {
        _ = isAccessibilityTrusted(prompt: false)
        if showEvenIfHealthy || startupPermissionReport != nil {
            rebuildPermissionCenter()
            if permissionDocumentsRoot == nil, !NSRunningApplication.runningApplications(
                withBundleIdentifier: SpreadsheetClipboard.excelBundleID
            ).isEmpty { checkExcel(ask: false) }
        }
    }

    func rebuildPermissionCenter() {
        let ax = accessibilityTrusted == true
        let ready = vault?.ready == true
        var vaultDetail = "在系统钥匙串中读写 ClipFlow 专属密钥，用于在本机加密保存私密剪贴文本。新记录无需逐条授权。"
        if ready {
            vaultDetail = "已启用本机加密。新私密文本共用一个专属密钥，不读取其他 App 的密码。"
        } else if vaultConfigured {
            vaultDetail = "私密库已锁定。解锁后可读取本机加密记录，未解锁时新私密文本只暂存于内存。"
        }
        if let vaultNotice { vaultDetail = vaultNotice }
        let clipboard = clipboardPermission()
        let docs = documentsAuthorized == true || iCloudSyncPhase == .active
        let excel = excelAuthorization == OSStatus(noErr)
        let rows = [
            ClipFlowPermissionItem(title: "钥匙串与私密库", detail: vaultDetail,
                icon: "key.fill", status: ready ? .granted : .needsAttention, feature: .privateHistory,
                actionTitle: ready ? nil : (vaultConfigured ? "解锁" : "启用加密")),
            ClipFlowPermissionItem(title: "辅助功能", detail: ax
                ? "允许将所选内容粘贴到目标应用。" : "用于自动粘贴。可在系统设置 → 隐私与安全性 → 辅助功能中允许，跳过后可手动粘贴。",
                icon: "figure.wave.circle", status: ax ? .granted : .needsAttention,
                feature: .accessibility, actionTitle: ax ? nil : (requestedAccessibility ? "系统设置" : "去授权")),
            clipboard,
            ClipFlowPermissionItem(title: "Excel 自动化", detail: excel
                ? "可按你的操作在 Excel 中插入单元格。" : excelAuthorization == OSStatus(procNotFound)
                ? "请先自行打开 Excel，再点「去授权」。不会打开工作簿或写入内容。" : excelAuthorization == OSStatus(errAEEventNotPermitted)
                ? "访问受限，请在系统设置的自动化中允许 ClipFlow 控制 Excel。"
                : "只用于插入单元格。使用时需先打开 Excel。",
                icon: "tablecells", status: excel ? .granted : .notRequired,
                feature: .excel, actionTitle: excel ? nil : (excelAuthorization == OSStatus(errAEEventNotPermitted) ? "系统设置" : "去授权")),
            ClipFlowPermissionItem(title: "文稿目录", detail: docs
                ? "可访问文稿/ClipFlow。授权不会自动开启同步。"
                : documentsAuthorized == false ? "未能访问文稿目录，请在系统设置中检查文件与文件夹权限。"
                : "仅用于可选的文稿同步。只检查读写，不开启同步。",
                icon: "folder", status: docs ? .granted : .notRequired,
                feature: .documents, actionTitle: docs ? nil : "检查访问"),
            ClipFlowPermissionItem(title: "登录时启动", detail: launchAtLoginDetail,
                icon: "power", status: launchAtLogin && !launchAtLoginNeedsApproval ? .granted : .notRequired,
                feature: .login, actionTitle: launchAtLoginNeedsApproval ? "系统设置" : (launchAtLogin ? nil : "启用"))
        ]
        startupPermissionReport = ClipFlowPermissionReport(
            title: initialSetupPending ? "设置 ClipFlow 权限" : "权限中心",
            message: "按需逐项开启，也可以稍后到「设置 → 隐私」更改。",
            items: rows)
    }

    private func clipboardPermission() -> ClipFlowPermissionItem {
        var detail = capturePaused ? "已暂停记录，开启后可保存复制历史。" : "记录新复制的内容。可在设置中暂停或排除应用。"
        var button: String? = capturePaused ? "开始记录" : nil
        var status: ClipFlowPermissionStatus = capturePaused ? .notRequired : .granted
        if #available(macOS 15.4, *), !capturePaused, permissionDocumentsRoot == nil {
            switch NSPasteboard.general.accessBehavior {
            case .alwaysAllow: break
            case .ask, .alwaysDeny:
                detail = "由 macOS 管理。请在系统设置中检查从其他应用粘贴的权限。"
                button = "系统设置"
                status = .needsAttention
            default: detail = "已开启记录，系统按默认策略管理剪贴板访问。"
            }
        }
        return ClipFlowPermissionItem(title: "剪贴板记录", detail: detail, icon: "doc.on.clipboard",
            status: status, feature: .clipboard, actionTitle: button)
    }

    func requestPermission(_ feature: PermissionFeature) {
        guard permissionBusy == nil, unlockingItemID == nil else { return }
        switch feature {
        case .privateHistory:
            openPrivateHistory(interactive: true)
        case .accessibility:
            guard accessibilityTrusted != true else { return }
            if requestedAccessibility { _ = AccessibilityTrust.openSystemSettings() }
            else { requestAccessibilityPermissionPrompt() }
        case .clipboard:
            if capturePaused { capturePaused = false }
            else { openSettingsPane("com.apple.settings.PrivacySecurity.extension") }
        case .documents:
            documentsAuthorized = checkDocumentsAccess()
        case .login:
            if #available(macOS 13, *), !launchAtLoginNeedsApproval {
                setLaunchAtLogin(true)
            } else {
                openSettingsPane("com.apple.LoginItems-Settings.extension")
            }
        case .excel:
            if excelAuthorization == OSStatus(errAEEventNotPermitted) {
                openSettingsPane("com.apple.settings.PrivacySecurity.extension?Privacy_Automation")
            } else if !NSRunningApplication.runningApplications(withBundleIdentifier: SpreadsheetClipboard.excelBundleID).isEmpty {
                checkExcel(ask: true)
            } else { excelAuthorization = OSStatus(procNotFound) }
        }
        if startupPermissionReport != nil { rebuildPermissionCenter() }
    }

    func openPrivateHistory(interactive: Bool) {
        guard permissionBusy == nil, unlockingItemID == nil, let vault, !vault.ready else { return }
        let configured = vaultConfigured
        guard interactive || configured else { return }
        permissionBusy = .privateHistory
        vaultNotice = nil
        vaultTask = Task { [weak self] in
            guard let self else { return }
            defer {
                self.permissionBusy = nil
                self.vaultTask = nil
                if self.startupPermissionReport != nil { self.rebuildPermissionCenter() }
            }
            do {
                try await vault.open(interactive: interactive, configured: configured)
                self.defaults.set(true, forKey: Keys.vaultConfigured)
                self.transientPrivateIDs.removeAll()
                self.purgeExpired()
                self.lastCaptureStatus = "私密库已启用"
                self.schedulePersistItems()
            } catch {
                if error is HistoryVaultError {
                    self.vaultNotice = "无法验证原密钥，未覆盖已保存的加密数据。请检查本机钥匙串。"
                } else {
                    self.vaultNotice = "私密库未解锁，原数据保留。请在此手动重试。"
                }
                self.lastCaptureStatus = "私密库未解锁，请前往「设置 → 隐私 → 权限中心」"
            }
        }
    }

    private func openSettingsPane(_ name: String) {
        if let url = URL(string: "x-apple.systempreferences:" + name) { NSWorkspace.shared.open(url) }
    }

    private func checkDocumentsAccess() -> Bool {
        guard let root = permissionDocumentsRoot ?? fileManager.urls(for: .documentDirectory, in: .userDomainMask).first else { return false }
        let folder = root.appendingPathComponent("ClipFlow", isDirectory: true)
        let probe = folder.appendingPathComponent(".permission-" + UUID().uuidString)
        do {
            try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data().write(to: probe, options: .withoutOverwriting)
            defer { try? fileManager.removeItem(at: probe) }
            return try Data(contentsOf: probe).isEmpty
        } catch { return false }
    }

    func checkExcel(ask: Bool) {
        guard automationTask == nil, permissionBusy == nil else { return }
        if ask { permissionBusy = .excel }
        let bundle = SpreadsheetClipboard.excelBundleID
        automationTask = Task { [weak self] in
            let status = await Task.detached(priority: .userInitiated) {
                let target = NSAppleEventDescriptor(bundleIdentifier: bundle)
                return AEDeterminePermissionToAutomateTarget(target.aeDesc, typeWildCard, typeWildCard, ask)
            }.value
            guard let self else { return }
            self.excelAuthorization = status
            self.automationTask = nil
            if ask { self.permissionBusy = nil }
            if self.startupPermissionReport != nil { self.rebuildPermissionCenter() }
        }
    }
}
