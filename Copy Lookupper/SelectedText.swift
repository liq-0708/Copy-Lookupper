//
//  SelectedText.swift
//  Copy Lookupper
//

import AppKit
import ApplicationServices
import Carbon.HIToolbox

/// The text selected in the frontmost app.
struct SelectedText {
    var string: String
    /// Where the selection is on the screen, if the app says so.
    var frame: NSRect?

    static func read() async -> SelectedText? {
        if let selection = reported() { return selection }
        // Browsers and some other apps do not report their selection, but they can all copy it.
        guard let string = await copied() else { return nil }
        return SelectedText(string: string)
    }

    private init?(string: String, frame: NSRect? = nil) {
        let string = Self.unwrapped(string)
        guard !string.isEmpty else { return nil }
        self.string = string
        self.frame = frame
    }

    // MARK: - Asking the app

    private static func reported() -> SelectedText? {
        let system = AXUIElementCreateSystemWide()
        // An app that is busy must not hold up this one for the default six seconds.
        AXUIElementSetMessagingTimeout(system, 0.3)
        guard
            let focused = value(kAXFocusedUIElementAttribute, of: system),
            CFGetTypeID(focused) == AXUIElementGetTypeID()
        else { return nil }
        let element = focused as! AXUIElement

        if let string = value(kAXSelectedTextAttribute, of: element) as? String {
            let range = value(kAXSelectedTextRangeAttribute, of: element)
            let bounds = range.flatMap { value(kAXBoundsForRangeParameterizedAttribute, of: element, for: $0) }
            if let selection = SelectedText(string: string, frame: frame(bounds)) { return selection }
        }
        // Web pages in Safari and other WebKit views describe their selection this way instead.
        if let range = value("AXSelectedTextMarkerRange", of: element),
           let string = value("AXStringForTextMarkerRange", of: element, for: range) as? String {
            let bounds = value("AXBoundsForTextMarkerRange", of: element, for: range)
            return SelectedText(string: string, frame: frame(bounds))
        }
        return nil
    }

    private static func value(_ attribute: String, of element: AXUIElement) -> CFTypeRef? {
        var value: CFTypeRef?
        let error = AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
        return error == .success ? value : nil
    }

    private static func value(_ attribute: String, of element: AXUIElement, for parameter: CFTypeRef) -> CFTypeRef? {
        var value: CFTypeRef?
        let error = AXUIElementCopyParameterizedAttributeValue(element, attribute as CFString, parameter, &value)
        return error == .success ? value : nil
    }

    /// Accessibility counts from the top left corner of the main screen, AppKit from its bottom left corner.
    private static func frame(_ bounds: CFTypeRef?) -> NSRect? {
        var rect = CGRect.zero
        guard
            let bounds, CFGetTypeID(bounds) == AXValueGetTypeID(),
            AXValueGetValue(bounds as! AXValue, .cgRect, &rect),
            let mainScreen = NSScreen.screens.first
        else { return nil }
        return NSRect(x: rect.minX, y: mainScreen.frame.maxY - rect.maxY, width: rect.width, height: rect.height)
    }

    // MARK: - Copying

    /// Copies the selection the way ⌘C does, then puts back whatever was on the clipboard.
    private static func copied() async -> String? {
        guard await !hasNothingToCopy() else { return nil }

        // The keys of the shortcut are usually still held down, and ⇧⌘C is not ⌘C.
        _ = try? await wait(upTo: 0.5) {
            CGEventSource.flagsState(.combinedSessionState).isDisjoint(with: [.maskCommand, .maskShift, .maskAlternate, .maskControl])
        }

        let clipboard = NSPasteboard.general
        let saved = clipboard.contents()
        let count = clipboard.changeCount
        CGEvent.press(CGKeyCode(kVK_ANSI_C), with: .maskCommand)

        var string: String?
        _ = try? await wait(upTo: 0.6) {
            guard clipboard.changeCount != count else { return false }
            string = clipboard.string(forType: .string)
            return string != nil
        }
        if clipboard.changeCount != count { clipboard.replaceContents(with: saved) }
        return string
    }

    /// Whether "Copy" is dimmed in the Edit menu. Then ⌘C would only play the alert sound.
    private static func hasNothingToCopy() async -> Bool {
        guard let app = NSWorkspace.shared.frontmostApplication else { return false }
        // Edit comes after the Apple menu, the menu of the app, and File.
        guard
            let menuBar = value(kAXMenuBarAttribute, of: AXUIElementCreateApplication(app.processIdentifier)),
            let edit = children(of: menuBar as! AXUIElement).dropFirst(3).first,
            let menu = children(of: edit).first,
            // Zero stands for ⌘ alone.
            let copy = children(of: menu).first(where: {
                value(kAXMenuItemCmdCharAttribute, of: $0) as? String == "C" && value(kAXMenuItemCmdModifiersAttribute, of: $0) as? Int == 0
            })
        else { return false }
        // Safari does not dim it until the web page has answered.
        let isDimmed = try? await wait(upTo: 0.1) { value(kAXEnabledAttribute, of: copy) as? Bool == false }
        return isDimmed == true
    }

    private static func children(of element: AXUIElement) -> [AXUIElement] {
        value(kAXChildrenAttribute, of: element) as? [AXUIElement] ?? []
    }

    // MARK: - Line breaks

    /// Text from a PDF breaks at the end of every printed line, and sentences that are cut to pieces translate badly.
    /// Joins such lines again, but only where the text clearly runs on.
    nonisolated static func unwrapped(_ text: String) -> String {
        var result = ""
        var previous = ""
        for line in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            let line = line.trimmingCharacters(in: .whitespaces)
            if previous.last == "-", previous.dropLast().last?.isLetter == true, line.first?.isLowercase == true {
                result.removeLast()
            } else if previous.count >= 30, line.first?.isLowercase == true {
                result += " "
            } else if previous.count >= 15, previous.last?.isChinese == true, line.first?.isChinese == true {
                // Chinese has no spaces.
            } else {
                result += "\n"
            }
            result += line
            previous = line
        }
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

nonisolated private extension Character {
    /// Whether this is a Chinese character, or a comma between two of them.
    var isChinese: Bool { "，、".contains(self) || unicodeScalars.first?.properties.isIdeographic == true }
}

extension CGEvent {
    /// Presses and releases a key in the frontmost app.
    static func press(_ key: CGKeyCode, with modifiers: CGEventFlags) {
        let source = CGEventSource(stateID: .hidSystemState)
        for isDown in [true, false] {
            let event = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: isDown)
            event?.flags = modifiers
            event?.post(tap: .cghidEventTap)
        }
    }
}

private extension NSPasteboard {
    func contents() -> [NSPasteboardItem] {
        (pasteboardItems ?? []).map { item in
            let copy = NSPasteboardItem()
            for type in item.types {
                if let data = item.data(forType: type) { copy.setData(data, forType: type) }
            }
            return copy
        }
    }

    func replaceContents(with items: [NSPasteboardItem]) {
        clearContents()
        if !items.isEmpty { writeObjects(items) }
    }
}
