//
//  ScreenReader.swift
//  Copy Lookupper
//

import AppKit
import CoreServices
import CoreText
import ScreenCaptureKit
import Vision

/// A word or phrase that is visible on the screen.
struct ScreenWord {
    var text: String
    var frame: NSRect
}

enum ScreenReader {
    /// Reads the word at `point`, looking through `overlay`, a window of the app's own.
    static func word(at point: NSPoint, behind overlay: NSWindow) async throws -> ScreenWord? {
        let screenNumber = NSDeviceDescriptionKey("NSScreenNumber")
        guard
            let screen = NSScreen.screens.first(where: { NSMouseInRect(point, $0.frame, false) }),
            let displayID = screen.deviceDescription[screenNumber] as? CGDirectDisplayID
        else { return nil }

        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first(where: { $0.displayID == displayID }) else { return nil }
        let filter = SCContentFilter(
            display: display,
            excludingWindows: content.windows.filter { Int($0.windowID) == overlay.windowNumber }
        )

        // The small area is quick, and large enough for most text. The other is for headlines, and for words that the small one cuts off.
        var found: ScreenWord?
        for size in [CGSize(width: 480, height: 120), CGSize(width: 1400, height: 420)] {
            let area = CaptureArea(around: point, size: size, on: screen.frame)
            let image = try await capture(area, through: filter, scale: screen.backingScaleFactor)
            let lines = await Task.detached(priority: .userInitiated) { recognizeText(in: image, of: area) }.value
            guard let (line, word) = lines.word(at: point, reach: 24) else { continue }

            let range = term(at: line.index(at: point.x, in: word), of: word, in: line)
            let result = ScreenWord(text: (line.text as NSString).substring(with: range), frame: line.frame(of: range))
            found = result
            if !area.cutsOff(result.frame) { break }
        }
        return found
    }

    private static func capture(_ area: CaptureArea, through filter: SCContentFilter, scale: CGFloat) async throws -> CGImage {
        let configuration = SCStreamConfiguration()
        configuration.sourceRect = area.rect
        // These are pixels, not points: a Retina display has twice as many, and small text needs them all.
        configuration.width = Int(area.rect.width * scale)
        configuration.height = Int(area.rect.height * scale)
        configuration.showsCursor = false
        return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
    }

    nonisolated private static func recognizeText(in image: CGImage, of area: CaptureArea) -> [RecognizedLine] {
        let request = VNRecognizeTextRequest()
        request.recognitionLanguages = ["zh-Hans", "en-US"]
        request.recognitionLevel = .accurate
        try? VNImageRequestHandler(cgImage: image, options: [:]).perform([request])

        return (request.results ?? []).compactMap { observation in
            guard let candidate = observation.topCandidates(1).first else { return nil }
            let text = candidate.string

            let runs = text.split(whereSeparator: \.isWhitespace).compactMap { run -> RecognizedLine.Word? in
                let range = run.startIndex..<run.endIndex
                guard let box = try? candidate.boundingBox(for: range)?.boundingBox else { return nil }
                return RecognizedLine.Word(range: NSRange(range, in: text), frame: area.onScreen(box))
            }

            var words: [NSRange] = []
            text.enumerateSubstrings(in: text.startIndex..<text.endIndex, options: .byWords) { _, range, _, _ in
                words.append(NSRange(range, in: text))
            }

            let font = NSFont.systemFont(ofSize: 20)
            let typeset = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: font]))
            let offsets = (0...text.utf16.count).map { CTLineGetOffsetForStringIndex(typeset, $0, nil) }

            return RecognizedLine(text: text, runs: runs, words: words, offsets: offsets)
        }
    }

    /// Widens a word to a phrase it is part of, such as "look" to "look up", if the user's dictionaries know that phrase.
    private static func term(at index: Int, of word: RecognizedLine.Word, in line: RecognizedLine) -> NSRange {
        let found = DCSGetTermRangeInString(nil, line.text as CFString, index)
        let term = NSRange(location: found.location, length: found.length)
        let text = line.text as NSString
        guard found.location != kCFNotFound, NSLocationInRange(index, term), NSMaxRange(term) <= text.length else {
            return word.range
        }
        // Chinese has no spaces, so there the dictionary is the better judge. Anywhere else, part of a word is not a term.
        let character = text.substring(with: text.rangeOfComposedCharacterSequence(at: index))
        let isChinese = character.unicodeScalars.contains { $0.properties.isIdeographic }
        return isChinese || NSIntersectionRange(term, word.range) == word.range ? term : word.range
    }
}
