import AppKit
import CoreGraphics
import MacSnipCore

protocol EditorCanvasDelegate: AnyObject {
    func canvasDidUpdateState(_ canvas: EditorCanvasView)
    func canvasDidApplyCrop(_ canvas: EditorCanvasView, cropRect: CGRect)
}

final class EditorCanvasView: NSView {
    weak var delegate: EditorCanvasDelegate?

    var image: CGImage? {
        didSet { needsDisplay = true }
    }
    let doc = AnnotationDoc()
    var activeTool: ToolKind = .pen {
        didSet {
            cropBox = nil
            needsDisplay = true
        }
    }
    var activeColor: UInt32 = 0xFFE8_1123
    var penWidth: Double = 3.0
    var highlighterColor: UInt32 = 0xFFFF_EA00
    var zoom: Double = 1.0 {
        didSet { needsDisplay = true }
    }
    var panX: CGFloat = 0
    var panY: CGFloat = 0

    private var drawingActive = false
    private var panning = false
    private var lastPanPoint: NSPoint = .zero
    private var draftPoints: [Point2D] = []
    private var draftStart: Point2D = Point2D(x: 0, y: 0)
    private var draftEnd: Point2D = Point2D(x: 0, y: 0)
    var cropBox: (Double, Double, Double, Double)?

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    func fitZoom() {
        guard let img = image else {
            zoom = 1.0
            panX = 0
            panY = 0
            return
        }
        let cw = max(32.0, bounds.width - 32.0)
        let ch = max(32.0, bounds.height - 32.0)
        zoom = min(1.0, max(0.1, Double(min(cw / CGFloat(img.width), ch / CGFloat(img.height)))))
        panX = 0
        panY = 0
        needsDisplay = true
    }

    func resetZoom() {
        zoom = 1.0
        panX = 0
        panY = 0
        needsDisplay = true
    }

    private func imageDrawRect() -> CGRect? {
        guard let img = image else { return nil }
        let dw = CGFloat(img.width) * CGFloat(zoom)
        let dh = CGFloat(img.height) * CGFloat(zoom)
        let left = (bounds.width - dw) * 0.5 + panX
        let top = (bounds.height - dh) * 0.5 + panY
        return CGRect(x: left, y: top, width: dw, height: dh)
    }

    private func viewToImage(_ pt: NSPoint) -> Point2D? {
        guard let dr = imageDrawRect() else { return nil }
        return Point2D(
            x: Double((pt.x - dr.minX) / CGFloat(zoom)),
            y: Double((pt.y - dr.minY) / CGFloat(zoom))
        )
    }

    private func imageToView(_ p: Point2D, in dr: CGRect) -> CGPoint {
        CGPoint(
            x: dr.minX + CGFloat(p.x) * CGFloat(zoom),
            y: dr.minY + CGFloat(p.y) * CGFloat(zoom)
        )
    }

    // MARK: - Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let theme = SnipTheme.current(for: effectiveAppearance)

        theme.canvasBg.setFill()
        ctx.fill(bounds)

        guard let img = image, let dr = imageDrawRect() else {
            let para = NSMutableParagraphStyle()
            para.alignment = .center
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 13.0),
                .foregroundColor: theme.textSecondary,
                .paragraphStyle: para
            ]
            let msg = "Click 'New' or press Ctrl+Shift+S to capture a screenshot"
            (msg as NSString).draw(in: CGRect(x: 20, y: bounds.height * 0.5 - 10, width: max(40, bounds.width - 40), height: 24), withAttributes: attrs)
            return
        }

        // Draw screenshot bitmap (CGContext draw expects unflipped; flip locally)
        ctx.saveGState()
        ctx.translateBy(x: dr.minX, y: dr.maxY)
        ctx.scaleBy(x: 1, y: -1)
        ctx.interpolationQuality = zoom >= 2.0 ? .none : .medium
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: dr.width, height: dr.height))
        ctx.restoreGState()

        // Draw committed annotations
        ctx.saveGState()
        ctx.clip(to: dr)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)

        for ann in doc.items {
            drawPreview(ann, ctx: ctx, drawRect: dr)
        }

        // Draw in-progress draft annotation
        if drawingActive {
            switch activeTool {
            case .pen:
                drawPreview(.pen(points: draftPoints, color: activeColor, width: penWidth), ctx: ctx, drawRect: dr)
            case .highlighter:
                drawPreview(.highlighter(points: draftPoints, color: highlighterColor, width: 14.0), ctx: ctx, drawRect: dr)
            case .arrow:
                drawPreview(.arrow(start: draftStart, end: draftEnd, color: activeColor, width: penWidth), ctx: ctx, drawRect: dr)
            case .rect:
                drawPreview(.rect(x0: draftStart.x, y0: draftStart.y, x1: draftEnd.x, y1: draftEnd.y, color: activeColor, width: penWidth), ctx: ctx, drawRect: dr)
            case .blur:
                drawPreview(.blur(x0: draftStart.x, y0: draftStart.y, x1: draftEnd.x, y1: draftEnd.y), ctx: ctx, drawRect: dr)
            case .crop, .select:
                break
            }
        }

        if let cb = cropBox {
            let p0 = imageToView(Point2D(x: min(cb.0, cb.2), y: min(cb.1, cb.3)), in: dr)
            let p1 = imageToView(Point2D(x: max(cb.0, cb.2), y: max(cb.1, cb.3)), in: dr)
            let cropRect = CGRect(x: p0.x, y: p0.y, width: p1.x - p0.x, height: p1.y - p0.y)
            theme.accent.setStroke()
            ctx.setLineWidth(2.0)
            ctx.stroke(cropRect)
        }
        ctx.restoreGState()
    }

    private func drawPreview(_ ann: Annotation, ctx: CGContext, drawRect dr: CGRect) {
        switch ann {
        case .pen(let pts, let col, let width):
            drawPreviewStroke(pts: pts, color: col, alpha: 1.0, width: max(1.0, width * zoom), ctx: ctx, dr: dr)
        case .highlighter(let pts, let col, let width):
            drawPreviewStroke(pts: pts, color: col, alpha: 0.35, width: max(4.0, width * zoom), ctx: ctx, dr: dr)
        case .arrow(let s, let e, let col, let width):
            let p0 = imageToView(s, in: dr)
            let p1 = imageToView(e, in: dr)
            SnipTheme.nsColor(col).setStroke()
            ctx.setLineWidth(CGFloat(max(1.5, width * zoom)))
            ctx.beginPath()
            ctx.move(to: p0)
            ctx.addLine(to: p1)
            let angle = atan2(p1.y - p0.y, p1.x - p0.x)
            let headLen = CGFloat(max(width * 3.5, 12.0) * zoom)
            let wing: CGFloat = 0.48
            ctx.move(to: p1)
            ctx.addLine(to: CGPoint(x: p1.x - headLen * cos(angle - wing), y: p1.y - headLen * sin(angle - wing)))
            ctx.move(to: p1)
            ctx.addLine(to: CGPoint(x: p1.x - headLen * cos(angle + wing), y: p1.y - headLen * sin(angle + wing)))
            ctx.strokePath()
        case .rect(let x0, let y0, let x1, let y1, let col, let width):
            let p0 = imageToView(Point2D(x: min(x0, x1), y: min(y0, y1)), in: dr)
            let p1 = imageToView(Point2D(x: max(x0, x1), y: max(y0, y1)), in: dr)
            SnipTheme.nsColor(col).setStroke()
            ctx.setLineWidth(CGFloat(max(1.5, width * zoom)))
            ctx.stroke(CGRect(x: p0.x, y: p0.y, width: p1.x - p0.x, height: p1.y - p0.y))
        case .blur(let x0, let y0, let x1, let y1):
            let p0 = imageToView(Point2D(x: min(x0, x1), y: min(y0, y1)), in: dr)
            let p1 = imageToView(Point2D(x: max(x0, x1), y: max(y0, y1)), in: dr)
            let r = CGRect(x: p0.x, y: p0.y, width: p1.x - p0.x, height: p1.y - p0.y)
            NSColor(white: 0.5, alpha: 0.55).setFill()
            ctx.fill(r)
            NSColor(white: 0.9, alpha: 0.9).setStroke()
            ctx.setLineWidth(1.0)
            ctx.stroke(r)
        }
    }

    private func drawPreviewStroke(pts: [Point2D], color: UInt32, alpha: CGFloat, width: Double, ctx: CGContext, dr: CGRect) {
        guard !pts.isEmpty else { return }
        SnipTheme.nsColor(color).withAlphaComponent(alpha).setStroke()
        SnipTheme.nsColor(color).withAlphaComponent(alpha).setFill()
        if pts.count == 1 {
            let p = imageToView(pts[0], in: dr)
            let r = CGFloat(max(1.0, width * 0.5))
            ctx.fillEllipse(in: CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2))
            return
        }
        ctx.setLineWidth(CGFloat(width))
        ctx.beginPath()
        let first = imageToView(pts[0], in: dr)
        ctx.move(to: first)
        for pt in pts.dropFirst() {
            ctx.addLine(to: imageToView(pt, in: dr))
        }
        ctx.strokePath()
    }

    // MARK: - Mouse & Keyboard

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        guard image != nil else { return }
        let pt = convert(event.locationInWindow, from: nil)

        if activeTool == .select {
            panning = true
            lastPanPoint = pt
            return
        }
        guard let imgPt = viewToImage(pt) else { return }
        drawingActive = true
        draftStart = imgPt
        draftEnd = imgPt
        draftPoints = [imgPt]
        if activeTool == .crop {
            cropBox = (imgPt.x, imgPt.y, imgPt.x, imgPt.y)
        }
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        if panning {
            panX += pt.x - lastPanPoint.x
            panY += pt.y - lastPanPoint.y
            lastPanPoint = pt
            needsDisplay = true
            return
        }
        guard drawingActive, let imgPt = viewToImage(pt) else { return }
        switch activeTool {
        case .pen, .highlighter:
            draftPoints.append(imgPt)
        case .arrow, .rect, .blur:
            draftEnd = imgPt
        case .crop:
            cropBox = (draftStart.x, draftStart.y, imgPt.x, imgPt.y)
        case .select:
            break
        }
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        if panning {
            panning = false
            return
        }
        guard drawingActive else { return }
        drawingActive = false
        let pt = convert(event.locationInWindow, from: nil)
        let imgPt = viewToImage(pt) ?? draftEnd

        switch activeTool {
        case .pen:
            doc.push(.pen(points: draftPoints, color: activeColor, width: penWidth))
        case .highlighter:
            doc.push(.highlighter(points: draftPoints, color: highlighterColor, width: 14.0))
        case .arrow:
            if hypot(imgPt.x - draftStart.x, imgPt.y - draftStart.y) >= 2.0 {
                doc.push(.arrow(start: draftStart, end: imgPt, color: activeColor, width: penWidth))
            }
        case .rect:
            if abs(imgPt.x - draftStart.x) >= 2.0 && abs(imgPt.y - draftStart.y) >= 2.0 {
                doc.push(.rect(x0: draftStart.x, y0: draftStart.y, x1: imgPt.x, y1: imgPt.y, color: activeColor, width: penWidth))
            }
        case .blur:
            if abs(imgPt.x - draftStart.x) >= 2.0 && abs(imgPt.y - draftStart.y) >= 2.0 {
                doc.push(.blur(x0: draftStart.x, y0: draftStart.y, x1: imgPt.x, y1: imgPt.y))
            }
        case .crop:
            let cb = (draftStart.x, draftStart.y, imgPt.x, imgPt.y)
            if abs(cb.2 - cb.0) >= 4.0 && abs(cb.3 - cb.1) >= 4.0 {
                cropBox = cb
            } else {
                cropBox = nil
            }
        case .select:
            break
        }
        draftPoints.removeAll()
        needsDisplay = true
        delegate?.canvasDidUpdateState(self)
    }

    func applyCropIfReady() {
        guard let cb = cropBox, let img = image else { return }
        let lx = max(0, Int(floor(min(cb.0, cb.2))))
        let ly = max(0, Int(floor(min(cb.1, cb.3))))
        let rx = min(img.width, Int(ceil(max(cb.0, cb.2))))
        let ry = min(img.height, Int(ceil(max(cb.1, cb.3))))
        let cw = rx - lx
        let ch = ry - ly
        cropBox = nil
        guard cw >= 4, ch >= 4, let cropped = ImageProcessor.crop(img, x: lx, y: ly, width: cw, height: ch) else {
            needsDisplay = true
            return
        }
        doc.offsetAfterCrop(cropX: Double(lx), cropY: Double(ly))
        image = cropped
        fitZoom()
        delegate?.canvasDidApplyCrop(self, cropRect: CGRect(x: lx, y: ly, width: cw, height: ch))
    }

    override func scrollWheel(with event: NSEvent) {
        if event.modifierFlags.contains(.command) || event.modifierFlags.contains(.control) {
            let factor = event.scrollingDeltaY > 0 ? 1.15 : (1.0 / 1.15)
            zoom = min(8.0, max(0.1, zoom * factor))
            delegate?.canvasDidUpdateState(self)
        } else {
            panX += event.scrollingDeltaX
            panY += event.scrollingDeltaY
            needsDisplay = true
        }
    }

    override func keyDown(with event: NSEvent) {
        if (event.keyCode == 36 || event.keyCode == 76) && activeTool == .crop && cropBox != nil { // Enter / Return
            applyCropIfReady()
        } else if event.keyCode == 53 && cropBox != nil { // Escape
            cropBox = nil
            needsDisplay = true
            delegate?.canvasDidUpdateState(self)
        } else {
            super.keyDown(with: event)
        }
    }
}
