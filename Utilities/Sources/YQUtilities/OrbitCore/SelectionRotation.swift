// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions

import Foundation

/// TextKit selections measure UTF-16 offsets. Rotate the two runs of content
/// without moving the separators at their outer boundaries.
enum PlainTextLineMover {
    enum Direction { case up, down }

    static func moving(_ direction: Direction, in text: String, selection: NSRange)
        -> (text: String, selection: NSRange)? {
        let input = text as NSString
        guard selection.location >= 0, selection.location <= input.length,
              selection.length >= 0, selection.length <= input.length - selection.location
        else { return nil }

        // Ask Foundation for the separator boundaries as well as the text range.
        func bounds(_ range: NSRange) -> (start: Int, body: Int, end: Int) {
            var a = 0, b = 0, c = 0
            input.getLineStart(&a, end: &c, contentsEnd: &b, for: range)
            return (a, b, c)
        }
        let focus = bounds(selection)
        let upwards = direction == .up
        let adjacent = upwards ? focus.start - 1 : focus.end
        guard adjacent >= 0, adjacent < input.length else { return nil }
        let other = bounds(NSRange(location: adjacent, length: 0))
        let first = upwards ? other : focus
        let second = upwards ? focus : other
        guard first.end == second.start else { return nil }

        let buffer = NSMutableString(string: text)
        // Replace the later range first, preserving the original indices of the earlier range.
        let left = NSRange(location: first.start, length: first.body - first.start)
        let right = NSRange(location: second.start, length: second.body - second.start)
        buffer.replaceCharacters(in: right, with: input.substring(with: left))
        buffer.replaceCharacters(in: left, with: input.substring(with: right))
        let origin = upwards ? first.start : first.end + right.length - left.length
        let bodyLength = focus.body - focus.start
        func map(_ offset: Int) -> Int {
            let within = min(bodyLength, offset - focus.start)
            let selectedBreak = offset == focus.end && focus.end > focus.body
            return origin + within + (selectedBreak ? other.end - other.body : 0)
        }
        let from = map(selection.location)
        let to = map(selection.location + selection.length)
        return (buffer as String, NSRange(location: from, length: to - from))
    }
}
