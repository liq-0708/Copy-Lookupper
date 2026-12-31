//
//  AppState.swift
//  Copy Lookupper
//
//  Created by skylar on 03/03/2026.
//

import AppKit
import ApplicationServices
import Combine
import KeyboardShortcuts

extension KeyboardShortcuts.Name {
    static let captureShortcut = Self("captureShortcut", default: .init(.e, modifiers: [.command, .shift]))
    static let translateShortcut = Self("translateShortcut", default: .init(.t, modifiers: [.command, .shift]))
}

/// Carries out the two shortcuts.
final class AppState: ObservableObject {
    private var isBusy = false

    init() {
        KeyboardShortcuts.onKeyDown(for: .captureShortcut) { [weak self] in
            self?.perform { await Self.lookUpWordUnderPointer() }
        }
        KeyboardShortcuts.onKeyDown(for: .translateShortcut) { [weak self] in
            self?.perform { await Self.translateSelection() }
        }
    }

    /// Runs `action`, unless the previous one is still being worked on. An action returns whether the shortcut was of any use.
    private func perform(_ action: @escaping () async -> Bool) {
        guard !isBusy else { return }
        isBusy = true
        // macOS slows down apps that have been idle in the background, but now the user is waiting for this one.
        let activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason: "Shortcut")
        Task {
            if await !action() { NSSound.beep() }
            ProcessInfo.processInfo.endActivity(activity)
            isBusy = false
        }
    }

    private static func lookUpWordUnderPointer() async -> Bool {
        guard Permission.screenRecording() else { return true }
        let windows = WindowManager.shared
        do {
            if let word = try await ScreenReader.word(at: NSEvent.mouseLocation, behind: windows.highlightWindow) {
                windows.showDictionary(for: word)
                return true
            }
        } catch {
            return false
        }
        try? await windows.dismiss()
        return await passOn(.captureShortcut)
    }

    private static func translateSelection() async -> Bool {
        guard Permission.accessibility() else { return true }
        // While a popover is open, this app is in front of the one that has the selection.
        try? await WindowManager.shared.dismiss()
        guard let selection = await SelectedText.read() else { return await passOn(.translateShortcut) }
        WindowManager.shared.showTranslation(of: selection)
        return true
    }

    /// Lets the frontmost app have a shortcut that is of no use here. In browsers, ⇧⌘T reopens the last closed tab.
    /// Returns whether that was possible.
    private static func passOn(_ name: KeyboardShortcuts.Name) async -> Bool {
        guard Permission.canPressKeys, let shortcut = KeyboardShortcuts.getShortcut(for: name) else { return false }
        let key = CGKeyCode(shortcut.carbonKeyCode)
        // If the key was still held down, it would repeat in the other app.
        _ = try? await wait(upTo: 1) { !CGEventSource.keyState(.combinedSessionState, key: key) }
        // Otherwise the key would come straight back.
        KeyboardShortcuts.disable(name)
        CGEvent.press(key, with: CGEventFlags(rawValue: UInt64(shortcut.modifiers.rawValue)))
        try? await Task.sleep(for: .milliseconds(100))
        KeyboardShortcuts.enable(name)
        return true
    }
}

/// Each function returns whether the app has the permission. If not, it shows the user where to give it.
enum Permission {
    static func screenRecording() -> Bool {
        if CGPreflightScreenCaptureAccess() { return true }
        CGRequestScreenCaptureAccess()

        // macOS shows its alert only once. From then on, open the settings instead of doing nothing.
        let hasAsked = "hasAskedForScreenRecording"
        let settings = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")
        if UserDefaults.standard.bool(forKey: hasAsked), let settings { NSWorkspace.shared.open(settings) }
        UserDefaults.standard.set(true, forKey: hasAsked)
        return false
    }

    static var canPressKeys: Bool { AXIsProcessTrusted() || CGPreflightPostEventAccess() }

    static func accessibility() -> Bool {
        if canPressKeys { return true }
        // This alert has a button that opens the settings.
        return AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
    }
}

/// Checks `condition` at short intervals. Returns whether it came true within `seconds`. Throws when the task is cancelled.
@discardableResult
func wait(upTo seconds: TimeInterval = .infinity, until condition: () -> Bool) async throws -> Bool {
    let deadline = ProcessInfo.processInfo.systemUptime + seconds
    while !condition() {
        guard ProcessInfo.processInfo.systemUptime < deadline else { return false }
        try await Task.sleep(for: .milliseconds(20))
    }
    return true
}
