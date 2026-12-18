import AppKit
import MacSnipCore

final class SnipAppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation {
    private var windowController: SnipWindowController!
    private var bugReporterController: BugReporterWindowController?
    private var statusItem: NSStatusItem?
    private var hotkeyManager: HotkeyManager?
    private var ipcServer: SnipIpcServer?

    let startHidden: Bool
    let triggerSnip: Bool
    let smokeExitMs: Int?

    init(startHidden: Bool, triggerSnip: Bool, smokeExitMs: Int?) {
        self.startHidden = startHidden
        self.triggerSnip = triggerSnip
        self.smokeExitMs = smokeExitMs
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let cfg = SnipConfig.load()
        DiagnosticLog.shared.record("App launched (startHidden=\(startHidden), mode=\(cfg.mode.rawValue), delay=\(cfg.delaySecs)s)")
        if BugReportBuilder.readLastCrashReport() != nil {
            DiagnosticLog.shared.record("Previous uncaught exception log found in last-crash.txt")
        }
        windowController = SnipWindowController(config: cfg)
        buildMainMenu()

        let isSmoke = (smokeExitMs != nil)
        if !isSmoke {
            setupMenuBarItem()
            if cfg.hotkeyEnabled {
                let hk = HotkeyManager { [weak self] in
                    self?.windowController.triggerCaptureFlow(overrideDelay: 0)
                }
                hk.registerCtrlShiftS()
                hotkeyManager = hk
            }
            let server = SnipIpcServer { [weak self] cmd in
                DispatchQueue.main.async {
                    self?.handleIpc(cmd)
                }
            }
            server.start()
            ipcServer = server
        }

        if triggerSnip && !isSmoke {
            windowController.triggerCaptureFlow(overrideDelay: 0)
        } else if !startHidden {
            windowController.showEditorWindow()
        }

        if let ms = smokeExitMs {
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(ms)) {
                self.windowController.allowWindowClose = true
                self.windowController.window?.close()
                NSApp.terminate(nil)
            }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        hotkeyManager?.unregister()
        ipcServer?.stop()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        windowController.showEditorWindow()
        return true
    }

    private func handleIpc(_ cmd: SnipIpcCommand) {
        DiagnosticLog.shared.record("IPC command received: \(cmd.rawValue)")
        switch cmd {
        case .activate:
            windowController.showEditorWindow()
        case .captureRect:
            windowController.config.mode = .rect
            windowController.triggerCaptureFlow(overrideDelay: 0)
        case .captureFullscreen:
            windowController.config.mode = .fullscreen
            windowController.triggerCaptureFlow(overrideDelay: 0)
        }
    }

    private func setupMenuBarItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let btn = item.button {
            btn.image = NSImage(systemSymbolName: "camera.viewfinder", accessibilityDescription: "Mac Snip")
            btn.toolTip = "Mac Snip (Ctrl+Shift+S)"
        }
        let menu = NSMenu()
        menu.addItem(withTitle: "New Snip (Ctrl+Shift+S)", action: #selector(menuNewSnip), keyEquivalent: "")
        menu.addItem(withTitle: "New Snip (3s delay)", action: #selector(menuDelay3), keyEquivalent: "")
        menu.addItem(withTitle: "New Snip (5s delay)", action: #selector(menuDelay5), keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(withTitle: "Open Mac Snip", action: #selector(menuOpenEditor), keyEquivalent: "")
        let reportItem = menu.addItem(withTitle: "Report a Bug...", action: #selector(menuReportBug), keyEquivalent: "")
        reportItem.target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit", action: #selector(menuQuit), keyEquivalent: "")
        item.menu = menu
        statusItem = item
    }

    @objc private func menuNewSnip() { windowController.triggerCaptureFlow(overrideDelay: 0) }
    @objc private func menuDelay3() { windowController.triggerCaptureFlow(overrideDelay: 3) }
    @objc private func menuDelay5() { windowController.triggerCaptureFlow(overrideDelay: 5) }
    @objc private func menuOpenEditor() { windowController.showEditorWindow() }
    @objc private func menuReportBug() {
        if bugReporterController == nil {
            bugReporterController = BugReporterWindowController()
        }
        DiagnosticLog.shared.record("Opened Bug Reporter")
        bugReporterController?.showReporter(state: windowController.currentBugReportState())
    }
    @objc private func menuQuit() {
        windowController.allowWindowClose = true
        NSApp.terminate(nil)
    }

    private var activeTextView: NSTextView? {
        NSApp.keyWindow?.firstResponder as? NSTextView
    }

    private var isEditorWindowKey: Bool {
        guard let editorWindow = windowController?.window else { return false }
        return NSApp.keyWindow === editorWindow
    }

    @objc private func menuUndo(_ sender: Any?) {
        if let tv = activeTextView {
            if tv.allowsUndo {
                tv.undoManager?.undo()
            }
            return
        }
        if isEditorWindowKey {
            windowController.actionUndo(sender)
        }
    }

    @objc private func menuRedo(_ sender: Any?) {
        if let tv = activeTextView {
            if tv.allowsUndo {
                tv.undoManager?.redo()
            }
            return
        }
        if isEditorWindowKey {
            windowController.actionRedo(sender)
        }
    }

    @objc private func menuCopy(_ sender: Any?) {
        if let tv = activeTextView {
            tv.copy(sender)
            return
        }
        if isEditorWindowKey {
            windowController.actionCopy(sender)
        }
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        switch menuItem.action {
        case #selector(menuUndo(_:)):
            if let tv = activeTextView {
                return tv.allowsUndo && (tv.undoManager?.canUndo ?? false)
            }
            return isEditorWindowKey
        case #selector(menuRedo(_:)):
            if let tv = activeTextView {
                return tv.allowsUndo && (tv.undoManager?.canRedo ?? false)
            }
            return isEditorWindowKey
        case #selector(menuCopy(_:)):
            if let tv = activeTextView {
                return tv.selectedRanges.contains { $0.rangeValue.length > 0 }
            }
            return isEditorWindowKey
        default:
            return true
        }
    }

    private func buildMainMenu() {
        let mainMenu = NSMenu()

        let appItem = NSMenuItem()
        mainMenu.addItem(appItem)
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "About Mac Snip", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Quit Mac Snip", action: #selector(menuQuit), keyEquivalent: "q")
        appItem.submenu = appMenu

        let fileItem = NSMenuItem(title: "File", action: nil, keyEquivalent: "")
        mainMenu.addItem(fileItem)
        let fileMenu = NSMenu(title: "File")
        fileMenu.addItem(withTitle: "New Snip", action: #selector(SnipWindowController.actionNewSnip(_:)), keyEquivalent: "n")
        fileMenu.addItem(withTitle: "Save...", action: #selector(SnipWindowController.actionSave(_:)), keyEquivalent: "s")
        fileItem.submenu = fileMenu

        let editItem = NSMenuItem(title: "Edit", action: nil, keyEquivalent: "")
        mainMenu.addItem(editItem)
        let editMenu = NSMenu(title: "Edit")
        let undoItem = editMenu.addItem(withTitle: "Undo", action: #selector(menuUndo(_:)), keyEquivalent: "z")
        undoItem.target = self
        let redo = editMenu.addItem(withTitle: "Redo", action: #selector(menuRedo(_:)), keyEquivalent: "Z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        redo.target = self
        let redoCtrlY = editMenu.addItem(withTitle: "Redo (Ctrl+Y)", action: #selector(menuRedo(_:)), keyEquivalent: "y")
        redoCtrlY.keyEquivalentModifierMask = [.control]
        redoCtrlY.target = self
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        let copyItem = editMenu.addItem(withTitle: "Copy", action: #selector(menuCopy(_:)), keyEquivalent: "c")
        copyItem.target = self
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "Run OCR", action: #selector(SnipWindowController.actionOcr(_:)), keyEquivalent: "")
        editItem.submenu = editMenu

        let helpItem = NSMenuItem(title: "Help", action: nil, keyEquivalent: "")
        mainMenu.addItem(helpItem)
        let helpMenu = NSMenu(title: "Help")
        let reportBugItem = helpMenu.addItem(
            withTitle: "Report a Bug...",
            action: #selector(menuReportBug),
            keyEquivalent: "b"
        )
        reportBugItem.keyEquivalentModifierMask = [.command, .option]
        reportBugItem.target = self
        helpItem.submenu = helpMenu

        NSApp.mainMenu = mainMenu
    }
}

// MARK: - Entrypoint

let args = Array(CommandLine.arguments.dropFirst())
var startHidden = false
var triggerSnip = false
var smokeExitMs: Int? = nil

var idx = 0
while idx < args.count {
    let arg = args[idx]
    if arg == "--tray" {
        startHidden = true
    } else if arg == "--snip" {
        triggerSnip = true
    } else if arg == "--smoke-exit-ms" {
        if idx + 1 < args.count, let ms = Int(args[idx + 1]) {
            smokeExitMs = ms
            idx += 1
        }
    }
    idx += 1
}

if smokeExitMs == nil {
    let cmd: SnipIpcCommand = triggerSnip ? .captureRect : .activate
    if SnipIpc.trySend(cmd) {
        exit(0)
    }
}

BugReportBuilder.installUncaughtExceptionHandler()

let app = NSApplication.shared
app.setActivationPolicy(.regular)
let delegate = SnipAppDelegate(startHidden: startHidden, triggerSnip: triggerSnip, smokeExitMs: smokeExitMs)
app.delegate = delegate
app.run()
