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

    /// Runs `action`, unless the previous one is still being worked on. An action returns whether it found any text.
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
        guard let word = try? await ScreenReader.word(at: NSEvent.mouseLocation, behind: windows.highlightWindow) else { return false }
        windows.showDictionary(for: word)
        return true
    }

    private static func translateSelection() async -> Bool {
        guard Permission.accessibility() else { return true }
        // While a popover is open, this app is in front of the one that has the selection.
        try? await WindowManager.shared.dismiss()
        guard let selection = await SelectedText.read() else { return false }
        WindowManager.shared.showTranslation(of: selection)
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

    static func accessibility() -> Bool {
        if AXIsProcessTrusted() || CGPreflightPostEventAccess() { return true }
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
