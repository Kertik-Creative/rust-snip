import AppKit
import Foundation
import MachO

private enum SetupAction {
    case interactive
    case install
    case uninstall
    case launchOnly
}

private struct SetupOptions {
    var action: SetupAction = .interactive
    var silent: Bool = false
    var launchAfter: Bool = false
    var purgeData: Bool = false
    var targetDir: URL?
}

private enum SetupError: LocalizedError {
    case missingPayload
    case commandFailed(String)
    case notInstalled(URL)

    var errorDescription: String? {
        switch self {
        case .missingPayload:
            return "Could not locate Mac Snip.app payload (embedded archive or adjacent bundle)."
        case .commandFailed(let detail):
            return detail
        case .notInstalled(let url):
            return "Mac Snip.app is not installed at \(url.path)."
        }
    }
}

private enum MacSnipSetup {
    static let appBundleName = "Mac Snip.app"

    static func userApplicationsDir() -> URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications", isDirectory: true)
    }

    static func systemApplicationsDir() -> URL {
        URL(fileURLWithPath: "/Applications", isDirectory: true)
    }

    static func logsDir() -> URL {
        let library = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library", isDirectory: true)
        return library.appendingPathComponent("Logs/MacSnip", isDirectory: true)
    }

    static func appSupportDir() -> URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
        return appSupport.appendingPathComponent("MacSnip", isDirectory: true)
    }

    static func parseArgs(_ args: [String]) -> SetupOptions? {
        var opts = SetupOptions()
        var i = 0
        while i < args.count {
            switch args[i] {
            case "--install":
                opts.action = .install
            case "--uninstall":
                opts.action = .uninstall
            case "--silent":
                opts.silent = true
            case "--launch":
                opts.launchAfter = true
                if opts.action == .interactive {
                    opts.action = .launchOnly
                }
            case "--purge":
                opts.purgeData = true
            case "--target-dir":
                guard i + 1 < args.count else {
                    fputs("Error: --target-dir requires a path argument.\n", stderr)
                    return nil
                }
                i += 1
                let expanded = NSString(string: args[i]).expandingTildeInPath
                opts.targetDir = URL(fileURLWithPath: expanded, isDirectory: true)
            case "--help", "-h":
                printUsage()
                exit(0)
            default:
                fputs("Unknown option: \(args[i])\n", stderr)
                printUsage()
                return nil
            }
            i += 1
        }
        return opts
    }

    static func printUsage() {
        print("""
        Mac Snip Setup (mac-snip-setup)
        Usage:
          mac-snip-setup                        Launch interactive GUI installer
          mac-snip-setup --install [options]    Install Mac Snip.app
          mac-snip-setup --uninstall [options]  Remove Mac Snip.app

        Options:
          --target-dir <dir>   Target Applications directory (default: ~/Applications)
          --launch             Launch Mac Snip.app after installation (or alone)
          --purge              Also remove ~/Library/Logs/MacSnip and Application Support on uninstall
          --silent             Suppress GUI dialogs (CLI output only)
          -h, --help           Show this help message
        """)
    }

    static func runProcess(_ executable: String, arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments

        let errPipe = Pipe()
        process.standardError = errPipe
        process.standardOutput = FileHandle.nullDevice

        try process.run()
        let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()

        if process.terminationStatus != 0 {
            let errMsg = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let fallback = "\(executable) exited with status \(process.terminationStatus)"
            throw SetupError.commandFailed(errMsg.isEmpty ? fallback : errMsg)
        }
    }

    static func runPrivilegedShell(_ shellCommand: String) throws {
        let escaped = shellCommand
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        let script = "do shell script \"\(escaped)\" with administrator privileges"
        try runProcess("/usr/bin/osascript", arguments: ["-e", script])
    }

    static func shellQuoted(_ path: String) -> String {
        "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    static func embeddedAppZipData() -> Data? {
        guard let header = _dyld_get_image_header(0) else {
            return nil
        }
        var sectionSize: UInt = 0
        let ptr: UnsafeMutablePointer<UInt8>? = header.withMemoryRebound(to: mach_header_64.self, capacity: 1) { header64 in
            getsectiondata(header64, "__DATA", "__app_zip", &sectionSize)
        }
        guard let bytes = ptr, sectionSize > 0 else {
            return nil
        }
        return Data(bytes: bytes, count: Int(sectionSize))
    }

    static func resolveAppSource(tempDir: URL) throws -> URL {
        if let zipData = embeddedAppZipData() {
            let zipURL = tempDir.appendingPathComponent("MacSnipApp.zip")
            let extractDir = tempDir.appendingPathComponent("extracted", isDirectory: true)
            try FileManager.default.createDirectory(at: extractDir, withIntermediateDirectories: true)
            try zipData.write(to: zipURL, options: .atomic)
            try runProcess("/usr/bin/ditto", arguments: ["-x", "-k", zipURL.path, extractDir.path])
            let extractedApp = extractDir.appendingPathComponent(appBundleName, isDirectory: true)
            if FileManager.default.fileExists(atPath: extractedApp.path) {
                return extractedApp
            }
        }

        let rawExeURL = Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0])
        let exeURL = rawExeURL.resolvingSymlinksInPath()
        let exeDir = exeURL.deletingLastPathComponent()
        let candidates = [
            exeDir.appendingPathComponent(appBundleName, isDirectory: true),
            exeDir.deletingLastPathComponent().appendingPathComponent(appBundleName, isDirectory: true)
        ]
        for candidate in candidates where FileManager.default.fileExists(atPath: candidate.path) {
            return candidate
        }

        throw SetupError.missingPayload
    }

    @discardableResult
    static func installApp(to targetDir: URL, allowAdminPrompt: Bool) throws -> URL {
        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory.appendingPathComponent("mac-snip-setup-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempDir) }

        let sourceApp = try resolveAppSource(tempDir: tempDir)
        let destApp = targetDir.appendingPathComponent(appBundleName, isDirectory: true)

        do {
            try fm.createDirectory(at: targetDir, withIntermediateDirectories: true)
            if fm.fileExists(atPath: destApp.path) {
                try fm.removeItem(at: destApp)
            }
            try runProcess("/usr/bin/ditto", arguments: [sourceApp.path, destApp.path])
        } catch {
            guard allowAdminPrompt else {
                throw error
            }
            let cmd = "mkdir -p \(shellQuoted(targetDir.path)) && rm -rf \(shellQuoted(destApp.path)) && /usr/bin/ditto \(shellQuoted(sourceApp.path)) \(shellQuoted(destApp.path))"
            try runPrivilegedShell(cmd)
        }

        guard fm.fileExists(atPath: destApp.path) else {
            throw SetupError.commandFailed("Installation completed but \(destApp.path) was not found.")
        }
        return destApp
    }

    @discardableResult
    static func uninstallApp(from targetDir: URL, purgeData: Bool, allowAdminPrompt: Bool) throws -> Bool {
        let fm = FileManager.default
        let destApp = targetDir.appendingPathComponent(appBundleName, isDirectory: true)
        var removedApp = false

        if fm.fileExists(atPath: destApp.path) {
            do {
                try fm.removeItem(at: destApp)
            } catch {
                guard allowAdminPrompt else {
                    throw error
                }
                try runPrivilegedShell("rm -rf \(shellQuoted(destApp.path))")
            }
            removedApp = true
        }

        if purgeData {
            for dir in [logsDir(), appSupportDir()] where fm.fileExists(atPath: dir.path) {
                try? fm.removeItem(at: dir)
            }
        }
        return removedApp
    }

    static func launchApp(at appURL: URL) throws {
        guard FileManager.default.fileExists(atPath: appURL.path) else {
            throw SetupError.notInstalled(appURL)
        }
        try runProcess("/usr/bin/open", arguments: [appURL.path])
    }

    // MARK: - Interactive GUI

    static func runInteractiveGUI() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.activate(ignoringOtherApps: true)

        let fm = FileManager.default
        let userApp = userApplicationsDir().appendingPathComponent(appBundleName)
        let sysApp = systemApplicationsDir().appendingPathComponent(appBundleName)

        var statusLines: [String] = []
        if fm.fileExists(atPath: userApp.path) {
            statusLines.append("• Found in ~/Applications/Mac Snip.app")
        }
        if fm.fileExists(atPath: sysApp.path) {
            statusLines.append("• Found in /Applications/Mac Snip.app")
        }
        if statusLines.isEmpty {
            statusLines.append("• Mac Snip is not currently installed.")
        }

        let alert = NSAlert()
        alert.messageText = "Mac Snip Setup"
        alert.informativeText = """
        Install, launch, or uninstall Mac Snip (native screenshot, annotation, OCR, and Bug Reporter utility).

        Status:
        \(statusLines.joined(separator: "\n"))

        Note: macOS prompts for Screen Recording permission on first capture.
        """
        alert.alertStyle = .informational
        alert.addButton(withTitle: "Install")
        alert.addButton(withTitle: "Launch")
        alert.addButton(withTitle: "Uninstall")
        alert.addButton(withTitle: "Cancel")

        let accessory = NSView(frame: NSRect(x: 0, y: 0, width: 340, height: 56))
        let destLabel = NSTextField(labelWithString: "Destination:")
        destLabel.frame = NSRect(x: 0, y: 32, width: 80, height: 20)
        destLabel.font = .systemFont(ofSize: 12, weight: .medium)

        let destPopup = NSPopUpButton(frame: NSRect(x: 84, y: 28, width: 256, height: 26), pullsDown: false)
        destPopup.addItems(withTitles: [
            "~/Applications (Current User, no admin)",
            "/Applications (All Users)"
        ])

        let purgeCheckbox = NSButton(
            checkboxWithTitle: "Also remove logs & settings when uninstalling",
            target: nil,
            action: nil
        )
        purgeCheckbox.frame = NSRect(x: 0, y: 2, width: 340, height: 20)
        purgeCheckbox.state = .off

        accessory.addSubview(destLabel)
        accessory.addSubview(destPopup)
        accessory.addSubview(purgeCheckbox)
        alert.accessoryView = accessory

        let response = alert.runModal()
        let selectedDir = destPopup.indexOfSelectedItem == 1 ? systemApplicationsDir() : userApplicationsDir()
        let selectedApp = selectedDir.appendingPathComponent(appBundleName)

        do {
            switch response {
            case .alertFirstButtonReturn:
                let installedURL = try installApp(to: selectedDir, allowAdminPrompt: true)
                let done = NSAlert()
                done.messageText = "Mac Snip Installed"
                done.informativeText = "Installed to \(installedURL.path)."
                done.addButton(withTitle: "Launch Mac Snip")
                done.addButton(withTitle: "Done")
                if done.runModal() == .alertFirstButtonReturn {
                    try launchApp(at: installedURL)
                }

            case .alertSecondButtonReturn:
                let launchTarget: URL
                if fm.fileExists(atPath: selectedApp.path) {
                    launchTarget = selectedApp
                } else if fm.fileExists(atPath: userApp.path) {
                    launchTarget = userApp
                } else if fm.fileExists(atPath: sysApp.path) {
                    launchTarget = sysApp
                } else {
                    launchTarget = selectedApp
                }
                try launchApp(at: launchTarget)

            case .alertThirdButtonReturn:
                let removed = try uninstallApp(
                    from: selectedDir,
                    purgeData: purgeCheckbox.state == .on,
                    allowAdminPrompt: true
                )
                let done = NSAlert()
                done.messageText = removed ? "Mac Snip Uninstalled" : "Nothing to Uninstall"
                done.informativeText = removed
                    ? "Removed \(selectedApp.path)."
                    : "Mac Snip.app was not found at \(selectedApp.path)."
                done.addButton(withTitle: "OK")
                done.runModal()

            default:
                break
            }
        } catch {
            let errAlert = NSAlert()
            errAlert.alertStyle = .critical
            errAlert.messageText = "Mac Snip Setup Error"
            errAlert.informativeText = error.localizedDescription
            errAlert.addButton(withTitle: "OK")
            errAlert.runModal()
            exit(1)
        }
    }

    static func showCLIAlert(title: String, message: String, isError: Bool) {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.alertStyle = isError ? .critical : .informational
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }

    static func main() {
        let args = Array(CommandLine.arguments.dropFirst())
        guard let opts = parseArgs(args) else {
            exit(2)
        }

        if opts.action == .interactive && !opts.silent {
            runInteractiveGUI()
            return
        }

        let targetDir = opts.targetDir ?? userApplicationsDir()
        let allowAdmin = !opts.silent

        do {
            switch opts.action {
            case .interactive:
                // `--silent` with no explicit action defaults to silent install.
                let installed = try installApp(to: targetDir, allowAdminPrompt: false)
                print("Installed Mac Snip.app to \(installed.path)")
                if opts.launchAfter {
                    try launchApp(at: installed)
                }

            case .install:
                let installed = try installApp(to: targetDir, allowAdminPrompt: allowAdmin)
                print("Installed Mac Snip.app to \(installed.path)")
                if opts.launchAfter {
                    try launchApp(at: installed)
                }
                if !opts.silent && !opts.launchAfter {
                    showCLIAlert(title: "Mac Snip Installed", message: "Installed to \(installed.path).", isError: false)
                }

            case .uninstall:
                let removed = try uninstallApp(from: targetDir, purgeData: opts.purgeData, allowAdminPrompt: allowAdmin)
                let appPath = targetDir.appendingPathComponent(appBundleName).path
                if removed {
                    print("Uninstalled Mac Snip.app from \(appPath)")
                } else {
                    print("Mac Snip.app not found at \(appPath) (already removed)")
                }
                if !opts.silent {
                    showCLIAlert(
                        title: removed ? "Mac Snip Uninstalled" : "Nothing to Uninstall",
                        message: removed ? "Removed \(appPath)." : "Mac Snip.app was not found at \(appPath).",
                        isError: false
                    )
                }

            case .launchOnly:
                let appURL = targetDir.appendingPathComponent(appBundleName)
                try launchApp(at: appURL)
                print("Launched \(appURL.path)")
            }
        } catch {
            fputs("Error: \(error.localizedDescription)\n", stderr)
            if !opts.silent {
                showCLIAlert(title: "Mac Snip Setup Error", message: error.localizedDescription, isError: true)
            }
            exit(1)
        }
    }
}

MacSnipSetup.main()
