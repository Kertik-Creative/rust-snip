import AppKit
import MacSnipCore

enum SnipToolbarAction {
    case newSnip
    case cycleMode
    case cycleDelay
    case selectTool(ToolKind)
    case selectColor(UInt32)
    case undo
    case redo
    case zoomOut
    case zoomReset
    case zoomIn
    case ocr
    case save
    case copy
}

protocol SnipToolbarDelegate: AnyObject {
    func toolbar(_ toolbar: SnipToolbarView, didTrigger action: SnipToolbarAction)
}

final class SnipToolbarView: NSView {
    static let height: CGFloat = 46.0
    static let colorSwatches: [UInt32] = [
        0xFFE8_1123, // Red
        0xFF00_78D4, // Fluent Blue
        0xFFFF_EA00, // Yellow
        0xFF10_7C10, // Green
        0xFFFF_FFFF, // White
    ]

    weak var delegate: SnipToolbarDelegate?

    var mode: CaptureMode = .rect { didSet { needsDisplay = true } }
    var delaySecs: Int = 0 { didSet { needsDisplay = true } }
    var activeTool: ToolKind = .pen { didSet { needsDisplay = true } }
    var activeColor: UInt32 = 0xFFE8_1123 { didSet { needsDisplay = true } }

    private struct ButtonItem {
        let rect: CGRect
        let label: String
        let action: SnipToolbarAction
        let isAccent: Bool
        let isActive: Bool
        let swatchColor: UInt32?
    }

    private var buttons: [ButtonItem] = []
    private var hoverIndex: Int?
    private var trackingAreaRef: NSTrackingArea?

    override var isFlipped: Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let ta = trackingAreaRef { removeTrackingArea(ta) }
        let ta = NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(ta)
        trackingAreaRef = ta
    }

    private func rebuildButtons() {
        buttons.removeAll()
        var x: CGFloat = 8.0
        let y: CGFloat = 6.0
        let h: CGFloat = 34.0

        func addBtn(_ w: CGFloat, _ label: String, _ action: SnipToolbarAction, accent: Bool = false, active: Bool = false, swatch: UInt32? = nil) {
            buttons.append(ButtonItem(rect: CGRect(x: x, y: y, width: w, height: h), label: label, action: action, isAccent: accent, isActive: active, swatchColor: swatch))
            x += w + 3.0
        }

        addBtn(48, "New", .newSnip, accent: true)
        addBtn(54, mode.shortLabel, .cycleMode)
        addBtn(32, "\(delaySecs)s", .cycleDelay)
        x += 6.0

        for tool in ToolKind.allCases {
            let w: CGFloat
            switch tool {
            case .select, .pen, .rect, .blur: w = 36
            case .crop: w = 40
            case .highlighter: w = 42
            case .arrow: w = 46
            }
            addBtn(w, tool.label, .selectTool(tool), active: activeTool == tool)
        }
        x += 6.0

        for col in Self.colorSwatches {
            addBtn(20, "", .selectColor(col), active: activeColor == col, swatch: col)
        }
        x += 6.0

        addBtn(42, "Undo", .undo)
        addBtn(42, "Redo", .redo)
        x += 6.0

        addBtn(24, "-", .zoomOut)
        addBtn(42, "100%", .zoomReset)
        addBtn(24, "+", .zoomIn)

        var rx = max(x + 154.0, bounds.width - 8.0)
        func addRightBtn(_ w: CGFloat, _ label: String, _ action: SnipToolbarAction) {
            rx -= w
            buttons.append(ButtonItem(rect: CGRect(x: rx, y: y, width: w, height: h), label: label, action: action, isAccent: false, isActive: false, swatchColor: nil))
            rx -= 4.0
        }
        addRightBtn(48, "Copy", .copy)
        addRightBtn(46, "Save", .save)
        addRightBtn(44, "OCR", .ocr)
    }

    override func draw(_ dirtyRect: NSRect) {
        rebuildButtons()
        let theme = SnipTheme.current(for: effectiveAppearance)

        theme.toolbarBg.setFill()
        bounds.fill()
        theme.borderHairline.setFill()
        NSRect(x: 0, y: bounds.height - 1, width: bounds.width, height: 1).fill()

        let para = NSMutableParagraphStyle()
        para.alignment = .center

        for (idx, btn) in buttons.enumerated() {
            if let swatch = btn.swatchColor {
                if btn.isActive {
                    theme.accent.setStroke()
                    let outer = NSBezierPath(roundedRect: btn.rect.insetBy(dx: 1, dy: 6), xRadius: 5, yRadius: 5)
                    outer.lineWidth = 2.0
                    outer.stroke()
                }
                SnipTheme.nsColor(swatch).setFill()
                NSBezierPath(roundedRect: btn.rect.insetBy(dx: 3, dy: 8), xRadius: 4, yRadius: 4).fill()
                continue
            }

            let path = NSBezierPath(roundedRect: btn.rect, xRadius: 6, yRadius: 6)
            if btn.isAccent {
                theme.accent.setFill()
                path.fill()
            } else if btn.isActive {
                theme.controlActive.setFill()
                path.fill()
                theme.accent.setStroke()
                path.lineWidth = 1.0
                path.stroke()
            } else if hoverIndex == idx {
                theme.controlHover.setFill()
                path.fill()
            }

            let textColor: NSColor = btn.isAccent ? .white : theme.textPrimary
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 12.5, weight: btn.isAccent ? .semibold : .regular),
                .foregroundColor: textColor,
                .paragraphStyle: para
            ]
            (btn.label as NSString).draw(in: CGRect(x: btn.rect.minX, y: btn.rect.minY + 9, width: btn.rect.width, height: 18), withAttributes: attrs)
        }
    }

    override func mouseMoved(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        let newHover = buttons.firstIndex(where: { $0.rect.contains(pt) })
        if newHover != hoverIndex {
            hoverIndex = newHover
            needsDisplay = true
        }
    }

    override func mouseExited(with event: NSEvent) {
        if hoverIndex != nil {
            hoverIndex = nil
            needsDisplay = true
        }
    }

    override func mouseDown(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        if let btn = buttons.first(where: { $0.rect.contains(pt) }) {
            delegate?.toolbar(self, didTrigger: btn.action)
        }
    }
}
