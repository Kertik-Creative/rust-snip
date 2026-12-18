import Foundation

public struct Point2D: Equatable, Sendable {
    public var x: Double
    public var y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }
}

public enum ToolKind: String, CaseIterable, Sendable {
    case select = "Pan"
    case pen = "Pen"
    case highlighter = "Mark"
    case arrow = "Arrow"
    case rect = "Box"
    case blur = "Blur"
    case crop = "Crop"

    public var label: String { rawValue }
}

public enum Annotation: Equatable, Sendable {
    case pen(points: [Point2D], color: UInt32, width: Double)
    case highlighter(points: [Point2D], color: UInt32, width: Double)
    case arrow(start: Point2D, end: Point2D, color: UInt32, width: Double)
    case rect(x0: Double, y0: Double, x1: Double, y1: Double, color: UInt32, width: Double)
    case blur(x0: Double, y0: Double, x1: Double, y1: Double)

    public func translated(dx: Double, dy: Double) -> Annotation {
        switch self {
        case .pen(let pts, let c, let w):
            return .pen(points: pts.map { Point2D(x: $0.x + dx, y: $0.y + dy) }, color: c, width: w)
        case .highlighter(let pts, let c, let w):
            return .highlighter(points: pts.map { Point2D(x: $0.x + dx, y: $0.y + dy) }, color: c, width: w)
        case .arrow(let s, let e, let c, let w):
            return .arrow(
                start: Point2D(x: s.x + dx, y: s.y + dy),
                end: Point2D(x: e.x + dx, y: e.y + dy),
                color: c,
                width: w
            )
        case .rect(let x0, let y0, let x1, let y1, let c, let w):
            return .rect(x0: x0 + dx, y0: y0 + dy, x1: x1 + dx, y1: y1 + dy, color: c, width: w)
        case .blur(let x0, let y0, let x1, let y1):
            return .blur(x0: x0 + dx, y0: y0 + dy, x1: x1 + dx, y1: y1 + dy)
        }
    }
}

public final class AnnotationDoc {
    public private(set) var items: [Annotation] = []
    private var undoStack: [[Annotation]] = []
    private var redoStack: [[Annotation]] = []

    public init() {}

    public var canUndo: Bool { !undoStack.isEmpty }
    public var canRedo: Bool { !redoStack.isEmpty }

    public func push(_ annotation: Annotation) {
        undoStack.append(items)
        redoStack.removeAll(keepingCapacity: true)
        items.append(annotation)
    }

    @discardableResult
    public func undo() -> Bool {
        guard let prev = undoStack.popLast() else { return false }
        redoStack.append(items)
        items = prev
        return true
    }

    @discardableResult
    public func redo() -> Bool {
        guard let next = redoStack.popLast() else { return false }
        undoStack.append(items)
        items = next
        return true
    }

    public func clear() {
        items.removeAll()
        undoStack.removeAll()
        redoStack.removeAll()
    }

    /// Translates all existing annotations after cropping by `(cropX, cropY)` and clears undo/redo history.
    public func offsetAfterCrop(cropX: Double, cropY: Double) {
        items = items.map { $0.translated(dx: -cropX, dy: -cropY) }
        undoStack.removeAll()
        redoStack.removeAll()
    }
}
