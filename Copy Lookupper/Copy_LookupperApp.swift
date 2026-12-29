//
//  Copy_LookupperApp.swift
//  Copy Lookupper
//
//  Created by skylar on 03/03/2026.
//

import KeyboardShortcuts
import SwiftUI

@main
struct Copy_LookupperApp: App {
    @StateObject private var appState = AppState()

    var body: some Scene {
        MenuBarExtra("Copy Lookupper", systemImage: "character.magnify") {
            // A reminder of the shortcuts. They need the pointer or a selection, so there is nothing to click here.
            Group {
                Button("Look Up the Word Under the Pointer") {}
                    .globalKeyboardShortcut(.captureShortcut)
                Button("Translate the Selected Text") {}
                    .globalKeyboardShortcut(.translateShortcut)
            }
            .disabled(true)

            Divider()

            Button("Quit Copy Lookupper") {
                NSApplication.shared.terminate(nil)
            }
            .keyboardShortcut("q")
        }
    }
}
