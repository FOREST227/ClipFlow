import AppKit
import Darwin
import SwiftUI
import Combine

@main
struct ClipFlowApp {
    @MainActor
    static func main() {
        if CommandLine.arguments.dropFirst().contains("--verify-renderer") {
            if let error = DetailTextDocument.rendererVerificationError() {
                let message = error + "\n"
                message.withCString { _ = fputs($0, stderr) }
                exit(EXIT_FAILURE)
            }
            print("Renderer resources verified for plain text, code, and markdown.")
            exit(EXIT_SUCCESS)
        }
        let application = NSApplication.shared
        let delegate = ClipFlowAppDelegate()
        application.setActivationPolicy(.accessory)
        application.delegate = delegate
        withExtendedLifetime(delegate) {
            application.run()
        }
    }
}

@MainActor
final class ClipFlowAppDelegate: NSObject, NSApplicationDelegate {
    private let store: ClipFlowStore
    private var statusBarController: StatusBarController?
    private var appearanceSubscription: AnyCancellable?
    private let appearanceTransition = AppearanceTransition()
    private var mainWindowController: MainWindowController?

    init(store: ClipFlowStore = .shared) {
        self.store = store
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Native windows, popovers and every NSHostingView inherit this override.
        // nil removes it so future macOS appearance changes propagate normally.
        appearanceSubscription = ClipFlowStore.shared.$appearanceMode.sink { [weak self] mode in
            self?.appearanceTransition.apply(mode)
        }
        configureMainMenu()
        ClipFlowRuntime.shared.start()
        statusBarController = StatusBarController(store: ClipFlowStore.shared)
        AppNavigationCenter.shared.openLibraryWindow = { [weak self] in
            self?.showLibraryWindow()
        }
        AppNavigationCenter.shared.openSettingsWindow = { [weak self] in
            self?.showSettingsWindow()
        }
        if store.initialSetupPending { showSettingsWindow() }
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        if store.startupPermissionReport != nil { store.rerunPermissionCheck() }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        // Launching again keeps the menu-bar utility quiet; navigation is explicit.
        return false
    }

    func applicationShouldSaveApplicationState(_ app: NSApplication, coder: NSCoder) -> Bool { false }
    func applicationShouldRestoreApplicationState(_ app: NSApplication, coder: NSCoder) -> Bool { false }

    func applicationWillTerminate(_ notification: Notification) {
        store.flushPendingPersistence()
    }

    @objc private func openLibraryFromMenu(_ sender: Any?) {
        AppNavigationCenter.shared.openLibrary()
    }

    @objc func focusLibrarySearchFromMenu(_ sender: Any?) {
        showLibraryWindow()
    }

    @objc private func openSettingsFromMenu(_ sender: Any?) {
        AppNavigationCenter.shared.openSettings()
    }

    func configureMainMenu() {
        let menuBar = NSMenu()
        func addMenu(_ title: String) -> NSMenu {
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            let menu = NSMenu(title: title)
            item.submenu = menu
            menuBar.addItem(item)
            return menu
        }
        let applicationMenu = addMenu("ClipFlow")
        applicationMenu.addItem(withTitle: "关于 ClipFlow 剪流", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        applicationMenu.addItem(.separator())
        let settingsItem = applicationMenu.addItem(withTitle: "设置…", action: #selector(openSettingsFromMenu(_:)), keyEquivalent: ",")
        settingsItem.target = self
        let historyItem = applicationMenu.addItem(withTitle: "打开剪贴历史", action: #selector(openLibraryFromMenu(_:)), keyEquivalent: "")
        historyItem.target = self
        applicationMenu.addItem(.separator())
        let servicesItem = NSMenuItem(title: "服务", action: nil, keyEquivalent: "")
        let servicesMenu = NSMenu(title: "服务")
        servicesItem.submenu = servicesMenu
        applicationMenu.addItem(servicesItem)
        NSApp.servicesMenu = servicesMenu
        applicationMenu.addItem(.separator())
        applicationMenu.addItem(withTitle: "隐藏 ClipFlow", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        let hideOthers = applicationMenu.addItem(withTitle: "隐藏其他", action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
        hideOthers.keyEquivalentModifierMask = [.command, .option]
        applicationMenu.addItem(withTitle: "显示全部", action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
        applicationMenu.addItem(.separator())
        applicationMenu.addItem(withTitle: "退出 ClipFlow", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")

        let editMenu = addMenu("编辑")
        editMenu.addItem(withTitle: "撤销", action: Selector(("undo:")), keyEquivalent: "z")
        let redo = editMenu.addItem(withTitle: "重做", action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        editMenu.addItem(.separator())
        for (title, action, key) in [("剪切", "cut:", "x"), ("复制", "copy:", "c"), ("粘贴", "paste:", "v"), ("全选", "selectAll:", "a")] {
            editMenu.addItem(withTitle: title, action: Selector(action), keyEquivalent: key)
        }
        editMenu.addItem(.separator())
        editMenu.addItem(LibrarySearchFocus.menuItem(target: self, action: #selector(focusLibrarySearchFromMenu(_:))))

        let windowMenu = addMenu("窗口")
        let libraryItem = windowMenu.addItem(withTitle: "打开剪贴历史", action: #selector(openLibraryFromMenu(_:)), keyEquivalent: "")
        libraryItem.target = self
        windowMenu.addItem(.separator())
        windowMenu.addItem(withTitle: "关闭窗口", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windowMenu.addItem(withTitle: "最小化", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowMenu.addItem(withTitle: "缩放", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        windowMenu.addItem(withTitle: "全部前置", action: #selector(NSApplication.arrangeInFront(_:)), keyEquivalent: "")
        NSApp.windowsMenu = windowMenu
        NSApp.mainMenu = menuBar
    }

    @MainActor
    private func showMainWindow(page: MainWindowPage) {
        if mainWindowController == nil {
            mainWindowController = MainWindowController(store: ClipFlowStore.shared,
                locale: Locale(identifier: "zh-Hans"), initialPage: page)
        }
        mainWindowController?.show(page: page)
    }

    @MainActor
    private func showLibraryWindow() {
        showMainWindow(page: .history)
    }

    @MainActor
    private func showSettingsWindow() {
        showMainWindow(page: .settings)
    }
}
