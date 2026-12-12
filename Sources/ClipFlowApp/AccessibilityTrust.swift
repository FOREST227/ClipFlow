import AppKit
import ApplicationServices

/// Reads Accessibility trust and, only when asked, shows the system prompt.
@MainActor
protocol AccessibilityTrustChecking: AnyObject {
    func isTrusted(prompt: Bool) -> Bool
}

/// System Accessibility trust, plus the Privacy & Security pane that grants it.
@MainActor
final class AccessibilityTrust: AccessibilityTrustChecking {
    static let system = AccessibilityTrust()

    private let check: @MainActor (Bool) -> Bool

    init(check: @MainActor @escaping (Bool) -> Bool = AccessibilityTrust.systemCheck) {
        self.check = check
    }

    func isTrusted(prompt: Bool) -> Bool {
        check(prompt)
    }

    /// `prompt` asks macOS to present the Accessibility alert. A silent check never does.
    static func systemCheck(prompt: Bool) -> Bool {
        guard prompt else { return AXIsProcessTrusted() }
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        return AXIsProcessTrustedWithOptions(options)
    }

    /// Privacy & Security → Accessibility, newest settings URL first.
    static func settingsURLs() -> [URL] {
        let candidates = if #available(macOS 13, *) {
            [
                "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_Accessibility",
                "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
            ]
        } else {
            [
                "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
            ]
        }
        return candidates.compactMap { URL(string: $0) }
    }

    /// Opens System Settings (or System Preferences) at Privacy & Security → Accessibility.
    @discardableResult
    static func openSystemSettings(opener: (URL) -> Bool = { NSWorkspace.shared.open($0) }) -> Bool {
        for url in settingsURLs() where opener(url) {
            return true
        }
        return false
    }
}

/// System boundaries for one paste request. The clock and target are injected in tests.
@MainActor
struct PasteDelivery {
    var activate: (NSRunningApplication) -> Bool
    var schedule: (@escaping @MainActor @Sendable () -> Void) -> Void
    var isFrontmost: (NSRunningApplication) -> Bool
    var send: (NSRunningApplication) -> Bool
    var defaultTarget: () -> NSRunningApplication? = { nil }

    // Compare opaque window identities only. Do not read window titles or text.
    var focusedWindow: (NSRunningApplication) -> CFTypeRef? = { _ in nil }

    static let live = PasteDelivery(
        activate: { target in
            guard !target.isTerminated, target.processIdentifier > 0,
                  target != NSRunningApplication.current else { return false }
            if target.isActive { return true }
            guard NSWorkspace.shared.frontmostApplication == NSRunningApplication.current else { return false }
            return target.activate(options: [])
        },
        schedule: { action in
            DispatchQueue.main.asyncAfter(deadline: .now() + ClipFlowMotion.pasteActivationDelay, execute: action)
        },
        isFrontmost: { target in
            !target.isTerminated && target.isActive && NSWorkspace.shared.frontmostApplication == target
        },
        send: { target in
            let source = CGEventSource(stateID: .hidSystemState)
            let keyCodeV: CGKeyCode = 9
            guard let down = CGEvent(keyboardEventSource: source, virtualKey: keyCodeV, keyDown: true),
                  let up = CGEvent(keyboardEventSource: source, virtualKey: keyCodeV, keyDown: false),
                  !target.isTerminated else { return false }
            down.flags = .maskCommand
            up.flags = .maskCommand
            // Never deliver to an unrelated process if focus changes after the final check.
            down.postToPid(target.processIdentifier)
            up.postToPid(target.processIdentifier)
            return true
        },
        focusedWindow: { target in
            guard !target.isTerminated, target.processIdentifier > 0 else { return nil }
            let app = AXUIElementCreateApplication(target.processIdentifier)
            AXUIElementSetMessagingTimeout(app, 0.05)
            var window: CFTypeRef?
            let result = AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &window)
            return result == .success ? window : nil
        }
    )
}
