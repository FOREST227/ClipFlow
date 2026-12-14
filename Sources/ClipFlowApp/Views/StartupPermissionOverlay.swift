import SwiftUI

struct StartupPermissionOverlay: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduced
    @ObservedObject var store: ClipFlowStore
    let report: ClipFlowPermissionReport
    let palette: ClipFlowPalette

    private var secondary: Color { ClipFlowPalette.secondaryText(for: colorScheme) }
    private var accent: Color { FolioTheme.sageAccent(for: colorScheme) }
    private var busy: Bool { store.permissionBusy != nil || store.unlockingItemID != nil }

    var body: some View {
        FrostedPanel(palette: palette) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 12) {
                    Image(systemName: "lock.shield.fill")
                        .font(.system(size: 25)).foregroundStyle(accent)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(report.title).font(.system(size: 19, weight: .semibold))
                            .accessibilityAddTraits(.isHeader)
                        Text(report.message).font(.system(size: 12)).foregroundStyle(secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Divider()
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(report.items) { item in
                            if item.feature == .excel {
                                Text("可选功能").font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(secondary).padding(.top, 12)
                            }
                            row(item)
                            if item.feature != .login { Divider().padding(.leading, 44) }
                        }
                    }
                    .padding(.trailing, 5)
                }
                .frame(maxHeight: 430)
                Label(store.vault?.ready == true
                      ? "新私密文本已加密。旧记录请右键单独导入，系统可能询问授权。"
                      : "未启用加密时，新私密文本退出后不保留。旧记录不会自动读取。",
                      systemImage: "info.circle")
                    .font(.system(size: 11)).foregroundStyle(secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 12) {
                    Button("重新检测") { store.rerunPermissionCheck() }
                        .buttonStyle(.borderless).disabled(busy)
                    Spacer()
                    if store.initialSetupPending {
                        Text("稍后可在设置中修改").font(.system(size: 11)).foregroundStyle(secondary)
                    }
                    Button(store.initialSetupPending ? "开始使用" : "完成") {
                        store.dismissStartupPermissionReport()
                    }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(FolioButtonStyle(prominence: .primary, height: 32,
                                                 horizontalPadding: 16, cornerRadius: 9))
                    .disabled(busy)
                }
            }
            .padding(4)
        }
        .frame(maxWidth: 550, maxHeight: 610)
        .accessibilityAddTraits(.isModal)
    }

    private func row(_ item: ClipFlowPermissionItem) -> some View {
        let active = item.feature == store.permissionBusy && item.feature != nil
        return HStack(alignment: .center, spacing: 11) {
            Image(systemName: item.icon)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(accent).frame(width: 33, height: 33)
                .background(accent.opacity(0.10), in: RoundedRectangle(cornerRadius: 10))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(item.title).font(.system(size: 14, weight: .semibold))
                Text(item.detail).font(.system(size: 12)).foregroundStyle(secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if active {
                ProgressView().controlSize(.small).frame(width: 80)
            } else if item.feature == .clipboard && item.status == .granted {
                Toggle("记录剪贴板", isOn: SharedSettingsCopy.recording(isPaused: $store.capturePaused))
                    .labelsHidden().toggleStyle(.switch).tint(accent)
                    .disabled(busy)
                    .onChangeBackward(of: store.capturePaused) { store.rebuildPermissionCenter() }
            } else if let title = item.actionTitle, let feature = item.feature {
                Button(title) { store.requestPermission(feature) }
                    .buttonStyle(.bordered)
                    .tint(accent).disabled(busy)
                    .accessibilityLabel("\(item.title)，\(title)")
                    .frame(minWidth: 80)
            } else {
                Label(item.status == .granted ? "已启用" : item.status.label,
                      systemImage: item.status == .granted ? "checkmark.circle.fill" : "info.circle")
                    .font(.system(size: 12, weight: .medium)).foregroundStyle(accent)
                    .frame(minWidth: 80)
            }
        }
        .padding(.vertical, 9)
        .animation(reduced ? nil : ClipFlowMotion.fade, value: active)
        .accessibilityElement(children: .contain)
    }
}
