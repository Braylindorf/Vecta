// Editing styled text: replacing a UTF-16 range of a run list, reading and changing the style of a range, and
// keeping the runs tidy (no empty runs, neighbours with equal styles merged). Pure value code, so the inline
// editor's behaviour is testable without a window.
import Foundation
import VectaCore

enum TextRunEditing {
    /// Total length in UTF-16 units.
    static func length(_ runs: [TextRun]) -> Int { runs.reduce(0) { $0 + $1.text.utf16.count } }

    static func string(_ runs: [TextRun]) -> String { runs.map(\.text).joined() }

    /// The style typing at `index` uses: the character before it, or the first run's at the start.
    static func style(before index: Int, in runs: [TextRun]) -> CharacterStyle {
        var offset = 0
        for run in runs {
            let n = run.text.utf16.count
            if index > offset && index <= offset + n { return run.style }
            offset += n
        }
        return runs.first?.style ?? CharacterStyle()
    }

    /// The style of the character at `index` (the first selected character), or the typing style at the end.
    static func style(at index: Int, in runs: [TextRun]) -> CharacterStyle {
        var offset = 0
        for run in runs {
            let n = run.text.utf16.count
            if index >= offset && index < offset + n { return run.style }
            offset += n
        }
        return style(before: index, in: runs)
    }

    /// Splits runs so a run boundary falls at `index`.
    static func split(_ runs: [TextRun], at index: Int) -> [TextRun] {
        var out: [TextRun] = []
        var offset = 0
        for run in runs {
            let n = run.text.utf16.count
            if index > offset && index < offset + n {
                let s = run.text as NSString
                let cut = index - offset
                out.append(TextRun(s.substring(to: cut), style: run.style))
                out.append(TextRun(s.substring(from: cut), style: run.style))
            } else {
                out.append(run)
            }
            offset += n
        }
        return out
    }

    /// Replaces `range` with `string` in `style`. Ranges are clamped to the text.
    static func replace(_ runs: [TextRun], range: NSRange, with string: String, style: CharacterStyle) -> [TextRun] {
        let total = length(runs)
        let lo = clamp(range.location, 0, total), hi = clamp(range.location + range.length, lo, total)
        let pieces = split(split(runs, at: lo), at: hi)
        var out: [TextRun] = []
        var offset = 0
        var inserted = false
        for run in pieces {
            let n = run.text.utf16.count
            if offset >= hi, !inserted { out.append(TextRun(string, style: style)); inserted = true }
            if offset >= lo && offset + n <= hi && n > 0 {
                // Inside the replaced range: dropped.
            } else {
                out.append(run)
            }
            offset += n
        }
        if !inserted { out.append(TextRun(string, style: style)) }
        return normalized(out, fallback: style)
    }

    /// Applies `change` to every character in `range`.
    static func applyStyle(_ runs: [TextRun], range: NSRange, _ change: (inout CharacterStyle) -> Void) -> [TextRun] {
        let total = length(runs)
        let lo = clamp(range.location, 0, total), hi = clamp(range.location + range.length, lo, total)
        guard hi > lo else { return runs }
        var out: [TextRun] = []
        var offset = 0
        for var run in split(split(runs, at: lo), at: hi) {
            let n = run.text.utf16.count
            if offset >= lo && offset + n <= hi { change(&run.style) }
            out.append(run)
            offset += n
        }
        return normalized(out, fallback: runs.first?.style ?? CharacterStyle())
    }

    /// Drops empty runs and merges neighbours with equal styles. Empty text keeps one empty run so the text
    /// object remembers its style.
    static func normalized(_ runs: [TextRun], fallback: CharacterStyle) -> [TextRun] {
        var out: [TextRun] = []
        for run in runs where !run.text.isEmpty {
            if let last = out.last, last.style == run.style {
                out[out.count - 1].text += run.text
            } else {
                out.append(run)
            }
        }
        if out.isEmpty { out = [TextRun("", style: runs.first?.style ?? fallback)] }
        return out
    }
}
