import SwiftUI

enum SettingsCategory: String, CaseIterable, Identifiable, ClipFlowTab {
    case general = "通用"
    case privacy = "隐私"
    case sync = "同步"
    var id: Self { self }
    var title: String { rawValue }
    var icon: String {
        switch self {
        case .general: "slider.horizontal.3"
        case .privacy: "lock.shield"
        case .sync: "arrow.triangle.2.circlepath"
        }
    }
    var subtitle: String {
        switch self {
        case .general: "外观、历史条数、快捷键与运行方式"
        case .privacy: "敏感内容保护与应用排除规则"
        case .sync: "查看文稿目录同步状态和同步范围"
        }
    }
}

struct SettingsView: View {
    var showsBackground = true
    var reservesTrafficLights = false
    @ObservedObject var store: ClipFlowStore
    @ObservedObject var draft: SettingsDraft
    var onSelectHistory: (() -> Void)? = nil
    var onToggleEdgeDock: (() -> Void)? = nil
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var sectionNamespace
    @FocusState private var focusedSection: SettingsCategory?
    @ViewState private var hoveredSection: SettingsCategory?

    private var ink: Color { FolioTheme.sageAccent(for: colorScheme) }
    private var secondary: Color { ClipFlowPalette.secondaryText(for: colorScheme) }
    private var warning: Color { ClipCategory.protected.labelColor(for: colorScheme) }

    var body: some View {
        ZStack {
            if showsBackground {
                FolioTheme.folioPage(for: colorScheme)
                    .ignoresSafeArea()
            }
            VStack(alignment: .leading, spacing: ClipFlowLayout.space12) {
                // Folio Top Bar aligned with traffic lights
                HStack(spacing: 10) {
                    if reservesTrafficLights {
                        Spacer().frame(width: 60)
                    }
                    Text("偏好设置")
                        .font(.system(size: ClipFlowType.sectionTitle, weight: .semibold))
                        .accessibilityAddTraits(.isHeader)
                    Spacer(minLength: 8)
                    sectionTabs
                    if let onToggleEdgeDock {
                        PaperTool(symbol: "sidebar.trailing", title: "收起至屏幕右侧书签耳", action: onToggleEdgeDock)
                    }
                }

                SoftEdgeScrollView {
                    VStack(alignment: .leading, spacing: ClipFlowLayout.space16) {
                        if let error = store.historyLoadError {
                            Label(error, systemImage: "exclamationmark.triangle.fill")
                                .font(.system(size: ClipFlowType.body)).foregroundStyle(warning)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        switch draft.section {
                        case .general: generalSettings
                        case .privacy: privacySettings
                        case .sync: syncSettings
                        }
                    }
                    .padding(.bottom, 4)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .id(draft.section)
                .transition(reduceMotion ? .identity : .asymmetric(
                    insertion: .offset(x: draft.movesForward ? 12 : -12).combined(with: .opacity),
                    removal: .opacity))
                .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .clipped()
                .animation(reduceMotion ? nil : ClipFlowMotion.pageSwitch, value: draft.section)

                Group {
                    if draft.section == .privacy {
                        privacyFooter
                    } else {
                        HStack(spacing: 6) {
                            Circle().fill(store.capturePaused ? ClipFlowPalette.pausedStatus(for: colorScheme) : ink)
                                .frame(width: 6, height: 6)
                                .accessibilityHidden(true)
                            Text(store.capturePaused ? "剪贴监听已暂停" : "剪贴监听运行中")
                                .foregroundStyle(store.capturePaused
                                    ? ClipFlowPalette.pausedStatus(for: colorScheme)
                                    : ClipFlowPalette.listeningStatus(for: colorScheme))
                            Spacer(minLength: 8)
                            Text(settingsFooter)
                                .foregroundStyle(secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .font(.system(size: ClipFlowType.meta))
                .padding(.top, ClipFlowLayout.space8)
                .overlay(alignment: .top) { FolioTheme.hairline(for: colorScheme).frame(height: 0.5) }
            }
            .padding(.horizontal, ClipFlowLayout.pageInset)
            .padding(.top, reservesTrafficLights ? 8 : 14)
            .padding(.bottom, 14)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onDisappear { store.endShortcutRecording() }
        .onChangeBackward(of: historyLimitPromptKey) { draft.refreshHistoryLimitPrompt(in: store) }
    }

    private var sectionTabs: some View {
        HStack(spacing: ClipFlowLayout.space4) {
            ForEach(SettingsCategory.allCases) { category in
                let selected = draft.section == category
                let hovered = hoveredSection == category
                Button { selectSection(category) } label: {
                    HStack(spacing: 6) {
                        Image(systemName: category.icon)
                            .font(.system(size: ClipFlowType.meta, weight: .medium))
                            .frame(width: 14)
                        Text(category.title)
                            .font(.system(size: ClipFlowType.body, weight: selected ? .semibold : .medium))
                    }
                    .foregroundStyle(selected || hovered ? ink : secondary)
                    .frame(width: 68, height: ClipFlowLayout.controlHeight)
                    .background(ink.opacity(hovered && !selected ? 0.06 : 0), in: RoundedRectangle(cornerRadius: 8))
                    .overlay(alignment: .bottom) {
                        if selected {
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(ink.opacity(0.105))
                                .overlay(alignment: .bottom) {
                                    Capsule().fill(ink).frame(width: 22, height: 2)
                                }
                                .allowsHitTesting(false)
                                .matchedGeometryEffect(id: "settingsTab", in: sectionNamespace)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .focused($focusedSection, equals: category)
                .onHover { hoveredSection = $0 ? category : nil }
                .help(category.subtitle)
                .accessibilityLabel("\(category.title)设置")
                .accessibilityAddTraits(selected ? [.isSelected] : [])
            }
        }
        .animation(reduceMotion ? nil : ClipFlowMotion.tabSelection, value: draft.section)
        .animation(reduceMotion ? nil : ClipFlowMotion.paperHover, value: hoveredSection)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("设置分类")
        .onMoveCommand { direction in
            let options = SettingsCategory.allCases
            guard let focusedSection, let index = options.firstIndex(of: focusedSection) else { return }
            let next: Int
            switch direction {
            case .left: next = max(0, index - 1)
            case .right: next = min(options.count - 1, index + 1)
            default: return
            }
            self.focusedSection = options[next]
            selectSection(options[next])
        }
    }

    private func selectSection(_ category: SettingsCategory) {
        guard draft.section != category else { return }
        let options = SettingsCategory.allCases
        draft.movesForward = (options.firstIndex(of: category) ?? 0) > (options.firstIndex(of: draft.section) ?? 0)
        store.endShortcutRecording()
        withAnimation(reduceMotion ? nil : ClipFlowMotion.selection) { draft.section = category }
    }

    private var settingsFooter: String {
        if draft.section == .general, draft.pendingHistoryLimit != nil {
            return "确认后才会删除超出的历史记录"
        }
        return "更改即时生效"
    }

    private var historyLimitPromptKey: String {
        "\(store.historyItemLimit)-\(store.items.count)-\(draft.pendingHistoryLimit ?? -1)"
    }

    private var generalSettings: some View {
        VStack(alignment: .leading, spacing: SettingsMetrics.groupGap) {
            SettingsListGroup(title: "外观与快捷键", symbol: "circle.lefthalf.filled") {
                SettingsListRow(title: "外观模式") {
                    AppearanceModeControl(selection: $store.appearanceMode)
                }
                rowDivider
                SettingsListRow(title: "默认历史视图", detail: "可随时在主窗口切换") {
                    LibraryViewModeControl(selection: $store.libraryViewMode)
                }
                rowDivider
                SettingsListRow(title: "快速粘贴快捷键", detail: store.isRecordingShortcut ? "按 Esc 取消录制" : "点按右侧组合键即可更改") {
                    HStack(spacing: 0) {
                        ShortcutRecorder(store: store)
                            .frame(width: 144, height: ClipFlowLayout.controlHeight)
                        Spacer(minLength: ClipFlowLayout.space8)
                        Button("恢复默认") { store.setQuickPasteShortcut(.default) }
                            .font(.system(size: ClipFlowType.meta, weight: .medium))
                            .buttonStyle(.borderless)
                            .foregroundStyle(ink)
                            .disabled(store.isRecordingShortcut)
                            .accessibilityLabel("恢复默认快速粘贴快捷键")
                    }
                    .frame(width: SettingsMetrics.controlWidth, alignment: .leading)
                }
                if let error = store.shortcutError {
                    Label(QuotedCopy.keepingQuotesIntact(error), systemImage: "exclamationmark.triangle.fill")
                        .font(.system(size: ClipFlowType.meta)).foregroundStyle(warning)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, SettingsMetrics.rowInset).padding(.bottom, ClipFlowLayout.space12)
                        .accessibilityLabel("快捷键错误：\(error)")
                }
            }
            SettingsListGroup(title: "剪贴历史", symbol: "rectangle.stack") {
                SettingsListRow(title: "历史保留条数", detail: "置顶记录不计入上限") {
                    HistoryLimitControl(
                        selection: draft.pendingHistoryLimit ?? store.historyItemLimit,
                        onSelect: { draft.requestHistoryLimit($0, in: store) }
                    )
                }
                if let pendingHistoryLimit = draft.pendingHistoryLimit {
                    let removalCount = HistoryRetention.removalCount(in: store.items, limit: pendingHistoryLimit)
                    rowDivider
                    VStack(alignment: .leading, spacing: 8) {
                        Label(HistoryRetention.confirmationMessage(removalCount: removalCount), systemImage: "exclamationmark.triangle.fill")
                            .font(.system(size: ClipFlowType.body, weight: .medium))
                            .foregroundStyle(warning)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("history-limit-warning")
                        HStack(spacing: 16) {
                            Spacer(minLength: 0)
                            Button(HistoryRetention.cancelButtonTitle) {
                                draft.cancelHistoryLimitChange()
                            }
                            .buttonStyle(.borderless)
                            .accessibilityIdentifier("history-limit-cancel")
                            .accessibilityLabel("取消调整历史保留条数")
                            Button(HistoryRetention.confirmButtonTitle, role: .destructive) {
                                draft.confirmHistoryLimitChange(in: store)
                            }
                            .buttonStyle(.borderless)
                            .foregroundStyle(warning)
                            .accessibilityIdentifier("history-limit-confirm")
                            .accessibilityLabel("确认删除超出的历史记录")
                        }
                        .font(.system(size: ClipFlowType.body, weight: .semibold))
                    }
                    .padding(.horizontal, SettingsMetrics.rowInset)
                    .padding(.vertical, ClipFlowLayout.space12)
                    .accessibilityElement(children: .contain)
                }
            }
            SettingsListGroup(title: "启动与运行", symbol: "power") {
                SettingsListRow(title: SharedSettingsCopy.recordClipboard, detail: SharedSettingsCopy.recordClipboardDetail) {
                    settingsToggle(SharedSettingsCopy.recordClipboard,
                        isOn: SharedSettingsCopy.recording(isPaused: $store.capturePaused))
                }
                rowDivider
                SettingsListRow(title: "开机自动启动", detail: store.launchAtLoginDetail) {
                    settingsToggle("开机自动启动", isOn: Binding(get: { store.launchAtLogin }, set: { store.setLaunchAtLogin($0) }))
                }
                if store.accessibilityTrusted == false {
                    rowDivider
                    SettingsListRow(title: "辅助功能", detail: "自动粘贴需要这项权限。未授权时改为复制到剪贴板，可在目标应用手动粘贴。") {
                        Button("打开系统设置") {
                            _ = AccessibilityTrust.openSystemSettings()
                        }
                        .buttonStyle(FolioButtonStyle(prominence: .tonalAccent))
                        .accessibilityLabel("打开系统设置")
                        .accessibilityHint("辅助功能隐私设置")
                    }
                }
            }
        }
    }

    private var privacySettings: some View {
        VStack(alignment: .leading, spacing: SettingsMetrics.groupGap) {
            SettingsListGroup(title: "权限与私密库", symbol: "key.fill") {
                SettingsListRow(title: "权限中心", detail: "查看钥匙串、自动粘贴和其他授权状态") {
                    Button("管理权限") { store.rerunPermissionCheck() }
                        .buttonStyle(FolioButtonStyle(prominence: .tonalAccent))
                }
            }
            VStack(alignment: .leading, spacing: ClipFlowLayout.space8) {
                SettingsListGroup(title: "敏感内容", symbol: "lock.shield") {
                    SettingsListRow(title: SharedSettingsCopy.protectSecrets, detail: SharedSettingsCopy.protectSecretsDetail) {
                        settingsToggle(SharedSettingsCopy.protectSecrets, isOn: $store.autoProtectSecrets)
                    }
                    rowDivider
                    SettingsListRow(title: SharedSettingsCopy.expireSecrets, detail: SharedSettingsCopy.expireSecretsDetail) {
                        settingsToggle(SharedSettingsCopy.expireSecrets, isOn: $store.sensitiveAutoExpireEnabled)
                    }
                }
                Text("关闭自动删除后，敏感内容仍会遮罩显示，仅保存在本机。重新开启会清理已超时的记录。")
                    .font(.system(size: ClipFlowType.meta))
                    .foregroundStyle(secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, SettingsMetrics.rowInset)
            }
            SettingsListGroup(title: "排除应用", symbol: "eye.slash") {
                VStack(alignment: .leading, spacing: ClipFlowLayout.space12) {
                    Text("每行填写一个 Bundle ID，剪流会跳过这些应用的内容。钥匙串、系统密码和常见密码管理器始终排除。")
                        .font(.system(size: ClipFlowType.body))
                        .foregroundStyle(secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    let editorShape = RoundedRectangle(cornerRadius: ClipFlowLayout.controlRadius, style: .continuous)
                    RuleTextEditor(text: $draft.excludedAppsText)
                        .frame(height: RuleTextEditor.viewportHeight())
                        .padding(ClipFlowLayout.space8)
                        .background(FolioTheme.folioPage(for: colorScheme), in: editorShape)
                        .overlay(editorShape.strokeBorder(draft.exclusionError == nil ? FolioTheme.hairline(for: colorScheme) : warning, lineWidth: 1)
                            .allowsHitTesting(false))
                        .accessibilityLabel("排除应用 Bundle ID")
                        .accessibilityHint("可上下滚动，查看其余 Bundle ID。")
                        .onChangeBackward(of: draft.excludedAppsText) { draft.noteExclusionEdits() }
                    if let exclusionError = draft.exclusionError {
                        Text(exclusionError)
                            .font(.system(size: ClipFlowType.meta))
                            .foregroundStyle(warning)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityLabel("排除规则错误")
                    }
                }
                .padding(.horizontal, SettingsMetrics.rowInset)
                .padding(.vertical, ClipFlowLayout.space12)
            }
        }
    }

    /// Keep the save action visible when both the page and the rules field scroll.
    private var privacyFooter: some View {
        let dirty = draft.excludedAppsText != ExcludedAppRules.normalizedText(store.excludedBundleIDs)
        let error = draft.exclusionError
        return HStack(spacing: 12) {
            Label(error != nil ? "请检查排除规则" : (dirty ? "排除规则有未保存的更改" : "开关即时生效，排除规则已保存"),
                  systemImage: error != nil ? "exclamationmark.triangle" : (dirty ? "pencil" : "checkmark.circle"))
                .foregroundStyle(error != nil ? warning : (dirty ? ink : secondary))
                .lineLimit(2)
                .help(error ?? "更改排除应用后，点保存规则以生效")
            Spacer(minLength: 4)
            Button("恢复默认") { draft.resetExcludedApps(in: store) }
                .buttonStyle(FolioButtonStyle(prominence: .secondary))
                .help("立即恢复默认排除规则，替换当前列表")
                .accessibilityLabel("恢复默认排除规则")
                .accessibilityHint("立即替换当前列表")
            Button("保存规则") { draft.saveExcludedApps(into: store) }
                .buttonStyle(FolioButtonStyle(prominence: dirty ? .primary : .secondary))
                .disabled(!dirty)
                .accessibilityLabel("保存排除规则")
                .background(InspectorFrameReader(name: "ClipFlowSettings.saveRules"))
        }
    }

    private var syncSettings: some View {
        VStack(alignment: .leading, spacing: ClipFlowLayout.space12) {
            SettingsListGroup(title: "文稿目录同步", symbol: "folder") {
                SettingsListRow(
                    title: SharedSettingsCopy.syncPlainHistory,
                    detail: store.iCloudSyncPhase == .disabled ? nil : "将纯文本、图片和可同步片段写入“文稿/ClipFlow”"
                ) {
                    settingsToggle(SharedSettingsCopy.syncPlainHistory, isOn: Binding(
                        get: { store.iCloudSyncEnabled }, set: { store.setICloudSyncEnabled($0) }))
                }
                rowDivider
                VStack(alignment: .leading, spacing: ClipFlowLayout.space8) {
                    HStack {
                        Text("同步状态").font(.system(size: ClipFlowType.cardTitle, weight: .medium))
                        Spacer(minLength: 8)
                        Text(store.iCloudSyncStatusValue)
                            .font(.system(size: ClipFlowType.body, weight: .semibold))
                            .foregroundStyle(store.iCloudSyncTint(for: colorScheme))
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("同步状态：\(store.iCloudSyncStatusValue)")
                    let detail = store.iCloudSyncDetail
                    Text(QuotedCopy.keepingQuotesIntact(detail))
                        .font(.system(size: ClipFlowType.body))
                        .lineSpacing(3)
                        .foregroundStyle(secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityLabel(detail)
                }
                .padding(.horizontal, SettingsMetrics.rowInset)
                .padding(.vertical, ClipFlowLayout.space12)
            }
            Label("受保护记录和敏感片段只保存在这台 Mac 上", systemImage: "lock.shield")
                .font(.system(size: ClipFlowType.meta, weight: .medium))
                .foregroundStyle(ink)
                .padding(.horizontal, SettingsMetrics.rowInset)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var rowDivider: some View {
        FolioTheme.hairline(for: colorScheme)
            .frame(height: 0.5)
            .padding(.horizontal, SettingsMetrics.rowInset)
            .accessibilityHidden(true)
    }
}

private enum SettingsMetrics {
    static let rowInset = ClipFlowLayout.space16
    static let groupGap: CGFloat = 20
    static let controlWidth: CGFloat = 216
}

private struct SettingsListGroup<Content: View>: View {
    let title: String
    let symbol: String
    @Environment(\.colorScheme) private var colorScheme
    @ViewBuilder var content: Content

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: ClipFlowLayout.rowRadius, style: .continuous)
        VStack(alignment: .leading, spacing: ClipFlowLayout.space8) {
            HStack(spacing: ClipFlowLayout.space4) {
                Image(systemName: symbol)
                    .font(.system(size: ClipFlowType.meta, weight: .medium))
                    .frame(width: 12)
                    .accessibilityHidden(true)
                Text(title)
                    .font(.system(size: ClipFlowType.cardTitle, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
            }
            .foregroundStyle(FolioTheme.sageAccent(for: colorScheme))
            VStack(spacing: 0) { content }
                .background(FolioTheme.paperWash(FolioTheme.sageAccent(for: colorScheme)).opacity(0.36), in: shape)
                .background(shape.fill(FolioTheme.deckCardFill(depth: 0, for: colorScheme))
                    .shadow(color: .black.opacity(colorScheme == .dark ? 0.14 : 0.045), radius: 3, y: 2))
                .overlay(shape.strokeBorder(FolioTheme.paperEdge(for: colorScheme), lineWidth: 0.8)
                    .allowsHitTesting(false))
        }
    }
}

private struct SettingsListRow<Control: View>: View {
    let title: String
    var detail: String? = nil
    @Environment(\.colorScheme) private var colorScheme
    @ViewBuilder var control: Control
    var body: some View {
        HStack(spacing: ClipFlowLayout.space16) {
            VStack(alignment: .leading, spacing: ClipFlowLayout.space4) {
                Text(title).font(.system(size: ClipFlowType.cardTitle, weight: .medium))
                if let detail {
                    Text(QuotedCopy.keepingQuotesIntact(detail)).font(.system(size: ClipFlowType.meta))
                        .foregroundStyle(ClipFlowPalette.secondaryText(for: colorScheme))
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityLabel(detail)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            control
        }
        .padding(.horizontal, SettingsMetrics.rowInset)
        .padding(.vertical, ClipFlowLayout.space8)
        .frame(minHeight: 54)
    }
}

private struct HistoryLimitControl: View {
    let selection: Int
    let onSelect: (Int) -> Void

    var body: some View {
        ClipFlowPillPicker(
            options: HistoryRetention.choices,
            selection: Binding(get: { selection }, set: { onSelect($0) }),
            accessibilityTitle: "历史保留条数",
            width: SettingsMetrics.controlWidth,
            title: { "\($0)" },
            help: { "保留 \($0) 条" },
            optionAccessibilityLabel: { "\($0) 条" },
            accessibilityIdentifier: { "history-limit-\($0)" }
        )
    }
}

private struct AppearanceModeControl: View {
    @Binding var selection: ClipFlowAppearance

    var body: some View {
        ClipFlowPillPicker(
            options: Array(ClipFlowAppearance.allCases),
            selection: $selection,
            accessibilityTitle: "外观模式",
            width: SettingsMetrics.controlWidth,
            title: \.title,
            icon: { $0 == .system ? nil : $0.icon },
            help: \.title,
            optionAccessibilityLabel: \.title
        )
    }
}

private struct LibraryViewModeControl: View {
    @Binding var selection: LibraryViewMode

    var body: some View {
        ClipFlowPillPicker(
            options: Array(LibraryViewMode.allCases),
            selection: $selection,
            accessibilityTitle: "默认历史视图",
            width: SettingsMetrics.controlWidth,
            title: \.label,
            icon: { $0.icon },
            optionAccessibilityLabel: { "\($0.label)视图" }
        )
    }
}

private func settingsToggle(_ title: String, isOn: Binding<Bool>) -> some View {
    Toggle(title, isOn: isOn)
        .labelsHidden()
        .toggleStyle(FolioSwitchToggleStyle())
        .accessibilityLabel(title)
}
