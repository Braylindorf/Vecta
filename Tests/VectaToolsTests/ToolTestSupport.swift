import Testing
import VectaCore
@testable import VectaTools

/// Synthetic pointer gestures for driving tools through a MockToolContext.
@MainActor
struct Gesture {
    let tool: any Tool
    let context: MockToolContext

    init(_ id: ToolID, _ context: MockToolContext) {
        tool = ToolRegistry.make(id)
        self.context = context
        tool.activate(context)
    }

    func click(_ p: CGPoint, _ modifiers: ToolModifiers = [], count: Int = 1) {
        tool.pointerDown(context.event(at: p, modifiers: modifiers, clickCount: count), context)
        tool.pointerUp(context.event(at: p, modifiers: modifiers, clickCount: count), context)
    }

    /// Press at `from`, drag through evenly spaced steps to `to`, release.
    func drag(_ from: CGPoint, _ to: CGPoint, _ modifiers: ToolModifiers = [], steps: Int = 8, release: Bool = true) {
        tool.pointerDown(context.event(at: from, modifiers: modifiers), context)
        for i in 1...steps {
            let t = CGFloat(i) / CGFloat(steps)
            tool.pointerDragged(context.event(at: from.mixed(with: to, t), modifiers: modifiers), context)
        }
        if release { tool.pointerUp(context.event(at: to, modifiers: modifiers), context) }
    }

    /// Drag through a list of points.
    func stroke(_ points: [CGPoint], _ modifiers: ToolModifiers = []) {
        guard let first = points.first else { return }
        tool.pointerDown(context.event(at: first, modifiers: modifiers), context)
        for p in points.dropFirst() { tool.pointerDragged(context.event(at: p, modifiers: modifiers), context) }
        tool.pointerUp(context.event(at: points.last!, modifiers: modifiers), context)
    }

    func move(_ p: CGPoint, _ modifiers: ToolModifiers = []) {
        tool.pointerMoved(context.event(at: p, modifiers: modifiers, clickCount: 0), context)
    }

    @discardableResult
    func key(_ key: ToolKey, _ modifiers: ToolModifiers = []) -> Bool { tool.keyDown(key, modifiers: modifiers, context) }
}

enum Fixture {
    /// A document with filled rectangles (white fill, black stroke).
    static func rects(_ frames: [CGRect]) -> (Document, [NodeID]) {
        var doc = Document(size: CGSize(width: 1000, height: 800))
        let nodes = frames.map { Node.shape(.rectangle(frame: $0, cornerRadii: [0, 0, 0, 0], rotation: 0)) }
        doc.layers[0].children = nodes
        return (doc, nodes.map(\.id))
    }

    /// A context with snapping off so geometry assertions are exact.
    @MainActor static func context(_ doc: Document) -> MockToolContext {
        let context = MockToolContext(document: doc)
        context.options.smartGuides = false
        context.options.snapToPoint = false
        context.options.snapToGuides = false
        return context
    }
}

func approx(_ a: CGFloat, _ b: CGFloat, _ eps: CGFloat = 1e-6) -> Bool { abs(a - b) <= eps }
func approx(_ a: CGPoint, _ b: CGPoint, _ eps: CGFloat = 1e-6) -> Bool { abs(a.x - b.x) <= eps && abs(a.y - b.y) <= eps }
func approx(_ a: CGRect, _ b: CGRect, _ eps: CGFloat = 1e-6) -> Bool {
    approx(a.origin, b.origin, eps) && approx(a.width, b.width, eps) && approx(a.height, b.height, eps)
}
