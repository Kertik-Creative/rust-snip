import AppKit
import CoreGraphics
import MacSnipCore

final class OverlayView: NSView {
    let capture: DisplayCapture
    let mode: CaptureMode
    let windows: [WindowCaptureCandidate]

    var dragStart: CGPoint?
    var dragCurrent: CGPoint?
    var hoveredWindowRect: CGRect? // in local flipped view coordinates (points)

    var onFinish: ((CGImage?) -> Void)?

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    init(capture: DisplayCapture, mode: CaptureMode, windows: [WindowCaptureCandidate]) {
        self.capture = capture
        self.mode = mode
        self.windows = windows
        super.init(frame: NSRect(origin: .zero, size: capture.screen.frame.size))
        let ta = NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(ta)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) not supported")
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .crosshair)
    }

    private var selectionRect: CGRect? {
        switch mode {
        case .rect:
            guard let s = dragStart, let c = dragCurrent else { return nil }
            let x = max(0, min(s.x, c.x))
            let y = max(0, min(s.y, c.y))
            let maxX = min(bounds.width, max(s.x, c.x))
            let maxY = min(bounds.height, max(s.y, c.y))
            let w = maxX - x
            let h = maxY - y
            if w < 4 || h < 4 { return nil }
            return CGRect(x: x, y: y, width: w, height: h)
        case .window:
            return hoveredWindowRect
        case .fullscreen:
            return bounds
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }

        // Draw frozen desktop image filling the display
        ctx.saveGState()
        ctx.translateBy(x: 0, y: bounds.height)
        ctx.scaleBy(x: 1, y: -1)
        ctx.interpolationQuality = .none
        ctx.draw(capture.image, in: bounds)
        ctx.restoreGState()

        let scrim = NSColor.black.withAlphaComponent(0.45)

        if let sel = selectionRect {
            scrim.setFill()
            // Top, bottom, left, right scrim around clear cutout
            ctx.fill(CGRect(x: 0, y: 0, width: bounds.width, height: sel.minY))
            ctx.fill(CGRect(x: 0, y: sel.maxY, width: bounds.width, height: max(0, bounds.height - sel.maxY)))
            ctx.fill(CGRect(x: 0, y: sel.minY, width: sel.minX, height: sel.height))
            ctx.fill(CGRect(x: sel.maxX, y: sel.minY, width: max(0, bounds.width - sel.maxX), height: sel.height))

            // Fluent Blue #0078D4 2px border
            SnipTheme.nsColor(0xFF00_78D4).setStroke()
            let path = NSBezierPath(rect: sel)
            path.lineWidth = 2.0
            path.stroke()

            // Dimension badge in pixel size
            let scaleX = CGFloat(capture.image.width) / max(1, bounds.width)
            let scaleY = CGFloat(capture.image.height) / max(1, bounds.height)
            let pw = Int((sel.width * scaleX).rounded())
            let ph = Int((sel.height * scaleY).rounded())
            let badgeY = sel.minY >= 30.0 ? sel.minY - 28.0 : sel.minY + 6.0
            let badgeRect = CGRect(x: sel.minX + 4.0, y: badgeY, width: min(124.0, max(60.0, bounds.width - sel.minX - 8.0)), height: 22.0)

            NSColor(white: 0.1, alpha: 0.88).setFill()
            NSBezierPath(roundedRect: badgeRect, xRadius: 4, yRadius: 4).fill()

            let para = NSMutableParagraphStyle()
            para.alignment = .center
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 12, weight: .medium),
                .foregroundColor: NSColor.white,
                .paragraphStyle: para
            ]
            ("\(pw) × \(ph)" as NSString).draw(in: CGRect(x: badgeRect.minX, y: badgeRect.minY + 3, width: badgeRect.width, height: 18), withAttributes: attrs)
        } else {
            scrim.setFill()
            ctx.fill(bounds)

            let hintText: String
            switch mode {
            case .rect: hintText = "Drag to select region  •  Esc to cancel"
            case .window: hintText = "Click a window to capture  •  Esc to cancel"
            case .fullscreen: hintText = "Click to capture"
            }

            let pillW: CGFloat = 340
            let pillRect = CGRect(x: max(16, (bounds.width - pillW) * 0.5), y: 24, width: min(pillW, bounds.width - 32), height: 34)
            NSColor(white: 0.12, alpha: 0.9).setFill()
            NSBezierPath(roundedRect: pillRect, xRadius: 8, yRadius: 8).fill()

            let para = NSMutableParagraphStyle()
            para.alignment = .center
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 12.5, weight: .medium),
                .foregroundColor: NSColor.white,
                .paragraphStyle: para
            ]
            (hintText as NSString).draw(in: CGRect(x: pillRect.minX, y: pillRect.minY + 9, width: pillRect.width, height: 18), withAttributes: attrs)
        }
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { // Escape
            onFinish?(nil)
        }
    }

    override func rightMouseDown(with event: NSEvent) {
        onFinish?(nil)
    }

    override func mouseMoved(with event: NSEvent) {
        guard mode == .window else { return }
        let pt = convert(event.locationInWindow, from: nil)
        let qx = capture.quartzFrame.minX + pt.x
        let qy = capture.quartzFrame.minY + pt.y
        if let found = windows.first(where: { $0.quartzBounds.contains(CGPoint(x: qx, y: qy)) }) {
            let localRect = CGRect(
                x: found.quartzBounds.minX - capture.quartzFrame.minX,
                y: found.quartzBounds.minY - capture.quartzFrame.minY,
                width: found.quartzBounds.width,
                height: found.quartzBounds.height
            ).intersection(bounds)
            hoveredWindowRect = (localRect.width >= 4 && localRect.height >= 4) ? localRect : nil
        } else {
            hoveredWindowRect = nil
        }
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        if mode == .window {
            if let rect = hoveredWindowRect {
                finishWithLocalRect(rect)
            } else {
                onFinish?(nil)
            }
            return
        }
        if mode == .fullscreen {
            onFinish?(capture.image)
            return
        }
        dragStart = pt
        dragCurrent = pt
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard mode == .rect, dragStart != nil else { return }
        dragCurrent = convert(event.locationInWindow, from: nil)
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        guard mode == .rect else { return }
        dragCurrent = convert(event.locationInWindow, from: nil)
        if let rect = selectionRect {
            finishWithLocalRect(rect)
        } else {
            onFinish?(nil)
        }
    }

    private func finishWithLocalRect(_ rect: CGRect) {
        let scaleX = CGFloat(capture.image.width) / max(1, bounds.width)
        let scaleY = CGFloat(capture.image.height) / max(1, bounds.height)
        let px = Int((rect.minX * scaleX).rounded())
        let py = Int((rect.minY * scaleY).rounded())
        let pw = Int((rect.width * scaleX).rounded())
        let ph = Int((rect.height * scaleY).rounded())
        guard pw >= 4, ph >= 4 else {
            onFinish?(nil)
            return
        }
        onFinish?(ImageProcessor.crop(capture.image, x: px, y: py, width: pw, height: ph))
    }
}

final class OverlayWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

final class OverlayController {
    private var windows: [OverlayWindow] = []
    private var completed = false

    func present(captures: [DisplayCapture], mode: CaptureMode, windowsList: [WindowCaptureCandidate], completion: @escaping (CGImage?) -> Void) {
        for cap in captures {
            let win = OverlayWindow(
                contentRect: NSRect(origin: .zero, size: cap.screen.frame.size),
                styleMask: [.borderless],
                backing: .buffered,
                defer: false,
                screen: cap.screen
            )
            win.setFrame(cap.screen.frame, display: true)
            win.isReleasedWhenClosed = false
            win.level = .screenSaver
            win.isOpaque = true
            win.hasShadow = false
            win.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            win.acceptsMouseMovedEvents = true

            let view = OverlayView(capture: cap, mode: mode, windows: windowsList)
            view.onFinish = { [weak self] image in
                guard let self = self, !self.completed else { return }
                self.completed = true
                self.closeAll()
                completion(image)
            }
            win.contentView = view
            win.makeKeyAndOrderFront(nil)
            win.makeFirstResponder(view)
            self.windows.append(win)
        }
        NSApp.activate(ignoringOtherApps: true)
    }

    func closeAll() {
        for w in windows {
            w.orderOut(nil)
            w.close()
        }
        windows.removeAll()
    }

    deinit {
        closeAll()
    }
}
