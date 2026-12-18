import AppKit
import CoreGraphics
import MacSnipCore
import UniformTypeIdentifiers

final class SnipStatusBarView: NSView {
    static let height: CGFloat = 28.0
    var text: String = "Ready  |  Tool: Pen  |  Zoom: 100%" { didSet { needsDisplay = true } }
    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        let theme = SnipTheme.current(for: effectiveAppearance)
        theme.statusBg.setFill()
        bounds.fill()
        theme.borderHairline.setFill()
        NSRect(x: 0, y: 0, width: bounds.width, height: 1).fill()

        let para = NSMutableParagraphStyle()
        para.lineBreakMode = .byTruncatingTail
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 12.0),
            .foregroundColor: theme.textSecondary,
            .paragraphStyle: para
        ]
        (text as NSString).draw(in: NSRect(x: 12, y: 6, width: max(40, bounds.width - 24), height: 16), withAttributes: attrs)
    }
}

final class SnipRootView: NSView {
    var onLayout: (() -> Void)?
    override var isFlipped: Bool { true }
    override func layout() {
        super.layout()
        onLayout?()
    }
}

final class SnipWindowController: NSWindowController,
    NSWindowDelegate,
    SnipToolbarDelegate,
    EditorCanvasDelegate
{
    var config: SnipConfig
    private var statusText: String = "Ready"
    private var captureGeneration: UInt64 = 0
    private var overlayController: OverlayController?
    var allowWindowClose = false

    private let rootView = SnipRootView()
    private let toolbar = SnipToolbarView()
    private let canvas = EditorCanvasView()
    private let statusBar = SnipStatusBarView()

    init(config: SnipConfig) {
        self.config = config

        let window = NSWindow(
            contentRect: NSRect(x: 140, y: 140, width: 1080, height: 640),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Mac Snip"
        window.minSize = NSSize(width: 960, height: 420)
        window.isReleasedWhenClosed = false

        super.init(window: window)
        window.delegate = self

        toolbar.mode = config.mode
        toolbar.delaySecs = config.delaySecs
        toolbar.activeTool = .pen
        toolbar.activeColor = config.penColor
        canvas.activeTool = .pen
        canvas.activeColor = config.penColor
        canvas.penWidth = config.penWidth
        canvas.highlighterColor = config.highlighterColor

        toolbar.delegate = self
        canvas.delegate = self

        rootView.onLayout = { [weak self] in self?.layoutSubviews() }
        rootView.addSubview(toolbar)
        rootView.addSubview(canvas)
        rootView.addSubview(statusBar)
        window.contentView = rootView

        layoutSubviews()
        syncStatus()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) not supported")
    }

    private func layoutSubviews() {
        let w = rootView.bounds.width
        let h = rootView.bounds.height
        toolbar.frame = NSRect(x: 0, y: 0, width: w, height: SnipToolbarView.height)
        let canvasH = max(20, h - SnipToolbarView.height - SnipStatusBarView.height)
        canvas.frame = NSRect(x: 0, y: SnipToolbarView.height, width: w, height: canvasH)
        statusBar.frame = NSRect(x: 0, y: SnipToolbarView.height + canvasH, width: w, height: SnipStatusBarView.height)
    }

    private func syncStatus() {
        let zoomPct = Int((canvas.zoom * 100.0).rounded())
        statusBar.text = "\(statusText)  |  Tool: \(canvas.activeTool.label)  |  Zoom: \(zoomPct)%"
    }

    func currentBugReportState() -> BugReportStateSummary {
        let zoomPct = Int((canvas.zoom * 100.0).rounded())
        let imgSize = canvas.image.map { "\($0.width) × \($0.height) px" }
        return BugReportStateSummary(
            captureMode: config.mode,
            delaySeconds: config.delaySecs,
            annotationCount: canvas.doc.items.count,
            zoom: Double(zoomPct) / 100.0,
            canvasImageSize: imgSize,
            lastCrashReport: BugReportBuilder.readLastCrashReport()
        )
    }

    func triggerCaptureFlow(overrideDelay: Int? = nil) {
        let delay = overrideDelay ?? config.delaySecs
        DiagnosticLog.shared.record("Capture triggered (mode=\(config.mode.rawValue), delay=\(delay)s)")
        captureGeneration += 1
        let gen = captureGeneration
        if delay > 0 {
            statusText = "Capturing in \(delay)s..."
            syncStatus()
            DispatchQueue.main.asyncAfter(deadline: .now() + .seconds(delay)) { [weak self] in
                guard let self = self, self.captureGeneration == gen else { return }
                self.executeCaptureNow()
            }
        } else {
            executeCaptureNow()
        }
    }

    private func executeCaptureNow() {
        let wasVisible = window?.isVisible ?? false
        window?.orderOut(nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(200)) { [weak self] in
            guard let self = self else { return }
            CaptureEngine.captureAllDisplays { result in
                switch result {
                case .failure(let error):
                    if wasVisible {
                        self.showEditorWindow()
                    }
                    DiagnosticLog.shared.record("Capture failed: \(error.localizedDescription)")
                    self.statusText = "Capture failed: \(error.localizedDescription)"
                    self.syncStatus()
                case .success(let captures):
                    if self.config.mode == .fullscreen {
                        if let composite = CaptureEngine.compositeAllDisplays(captures) {
                            self.setCapturedImage(composite)
                        } else {
                            DiagnosticLog.shared.record("Capture failed: unable to composite fullscreen displays")
                            self.statusText = "Capture failed"
                            self.syncStatus()
                        }
                        self.showEditorWindow()
                        return
                    }
                    let windowsList = self.config.mode == .window ? CaptureEngine.enumerateVisibleWindows() : []
                    self.overlayController?.closeAll()
                    let overlay = OverlayController()
                    self.overlayController = overlay
                    overlay.present(captures: captures, mode: self.config.mode, windowsList: windowsList) { [weak self] cropped in
                        guard let self = self else { return }
                        self.overlayController = nil
                        if let img = cropped {
                            self.setCapturedImage(img)
                        } else {
                            DiagnosticLog.shared.record("Capture cancelled by user")
                            self.statusText = "Capture cancelled"
                            self.syncStatus()
                        }
                        self.showEditorWindow()
                    }
                }
            }
        }
    }

    private func setCapturedImage(_ img: CGImage) {
        canvas.doc.clear()
        canvas.cropBox = nil
        canvas.image = img
        canvas.fitZoom()
        DiagnosticLog.shared.record("Captured image \(img.width)x\(img.height)")
        statusText = "Captured \(img.width) × \(img.height) px"
        syncStatus()
    }

    func showEditorWindow() {
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func flattenedImage() -> CGImage? {
        guard let base = canvas.image else { return nil }
        return ImageProcessor.flatten(image: base, annotations: canvas.doc.items)
    }

    // MARK: - Actions

    @objc func actionNewSnip(_ sender: Any?) {
        triggerCaptureFlow(overrideDelay: nil)
    }

    @objc func actionCopy(_ sender: Any?) {
        guard let img = flattenedImage(), let png = ImageProcessor.encode(img, format: .png) else {
            statusText = "Nothing to copy"
            syncStatus()
            return
        }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setData(png, forType: .png)
        let nsImg = NSImage(cgImage: img, size: NSSize(width: img.width, height: img.height))
        if let tiff = nsImg.tiffRepresentation {
            pb.setData(tiff, forType: .tiff)
        }
        statusText = "Copied image to clipboard (PNG + TIFF)"
        DiagnosticLog.shared.record("Copied image to clipboard (\(img.width)x\(img.height), annotations=\(canvas.doc.items.count))")
        syncStatus()
    }

    @objc func actionSave(_ sender: Any?) {
        guard let img = flattenedImage() else {
            statusText = "Nothing to save"
            syncStatus()
            return
        }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Screenshot.png"
        panel.allowedContentTypes = [.png, .jpeg]
        panel.allowsOtherFileTypes = true
        if panel.runModal() == .OK, let url = panel.url {
            let fmt = ImageExportFormat.from(url: url)
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                guard let data = ImageProcessor.encode(img, format: fmt) else {
                    DispatchQueue.main.async {
                        guard let self = self else { return }
                        self.statusText = "Failed to encode image"
                        DiagnosticLog.shared.record("Save failed: image encoding returned nil")
                        self.syncStatus()
                    }
                    return
                }
                do {
                    try data.write(to: url, options: .atomic)
                    DispatchQueue.main.async {
                        guard let self = self else { return }
                        self.statusText = "Saved to \(url.lastPathComponent)"
                        DiagnosticLog.shared.record("Saved image as \(fmt) (\(data.count) bytes)")
                        self.syncStatus()
                    }
                } catch {
                    let errorMessage = error.localizedDescription
                    DispatchQueue.main.async {
                        guard let self = self else { return }
                        self.statusText = "Save failed: \(errorMessage)"
                        DiagnosticLog.shared.record("Save failed: \(errorMessage)")
                        self.syncStatus()
                    }
                }
            }
        }
    }

    @objc func actionOcr(_ sender: Any?) {
        guard let img = flattenedImage() else {
            statusText = "Nothing to OCR"
            syncStatus()
            return
        }
        statusText = "Running Vision OCR..."
        DiagnosticLog.shared.record("OCR started (\(img.width)x\(img.height))")
        syncStatus()
        OcrEngine.recognizeText(in: img) { [weak self] result in
            guard let self = self else { return }
            switch result {
            case .failure(let err):
                self.statusText = "OCR failed: \(err.localizedDescription)"
                DiagnosticLog.shared.record("OCR failed: \(err.localizedDescription)")
            case .success(let text):
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.isEmpty {
                    self.statusText = "OCR found no text"
                    DiagnosticLog.shared.record("OCR completed: 0 words found")
                } else {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(trimmed, forType: .string)
                    let words = trimmed.split(whereSeparator: { $0.isWhitespace }).count
                    self.statusText = "OCR copied \(words) words to clipboard"
                    DiagnosticLog.shared.record("OCR completed: \(words) words copied to clipboard")
                }
            }
            self.syncStatus()
        }
    }

    @objc func actionUndo(_ sender: Any?) {
        if canvas.doc.undo() {
            canvas.needsDisplay = true
            statusText = "Undo"
            syncStatus()
        }
    }

    @objc func actionRedo(_ sender: Any?) {
        if canvas.doc.redo() {
            canvas.needsDisplay = true
            statusText = "Redo"
            syncStatus()
        }
    }

    // MARK: - Delegates

    func toolbar(_ toolbar: SnipToolbarView, didTrigger action: SnipToolbarAction) {
        switch action {
        case .newSnip:
            triggerCaptureFlow(overrideDelay: nil)
        case .cycleMode:
            config.mode = config.mode.next()
            toolbar.mode = config.mode
            try? config.save()
            statusText = "Mode: \(config.mode.rawValue)"
            syncStatus()
        case .cycleDelay:
            config.cycleDelay()
            toolbar.delaySecs = config.delaySecs
            try? config.save()
            statusText = "Delay: \(config.delaySecs)s"
            syncStatus()
        case .selectTool(let tool):
            canvas.activeTool = tool
            toolbar.activeTool = tool
            if tool == .crop {
                statusText = "Drag crop area, press Enter to apply or Esc to cancel"
            } else {
                statusText = "Tool: \(tool.label)"
            }
            syncStatus()
        case .selectColor(let color):
            canvas.activeColor = color
            toolbar.activeColor = color
            statusText = "Color selected"
            syncStatus()
        case .undo:
            actionUndo(nil)
        case .redo:
            actionRedo(nil)
        case .zoomOut:
            canvas.zoom = max(0.1, canvas.zoom * 0.8)
            syncStatus()
        case .zoomReset:
            canvas.resetZoom()
            syncStatus()
        case .zoomIn:
            canvas.zoom = min(8.0, canvas.zoom * 1.25)
            syncStatus()
        case .ocr:
            actionOcr(nil)
        case .save:
            actionSave(nil)
        case .copy:
            actionCopy(nil)
        }
    }

    func canvasDidUpdateState(_ canvas: EditorCanvasView) {
        syncStatus()
    }

    func canvasDidApplyCrop(_ canvas: EditorCanvasView, cropRect: CGRect) {
        statusText = "Cropped to \(Int(cropRect.width)) × \(Int(cropRect.height)) px"
        DiagnosticLog.shared.record("Cropped image to \(Int(cropRect.width))x\(Int(cropRect.height))")
        syncStatus()
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if !allowWindowClose && config.minimizeToTray {
            sender.orderOut(nil)
            return false
        }
        return true
    }
}
