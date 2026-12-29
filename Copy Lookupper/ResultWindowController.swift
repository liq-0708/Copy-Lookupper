//
//  ResultWindowController.swift
//  Copy Lookupper
//
//  Created by skylar on 03/03/2026.
//

import AppKit
import Combine
import SwiftUI
import Translation

/// An invisible window that clicks pass through. It gives a system popover a place on the screen to point at.
final class BorderlessWindow: NSWindow {
    override var canBecomeKey: Bool { true }

    /// Esc, if the popover does not handle it itself.
    override func cancelOperation(_ sender: Any?) {
        Task { try await WindowManager.shared.dismiss() }
    }

    static func overlay() -> BorderlessWindow {
        let window = BorderlessWindow(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: false)
        window.backgroundColor = .clear
        window.isOpaque = false
        window.hasShadow = false
        window.ignoresMouseEvents = true
        window.isReleasedWhenClosed = false
        window.level = .floating
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        return window
    }
}

final class TranslationState: ObservableObject {
    @Published var isPresented = false
    @Published var text = ""
}

struct TranslationHostView: View {
    @ObservedObject var state: TranslationState

    var body: some View {
        // Below the selection, so that the original stays readable next to its translation.
        Color.clear.translationPresentation(isPresented: $state.isPresented, text: state.text, arrowEdge: .bottom)
    }
}

/// Shows the system's own dictionary and translation popovers next to text that is in another app.
final class WindowManager {
    static let shared = WindowManager()

    let highlightWindow = BorderlessWindow.overlay()
    private let dictionaryWindow = BorderlessWindow.overlay()
    private let translationWindow = BorderlessWindow.overlay()
    private let translationState = TranslationState()

    private var session: Task<Void, Error>?
    private var windowsWithoutPopover: Set<Int> = []
    private var previousApp: NSRunningApplication?

    private init() {
        let highlight = NSView()
        highlight.wantsLayer = true
        highlight.layer?.backgroundColor = NSColor.systemYellow.withAlphaComponent(0.4).cgColor
        highlight.layer?.cornerRadius = 4
        highlight.layer?.cornerCurve = .continuous
        highlightWindow.contentView = highlight
        highlightWindow.alphaValue = 0

        let hostingView = NSHostingView(rootView: TranslationHostView(state: translationState))
        hostingView.sizingOptions = []
        translationWindow.contentView = hostingView
    }

    func showDictionary(for word: ScreenWord) {
        highlightWindow.setFrame(word.frame, display: true)
        highlightWindow.orderFrontRegardless()
        fadeHighlight(to: 1)

        // The system draws the word once more, in a highlight of its own. That has to cover the original exactly.
        let margin: CGFloat = 40
        let font = font(fitting: word)
        let term = NSAttributedString(string: word.text, attributes: [.font: font, .foregroundColor: NSColor.black])
        let baseline = NSPoint(x: margin, y: margin + (word.frame.height - font.ascender - font.descender) / 2)
        dictionaryWindow.setFrame(word.frame.insetBy(dx: -margin, dy: -margin), display: true)
        present(in: dictionaryWindow) { [dictionaryWindow] in
            dictionaryWindow.contentView?.showDefinition(for: term, at: baseline)
        }
    }

    func showTranslation(of selection: SelectedText) {
        fadeHighlight(to: 0)
        translationState.text = selection.string
        translationWindow.setFrame(anchor(for: selection), display: true)
        present(in: translationWindow) { [translationState] in
            translationState.isPresented = true
        }
    }

    /// Closes the popover that is open, if any, so that the app behind it has the keyboard again.
    func dismiss() async throws {
        translationState.isPresented = false
        try await returnFocus()
        try await wait(upTo: 0.5) { self.session == nil }
    }

    // MARK: - Popovers

    /// Shows a popover from `window`, and cleans up once the user has closed it.
    private func present(in window: NSWindow, showPopover: @escaping () -> Void) {
        let isReplacing = session != nil
        if !isReplacing { windowsWithoutPopover = visibleWindows }
        session?.cancel()
        translationState.isPresented = false
        if let app = NSWorkspace.shared.frontmostApplication, app != .current { previousApp = app }

        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)

        session = Task {
            // A popover that comes up before the app is active disappears again as soon as it is.
            let becameActive = try await wait(upTo: 0.2) { NSApp.isActive }
            try await Task.sleep(for: .milliseconds(50))
            showPopover()
            // While the popover before it is still closing, there is no telling the two apart.
            if isReplacing { try await Task.sleep(for: .milliseconds(600)) }

            if try await wait(upTo: 3, until: { self.isPopoverOpen }) {
                // Its window may be replaced once more while it loads.
                try await Task.sleep(for: .milliseconds(300))
                try await wait { !self.isPopoverOpen || (becameActive && !NSApp.isActive) }
                fadeHighlight(to: 0)
                try await wait { !self.isPopoverOpen }
                window.orderOut(nil)
                try await returnFocus()
            } else {
                fadeHighlight(to: 0)
            }
            session = nil
        }
    }

    /// Gives the keyboard back to the app that the user was in, if this one still has it.
    private func returnFocus() async throws {
        // After a click, the app that was clicked comes forward by itself, which can take a moment.
        let sinceClick = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .leftMouseDown)
        let sinceKey = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .keyDown)
        if sinceClick < sinceKey { try await wait(upTo: 0.5) { !NSApp.isActive } }

        guard NSApp.isActive, let previousApp else { return }
        NSApp.yieldActivation(to: previousApp)
        previousApp.activate()
        try await wait(upTo: 0.5) { !NSApp.isActive }
    }

    /// Neither popover reports that it was closed, but while one is open the app has a large window more.
    private var isPopoverOpen: Bool { !visibleWindows.isSubset(of: windowsWithoutPopover) }

    private var visibleWindows: Set<Int> {
        // Small ones come and go on their own, such as that of the menu bar icon when a display is connected.
        Set(NSApp.windows.filter { $0.isVisible && $0.frame.height > 60 && !($0 is BorderlessWindow) }.map(\.windowNumber))
    }

    // MARK: - Appearance

    private func fadeHighlight(to alpha: CGFloat) {
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.15
            highlightWindow.animator().alphaValue = alpha
        }
    }

    private func font(fitting word: ScreenWord) -> NSFont {
        let height = word.frame.height
        var size = height * 0.8
        // The system font is spaced differently at every size, so the second round corrects the first.
        for _ in 1...2 {
            let width = NSAttributedString(string: word.text, attributes: [.font: NSFont.systemFont(ofSize: size)]).size().width
            if width > 0 { size *= word.frame.width / width }
        }
        return .systemFont(ofSize: min(max(size, height * 0.5), height * 1.2))
    }

    /// The selection itself, unless its place is unknown or it is so large that a popover would not fit beside it. Then, the pointer.
    private func anchor(for selection: SelectedText) -> NSRect {
        if let frame = selection.frame, let screen = NSScreen.screens.first(where: { $0.frame.intersects(frame) }) {
            let visible = frame.intersection(screen.visibleFrame)
            if visible.width >= 2, visible.height >= 4, visible.height < screen.visibleFrame.height / 2 { return visible }
        }
        // As tall as a line of text, which keeps the popover from covering the one the pointer is on.
        let pointer = NSEvent.mouseLocation
        return NSRect(x: pointer.x - 1, y: pointer.y - 10, width: 2, height: 20)
    }
}
