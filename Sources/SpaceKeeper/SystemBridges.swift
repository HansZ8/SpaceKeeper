// ======================================================================
// SystemBridges.swift — small helpers that talk to macOS
// ======================================================================
//
//   DockPreferences  "Keep Spaces in a fixed order"   ← AppModel
//   Diagnostics      who signed the app (for the report) ← AppModel
//   SystemUI         opening Mission Control / System Settings ← views
//   A11y             the user's accessibility settings and
//                    VoiceOver announcements          ← used everywhere
// ======================================================================

import AppKit
import ApplicationServices
import Security
import CGSPrivate

// MARK: - Dock preference: "Automatically rearrange Spaces based on most recent use"

// The Dock keeps its settings in a preferences "domain" called
// com.apple.dock. The "mru-spaces" setting (most-recently-used Spaces) is
// the System Settings switch "Automatically rearrange Spaces based on most
// recent use". We read it directly, and change it with the `defaults`
// command, then restart the Dock so it takes effect.
enum DockPreferences {
    private static var domain: CFString { "com.apple.dock" as CFString }

    /// macOS default is `true` when the key is absent.
    static var autoRearrangeEnabled: Bool {
        CFPreferencesAppSynchronize(domain)
        return (CFPreferencesCopyAppValue("mru-spaces" as CFString, domain) as? Bool) ?? true
    }

    /// Writes the same setting as System Settings › Desktop & Dock, then restarts the Dock
    /// so it takes effect. Windows and Spaces are preserved; the Dock reappears in ~1s.
    static func setAutoRearrange(_ enabled: Bool) throws {
        try run("/usr/bin/defaults", ["write", "com.apple.dock", "mru-spaces", "-bool", enabled ? "true" : "false"])
        try run("/usr/bin/killall", ["Dock"])
    }

    private static func run(_ path: String, _ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw CommandError(command: ([path] + arguments).joined(separator: " "), status: process.terminationStatus)
        }
    }

    struct CommandError: LocalizedError {
        let command: String
        let status: Int32
        var errorDescription: String? { "“\(command)” failed (exit \(status))." }
    }
}

enum AccessibilityAccess {
    static var isTrusted: Bool { AXIsProcessTrusted() }

    static func requestTrust() {
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
    }

}
// MARK: - Diagnostics

// Information for the Diagnostics report. `signature` reveals whether the
// app is signed with a stable certificate (see build.sh) — if not, macOS
// forgets the Accessibility permission after every rebuild.
enum Diagnostics {
    /// Who signed the running app. Ad-hoc signatures change every build, which
    /// makes macOS forget the Accessibility permission.
    static var signature: String {
        var code: SecCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code else { return "unknown" }
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode else { return "unknown" }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: UInt32(kSecCSSigningInformation)), &info) == errSecSuccess,
              let dict = info as? [String: Any]
        else { return "unknown" }
        if let certificates = dict[kSecCodeInfoCertificates as String] as? [SecCertificate],
           let leaf = certificates.first,
           let name = SecCertificateCopySubjectSummary(leaf).map({ $0 as String }) {
            return name
        }
        return "ad-hoc (permission is lost on every rebuild)"
    }

    static var appPath: String { Bundle.main.bundlePath }
}

// MARK: - Opening system UI

// Shortcuts for opening Apple's own apps and Settings pages.
enum SystemUI {
    static func openMissionControl() {
        NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Mission Control.app"))
    }

    static func openKeyboardShortcuts() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }

    static func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }
}

// MARK: - Accessibility preferences & VoiceOver announcements

// Accessibility helpers. The first five properties read the user's
// choices in System Settings › Accessibility (Reduce Motion, Reduce
// Transparency, Increase Contrast, Differentiate Without Colour, VoiceOver).
// Overlays.swift and the views use them to adapt how things look and move.
// announce() makes VoiceOver speak a message — used for things that happen
// outside the panel, like switching Space or a pinned desktop moving.
/// The user's system-wide accessibility settings (System Settings › Accessibility),
/// and VoiceOver announcements for things that happen outside the panel.
enum A11y {
    static var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    static var reduceTransparency: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency }
    static var increaseContrast: Bool { NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast }
    static var differentiateWithoutColor: Bool { NSWorkspace.shared.accessibilityDisplayShouldDifferentiateWithoutColor }
    static var voiceOverRunning: Bool { NSWorkspace.shared.isVoiceOverEnabled }

    /// Asks VoiceOver (if running) to speak `text`.
    static func announce(_ text: String, important: Bool = false) {
        guard voiceOverRunning, !text.isEmpty else { return }
        let priority: NSAccessibilityPriorityLevel = important ? .high : .medium
        NSAccessibility.post(
            element: NSApp as Any,
            notification: .announcementRequested,
            userInfo: [
                NSAccessibility.NotificationUserInfoKey.announcement: text,
                NSAccessibility.NotificationUserInfoKey.priority: priority.rawValue,
            ]
        )
    }
}
