//
//  RecognizedLine.swift
//  Copy Lookupper
//

import CoreGraphics
import Foundation

/// The part of a screen that is captured around the pointer.
nonisolated struct CaptureArea {
    /// In points from the screen's top left corner, the way ScreenCaptureKit counts.
    let rect: CGRect
    private let screen: NSRect

    /// An area of `size` centred on `point`, moved where needed to stay on the screen.
    init(around point: NSPoint, size: CGSize, on screen: NSRect) {
        let width = min(size.width, screen.width)
        let height = min(size.height, screen.height)
        rect = CGRect(
            x: min(max(point.x - screen.minX - width / 2, 0), screen.width - width),
            y: min(max(screen.maxY - point.y - height / 2, 0), screen.height - height),
            width: width,
            height: height
        )
        self.screen = screen
    }

    /// Converts a box found by Vision, which counts in fractions of the image from its bottom left corner.
    func onScreen(_ box: CGRect) -> NSRect {
        NSRect(
            x: screen.minX + rect.minX + box.minX * rect.width,
            y: screen.maxY - rect.maxY + box.minY * rect.height,
            width: box.width * rect.width,
            height: box.height * rect.height
        )
    }

    /// Whether text at `frame` touches the edge of the area, and so may continue beyond it.
    func cutsOff(_ frame: NSRect) -> Bool {
        let area = onScreen(CGRect(x: 0, y: 0, width: 1, height: 1))
        let slack: CGFloat = 2
        return (frame.minX < area.minX + slack && area.minX > screen.minX)
            || (frame.maxX > area.maxX - slack && area.maxX < screen.maxX)
            || (frame.minY < area.minY + slack && area.minY > screen.minY)
            || (frame.maxY > area.maxY - slack && area.maxY < screen.maxY)
    }
}

/// A line of text that was found on the screen. Its ranges count in UTF-16, like `NSString`.
nonisolated struct RecognizedLine {
    nonisolated struct Word {
        var range: NSRange
        var frame: NSRect
    }

    let text: String
    private(set) var words: [Word] = []
    private let runs: [Word]
    private let offsets: [CGFloat]

    /// - Parameters:
    ///   - runs: The stretches of text between spaces. Vision measures nothing smaller, and in Chinese a run can be the whole line.
    ///   - words: The words in the text, any number of which can share a run.
    ///   - offsets: Where each character starts when the line is typeset, and finally where the line ends. Only their proportions matter.
    init(text: String, runs: [Word], words: [NSRange], offsets: [CGFloat]) {
        self.text = text
        self.offsets = offsets
        // Runs that were not measured separately all have the same frame, so they count as one.
        self.runs = runs.reduce(into: []) { merged, run in
            if let last = merged.last, last.frame == run.frame {
                merged[merged.count - 1].range = NSUnionRange(last.range, run.range)
            } else {
                merged.append(run)
            }
        }
        self.words = words.map { Word(range: $0, frame: frame(of: $0)) }.filter { !$0.frame.isEmpty }
    }

    /// The part of the screen that the characters in `range` cover.
    func frame(of range: NSRange) -> NSRect {
        runs.reduce(NSRect.null) { result, run in
            let part = NSIntersectionRange(range, run.range)
            let start = offsets[run.range.location]
            let width = offsets[NSMaxRange(run.range)] - start
            guard part.length > 0, width > 0 else { return result }
            let left = (offsets[part.location] - start) / width
            let right = (offsets[NSMaxRange(part)] - start) / width
            return result.union(NSRect(
                x: run.frame.minX + left * run.frame.width,
                y: run.frame.minY,
                width: (right - left) * run.frame.width,
                height: run.frame.height
            ))
        }
    }

    /// The index of the character of `word` that is at `x`.
    func index(at x: CGFloat, in word: Word) -> Int {
        let last = NSMaxRange(word.range) - 1
        return (word.range.location..<last).first { x < frame(of: NSRange(location: $0, length: 1)).maxX } ?? last
    }
}

nonisolated extension Collection where Element == RecognizedLine {
    /// The word at `point`, or else the closest one that is less than `reach` points away.
    func word(at point: NSPoint, reach: CGFloat) -> (line: RecognizedLine, word: RecognizedLine.Word)? {
        var best: (line: RecognizedLine, word: RecognizedLine.Word)?
        var shortest = (toEdge: reach, toMiddle: CGFloat.zero)
        for line in self {
            for word in line.words {
                // The middle decides between lines so close together that their frames overlap.
                let distance = (toEdge: word.frame.distance(to: point), toMiddle: abs(word.frame.midY - point.y))
                if distance < shortest {
                    shortest = distance
                    best = (line, word)
                }
            }
        }
        return best
    }
}

nonisolated private extension NSRect {
    /// How far `point` is from the closest edge. Zero if it is inside.
    func distance(to point: NSPoint) -> CGFloat {
        hypot(max(minX - point.x, 0, point.x - maxX), max(minY - point.y, 0, point.y - maxY))
    }
}
