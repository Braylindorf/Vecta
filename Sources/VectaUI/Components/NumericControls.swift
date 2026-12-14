import AppKit
import SwiftUI
import VectaCore

enum FieldUnit: Equatable {
    case number, length(MeasurementUnit, reference: Double? = nil), percent, degrees

    var suffix: String {
        switch self {
        case .number: ""
        case .length(let unit, _): unit.abbreviation
        case .percent: "%"
        case .degrees: "°"
        }
    }

    var factor: Double {
        switch self {
        case .length(let unit, _): unit.pointsPerUnit
        case .percent: 0.01
        default: 1
        }
    }

    var step: Double {
        switch self {
        case .length(.inches, _): 0.125
        case .length(.centimeters, _): 0.1
        case .length(.picas, _): 0.5
        default: 1
        }
    }

    func convert(_ value: Double, suffix: String) -> Double? {
        if suffix.isEmpty || suffix == self.suffix { return value * factor }
        switch self {
        case .length(_, let reference):
            if suffix == "%" { return reference.map { $0 * value / 100 } }
            return MeasurementUnit.allCases.first { $0.abbreviation == suffix }.map { $0.pointsPerUnit * value }
        case .degrees where suffix == "deg": return value
        default: return nil
        }
    }
}

/// Evaluates calculator input in the field's displayed units, returning the model value.
enum FieldExpression {
    static func parse(_ input: String, unit: FieldUnit = .number) -> Double? {
        guard input.count <= 256 else { return nil }
        let normalized = input.lowercased().replacingOccurrences(of: "−", with: "-")
            .replacingOccurrences(of: ",", with: ".").replacingOccurrences(of: "×", with: "*")
            .replacingOccurrences(of: "÷", with: "/")
        var parser = Parser(text: Array(normalized).makeIterator(), unit: unit)
        parser.advance()
        guard let value = parser.sum(), parser.next == nil else { return nil }
        let result = value * unit.factor
        return result.isFinite ? result : nil
    }

    private struct Parser {
        var text: IndexingIterator<[Character]>
        var unit: FieldUnit
        var next: Character?

        mutating func advance() {
            repeat { next = text.next() } while next?.isWhitespace == true
        }

        mutating func sum() -> Double? {
            guard var value = product() else { return nil }
            while next == "+" || next == "-" {
                let subtract = next == "-"
                advance()
                guard let rhs = product() else { return nil }
                value += subtract ? -rhs : rhs
            }
            return value
        }

        mutating func product() -> Double? {
            guard var value = term() else { return nil }
            while next == "*" || next == "/" {
                let divide = next == "/"
                advance()
                guard let rhs = term(), !divide || rhs != 0 else { return nil }
                value = divide ? value / rhs : value * rhs
            }
            return value
        }

        mutating func term() -> Double? {
            if next == "-" || next == "+" {
                let negative = next == "-"
                advance()
                return term().map { negative ? -$0 : $0 }
            }
            if next == "(" {
                advance()
                guard let value = sum(), next == ")" else { return nil }
                advance()
                return value
            }
            var digits = ""
            while let c = next, c.isASCII && (c.isNumber || c == ".") {
                digits.append(c)
                next = text.next()
                if next?.isWhitespace == true {
                    advance()
                    break
                }
            }
            return number(digits)
        }

        mutating func number(_ digits: String) -> Double? {
            guard let value = Double(digits) else { return nil }
            var suffix = ""
            while let c = next, c.isLetter || c == "%" || c == "°" {
                suffix.append(c)
                advance()
            }
            return unit.convert(value, suffix: suffix).map { $0 / unit.factor }
        }
    }
}

extension Theme {
    static let numberWidth = space7 + space3
    static let sheetWidth = panelWidth + space7
    static let paintSquare = space7 * 2
    static let paintPreview = space5 + space2
    static let referenceDot = space2
    static let wellSize = space5 + space1
    static let controlLine: CGFloat = 1
}

struct NumberField: View {
    let title: String
    let value: Double
    var range: ClosedRange<Double> = -1_000_000...1_000_000
    var unit: FieldUnit = .number
    var precision: Int = 2
    var resetsAfterApply = false
    var commitsMatchingText = false
    var width = Theme.numberWidth
    var height = Theme.rowHeight
    var alignment: SwiftUI.TextAlignment = .trailing
    var showsEmptyUnitIcon = true
    let apply: (Double) -> Void

    @State private var draft = ""
    @State private var confirmedDraft = ""
    @State private var edited = false
    @State private var invalid = false
    @State private var scrubOrigin: Double?
    @State private var scrubbed = false
    @FocusState private var focused: Bool
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        HStack(spacing: Theme.space1) {
            TextField(title, text: Binding(get: { draft }, set: { draft = $0; edited = true }))
                .textFieldStyle(.plain)
                .multilineTextAlignment(alignment)
                .focused($focused)
                .onSubmit { finish() }
                .accessibilityValue("\(draft) \(unit.suffix)")
                .onKeyPress(keys: [.upArrow, .downArrow]) { press in
                    let direction: Double = press.key == .upArrow ? 1 : -1
                    let multiplier: Double = press.modifiers.contains(.shift) ? 10 : 1
                    let base = FieldExpression.parse(draft, unit: unit) ?? value
                    draft = formatted(bounded(base + direction * multiplier * unit.step * unit.factor))
                    invalid = false
                    return .handled
                }
                .onExitCommand {
                    reset()
                    focused = false
                }
            if !unit.suffix.isEmpty || showsEmptyUnitIcon {
                Group {
                    if unit.suffix.isEmpty {
                        Image(systemName: "arrow.left.and.right").font(Theme.textCaption)
                    } else {
                        Text(unit.suffix)
                    }
                }
                .foregroundStyle(Theme.muted)
                .fixedSize()
                .gesture(DragGesture(minimumDistance: Theme.space1)
                    .onChanged { event in
                        guard isEnabled else { return }
                        if scrubOrigin == nil { scrubOrigin = value; scrubbed = true }
                        let flags = NSEvent.modifierFlags
                        let multiplier: Double = flags.contains(.option) ? 0.1 : flags.contains(.shift) ? 10 : 1
                        draft = formatted(bounded((scrubOrigin ?? value) + event.translation.width * unit.step * unit.factor * multiplier))
                    }
                    .onEnded { _ in scrubOrigin = nil; finish(); scrubbed = false })
                .help("Drag to adjust \(title). Hold Shift for larger steps or Option for finer steps.")
                .accessibilityHidden(true)
            }
        }
        .font(Theme.textData)
        .foregroundStyle(isEnabled ? Theme.fg : Theme.muted)
        .padding(.horizontal, height < Theme.rowHeight ? Theme.space1 + 2 : Theme.space2)
        .frame(width: width, height: height)
        .background(isEnabled ? Theme.stage : Theme.bg, in: RoundedRectangle(cornerRadius: Theme.radiusSmall))
        .overlay {
            RoundedRectangle(cornerRadius: Theme.radiusSmall)
                .strokeBorder(invalid ? Theme.danger : focused ? Theme.accent : Theme.line,
                              lineWidth: focused || invalid ? 1.5 : Theme.controlLine)
                .allowsHitTesting(false)
        }
        .help(invalid ? "Enter a value from \(formatted(range.lowerBound)) to \(formatted(range.upperBound)) \(unit.suffix)." : title)
        .onAppear { reset() }
        .onChange(of: focused) { _, new in if !new && !scrubbed { finish() } }
        .onChange(of: value) { _, _ in if !focused && !scrubbed { reset() } }
        .onChange(of: unit) { _, _ in reset() }
    }

    private func bounded(_ candidate: Double) -> Double {
        min(max(candidate, range.lowerBound), range.upperBound)
    }

    private func formatted(_ candidate: Double) -> String {
        (candidate / unit.factor).formatted(.number.locale(Locale(identifier: "en_US_POSIX"))
            .grouping(.never).precision(.fractionLength(0...precision)))
    }

    private func reset() {
        draft = formatted(value)
        confirmedDraft = draft
        edited = false
        invalid = false
    }

    private func finish() {
        // Formatting can round a read-out. Focusing and leaving it must not rewrite the document.
        guard draft != confirmedDraft || (commitsMatchingText && edited) else { invalid = false; return }
        guard let result = FieldExpression.parse(draft, unit: unit), range.contains(result) else {
            invalid = true
            return
        }
        if result != value { apply(result) }
        draft = formatted(resetsAfterApply ? value : result)
        confirmedDraft = draft
        edited = false
        invalid = false
    }
}

struct NumberRow: View {
    let title: String
    let value: Double
    var range: ClosedRange<Double> = -1_000_000...1_000_000
    var unit: FieldUnit = .number
    var precision: Int = 2
    var resetsAfterApply = false
    let apply: (Double) -> Void

    var body: some View {
        HStack(spacing: Theme.space2) {
            Text(title)
            Spacer(minLength: Theme.space2)
            NumberField(title: title, value: value, range: range, unit: unit, precision: precision, resetsAfterApply: resetsAfterApply, apply: apply)
        }
    }
}

/// A label you can drag left/right to scrub its numeric value (cursor shows ↔).
struct ScrubLabel: View {
    let title: String
    let value: Double
    var range: ClosedRange<Double>
    var unit: FieldUnit = .number
    var perPoint: Double
    var precision: Int
    let apply: (Double) -> Void

    @State private var origin: Double?
    @State private var hovering = false
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Text(title)
            .font(Theme.textLabel)
            .foregroundStyle(isEnabled ? (hovering || origin != nil ? Theme.fg : Theme.muted) : Theme.muted.opacity(0.7))
            .lineLimit(1)
            .contentShape(Rectangle())
            .onHover { h in
                let now = h && isEnabled
                if now && !hovering { NSCursor.resizeLeftRight.push() } else if !now && hovering { NSCursor.pop() }
                hovering = now
            }
            .onDisappear {
                if hovering { NSCursor.pop(); hovering = false }
            }
            .gesture(
                DragGesture(minimumDistance: 1)
                    .onChanged { g in
                        guard isEnabled else { return }
                        if origin == nil { origin = value }
                        let flags = NSEvent.modifierFlags
                        let fine = flags.contains(.option) ? 0.1 : (flags.contains(.shift) ? 10 : 1)
                        let raw = (origin ?? value) + Double(g.translation.width) * perPoint * unit.factor * fine
                        let clamped = min(max(raw, range.lowerBound), range.upperBound)
                        let factor = unit.factor
                        let q = pow(10, Double(max(precision, 0)))
                        let quantized = ((clamped / factor) * q).rounded() / q * factor
                        apply(min(max(quantized, range.lowerBound), range.upperBound))
                    }
                    .onEnded { _ in origin = nil }
            )
            .help("Drag to change \(title.lowercased()). ⇧ for bigger steps, ⌥ for finer.")
    }
}

struct PanelSlider: View {
    let title: String
    let value: Double
    var range: ClosedRange<Double> = 0...1
    var step = 0.01
    let discrete: (Double) -> Void
    var begin: () -> Void = {}
    let preview: (Double) -> Void
    let finish: () -> Void
    var cancel: () -> Void = {}

    @State private var dragging = false
    @State private var moved = false
    @FocusState private var focused: Bool
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        GeometryReader { geometry in
            let knob = Theme.space3
            let width = max(1, geometry.size.width - knob)
            let t = min(1, max(0, (value - range.lowerBound) / (range.upperBound - range.lowerBound)))
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.lineStrong).frame(height: Theme.space1)
                Capsule().fill(Theme.accent).frame(width: width * t + knob / 2, height: Theme.space1)
                Circle().fill(Theme.surface).overlay(Circle().strokeBorder(focused ? Theme.accent : Theme.lineStrong))
                    .frame(width: knob, height: knob).offset(x: width * t)
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { event in
                guard enabled else { return }
                if !dragging { dragging = true; moved = false; begin() }
                let position = min(1, max(0, (event.location.x - knob / 2) / width))
                let candidate = range.lowerBound + (range.upperBound - range.lowerBound) * position
                guard candidate != value else { return }
                moved = true
                preview(candidate)
            }.onEnded { _ in
                if dragging && moved { finish() }
                dragging = false
            })
        }
        .frame(height: Theme.rowHeight)
        .focusable(enabled)
        .focused($focused)
        .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow]) { press in
            let up = press.key == .rightArrow || press.key == .upArrow
            nudge((up ? 1 : -1) * (press.modifiers.contains(.shift) ? 10 : 1))
            return .handled
        }
        .onExitCommand {
            if dragging { dragging = false; if moved { cancel() } }
        }
        .onDisappear {
            if dragging && moved { finish() }
        }
        .accessibilityLabel(title)
        .accessibilityValue(value.formatted())
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: nudge(1)
            case .decrement: nudge(-1)
            @unknown default: break
            }
        }
    }

    private func nudge(_ direction: Double) {
        guard enabled else { return }
        let next = min(max(value + direction * step, range.lowerBound), range.upperBound)
        if next != value { discrete(next) }
    }
}
