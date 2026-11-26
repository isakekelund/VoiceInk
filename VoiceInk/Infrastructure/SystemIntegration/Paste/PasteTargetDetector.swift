import AppKit
import ApplicationServices
import Foundation
import os

/// Decides, right before a paste, whether the frontmost app clearly has no text field focused.
/// It is deliberately conservative: anything uncertain counts as "may accept text" so the
/// normal paste still happens. Only a confident "no text field" skips the paste.
enum PasteTargetDetector {
    enum Target: Equatable {
        case mayAcceptText
        case noTextField(reason: String)
    }

    static let settingsKey = "copyWhenNoTextField"

    private static let logger = Logger(subsystem: "com.prakashjoshipax.voiceink", category: "PasteTargetDetector")
    private static let messagingTimeout: Float = 0.05

    /// Roles that never take typed text themselves. AXWindow is left out on purpose:
    /// apps that draw their own text boxes can report only their window while typing.
    private static let nonTextRoles: Set<String> = [
        kAXListRole, kAXTableRole, kAXOutlineRole, kAXBrowserRole,
        kAXRowRole, kAXCellRole, kAXColumnRole, kAXButtonRole, kAXImageRole,
        kAXScrollAreaRole, kAXSplitGroupRole, kAXToolbarRole, kAXRadioButtonRole,
        kAXCheckBoxRole, kAXMenuItemRole, kAXMenuButtonRole, kAXPopUpButtonRole,
        kAXStaticTextRole, kAXTabGroupRole, kAXSliderRole, kAXDisclosureTriangleRole,
        "AXCollection", "AXLink", "AXSplitter",
    ]

    /// Web browsers expose page content unevenly, so their focus is never trusted.
    private static let webBrowserBundleIDs: Set<String> = [
        "com.google.Chrome", "com.google.Chrome.beta", "com.google.Chrome.canary",
        "company.thebrowser.Browser", "company.thebrowser.dia", "com.brave.Browser",
        "com.microsoft.edgemac", "com.vivaldi.Vivaldi", "com.operasoftware.Opera",
        "org.chromium.Chromium", "org.mozilla.firefox", "app.zen-browser.zen",
        "com.apple.Safari", "com.apple.SafariTechnologyPreview",
    ]

    static var isEnabled: Bool {
        UserDefaults.standard.bool(forKey: settingsKey)
    }

    @MainActor
    static func currentTarget() -> Target {
        guard AXIsProcessTrusted() else { return .mayAcceptText }
        guard let app = NSWorkspace.shared.frontmostApplication else { return .mayAcceptText }
        if app.processIdentifier == ProcessInfo.processInfo.processIdentifier { return .mayAcceptText }
        if isWebBasedApp(app) { return .mayAcceptText }

        let appElement = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(appElement, messagingTimeout)
        let read = AccessibilityFocusReader.focusedElement(in: appElement)

        guard let element = read.element else {
            // The app answered that nothing is focused. Trust that only when it also reports an
            // active window; some apps (like WhatsApp) report neither, even while typing.
            // Timeouts and other errors stay uncertain.
            if read.error == .noValue, hasFocusedWindow(appElement) {
                return .noTextField(reason: "nothing-focused")
            }
            return .mayAcceptText
        }
        AXUIElementSetMessagingTimeout(element, messagingTimeout)

        let role = AccessibilityFocusReader.stringAttribute(kAXRoleAttribute as CFString, from: element)
        if AccessibilityFocusReader.editableState(of: element, role: role) == true { return .mayAcceptText }
        if hasTextSelection(element) { return .mayAcceptText }
        if let role, nonTextRoles.contains(role) {
            return .noTextField(reason: "role=\(role)")
        }
        return .mayAcceptText
    }

    private static func hasFocusedWindow(_ appElement: AXUIElement) -> Bool {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(appElement, kAXFocusedWindowAttribute as CFString, &value) == .success
            && value != nil
    }

    private static func hasTextSelection(_ element: AXUIElement) -> Bool {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, &value) == .success
            && value != nil
    }

    private static func isWebBasedApp(_ app: NSRunningApplication) -> Bool {
        if let bundleID = app.bundleIdentifier, webBrowserBundleIDs.contains(bundleID) { return true }
        guard let bundleURL = app.bundleURL else { return false }
        let frameworks = bundleURL.appendingPathComponent("Contents/Frameworks")
        let markers = ["Electron Framework.framework", "Chromium Embedded Framework.framework"]
        return markers.contains { FileManager.default.fileExists(atPath: frameworks.appendingPathComponent($0).path) }
    }

    static func log(_ target: Target, appIdentifier: String, sessionID: String) {
        if case .noTextField(let reason) = target {
            logger.notice(
                "No text field id=\(sessionID, privacy: .public) app=\(appIdentifier, privacy: .public) reason=\(reason, privacy: .public)"
            )
        }
    }
}
