import CoreGraphics
import Foundation
import MacSnipCore

func assertTrue(_ cond: Bool, _ msg: String, file: String = #file, line: Int = #line) {
    if !cond {
        fputs("FAIL [\(file):\(line)] \(msg)\n", stderr)
        exit(1)
    }
}

@main
struct MacSnipSelfTestMain {
    static func main() throws {
        // 1. SnipConfig roundtrip
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let cfgURL = tmpDir.appendingPathComponent("config.json")
        var cfg = SnipConfig()
        cfg.mode = .window
        cfg.delaySecs = 5
        try cfg.save(to: cfgURL)

        let loaded = SnipConfig.load(from: cfgURL)
        assertTrue(loaded == cfg, "SnipConfig roundtrip")

        // 2. AnnotationDoc undo/redo/crop translation
        let doc = AnnotationDoc()
        doc.push(.rect(x0: 100, y0: 200, x1: 180, y1: 260, color: 0xFFE8_1123, width: 3.0))
        doc.push(.pen(points: [Point2D(x: 110, y: 210), Point2D(x: 120, y: 220)], color: 0xFF00_78D4, width: 3.0))
        assertTrue(doc.items.count == 2, "initial annotation count == 2")
        assertTrue(doc.undo() == true, "undo returns true")
        assertTrue(doc.items.count == 1, "annotation count == 1 after undo")
        assertTrue(doc.redo() == true, "redo returns true")
        assertTrue(doc.items.count == 2, "annotation count == 2 after redo")

        doc.offsetAfterCrop(cropX: 50, cropY: 100)
        assertTrue(doc.canUndo == false, "canUndo cleared after crop")
        assertTrue(doc.canRedo == false, "canRedo cleared after crop")
        if case .rect(let x0, let y0, let x1, let y1, _, _) = doc.items[0] {
            assertTrue(x0 == 50 && y0 == 100 && x1 == 130 && y1 == 160, "rect translated after crop")
        } else {
            assertTrue(false, "Expected rect annotation")
        }

        // 3. ImageProcessor.flatten + PNG/JPEG encode
        let w = 40
        let h = 40
        let cs = CGColorSpaceCreateDeviceRGB()
        let ctx = CGContext(
            data: nil,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: w * 4,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        )!
        ctx.setFillColor(CGColor(srgbRed: 0.2, green: 0.4, blue: 0.8, alpha: 1.0))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        let base = ctx.makeImage()!

        let anns: [Annotation] = [
            .blur(x0: 4, y0: 4, x1: 20, y1: 20),
            .arrow(start: Point2D(x: 5, y: 5), end: Point2D(x: 35, y: 35), color: 0xFFE8_1123, width: 3.0),
        ]
        let flattened = ImageProcessor.flatten(image: base, annotations: anns)
        assertTrue(flattened != nil, "flattened image is non-nil")
        assertTrue(flattened?.width == 40, "flattened width == 40")

        let png = ImageProcessor.encode(flattened!, format: .png)
        let jpg = ImageProcessor.encode(flattened!, format: .jpeg)
        assertTrue((png?.count ?? 0) > 50, "PNG data > 50 bytes")
        assertTrue((jpg?.count ?? 0) > 50, "JPEG data > 50 bytes")

        // 4. DiagnosticLog ring buffer & thread safety
        let ringLog = DiagnosticLog(capacity: 200)
        for i in 1...250 {
            ringLog.record("Event \(i)")
        }
        let recent = ringLog.recentLogs()
        assertTrue(recent.count == 200, "DiagnosticLog retains max 200 entries")
        assertTrue(recent.first?.hasSuffix("] Event 51") == true, "Oldest retained entry is Event 51")
        assertTrue(recent.last?.hasSuffix("] Event 250") == true, "Newest retained entry is Event 250")
        assertTrue(recent.first?.hasPrefix("[") == true, "Log line has timestamp prefix")

        let concurrentLog = DiagnosticLog(capacity: 200)
        DispatchQueue.concurrentPerform(iterations: 200) { idx in
            concurrentLog.record("Concurrent \(idx)")
        }
        assertTrue(concurrentLog.recentLogs().count == 200, "Concurrent DiagnosticLog writes stay intact")
        concurrentLog.clear()
        assertTrue(concurrentLog.recentLogs().isEmpty, "DiagnosticLog clear empties buffer")

        // 5. BugReportBuilder.formatMarkdownReport
        let state = BugReportStateSummary(
            captureMode: .window,
            delaySeconds: 3,
            annotationCount: 4,
            zoom: 1.5,
            canvasImageSize: "1280 × 720 px",
            lastCrashReport: "Exception: NSRangeException\nReason: Index out of bounds"
        )
        let sampleLogs = ["[2026-12-18T15:00:00.000Z] Capture triggered", "[2026-12-18T15:00:01.000Z] OCR completed: 5 words copied to clipboard"]
        let fullMarkdown = BugReportBuilder.formatMarkdownReport(
            title: "Window border clipped",
            category: .ui,
            description: "Steps to reproduce:\n1. Open window mode\n2. Capture",
            includeDiagnostics: true,
            includeLogs: true,
            stateSummary: state,
            logs: sampleLogs
        )
        assertTrue(fullMarkdown.contains("# [UI / Layout] Window border clipped"), "Markdown contains category and title")
        assertTrue(fullMarkdown.contains("Steps to reproduce:"), "Markdown contains description")
        assertTrue(fullMarkdown.contains("Mac Snip 0.1.0"), "Markdown contains app name and version")
        assertTrue(fullMarkdown.contains(ProcessInfo.processInfo.operatingSystemVersionString), "Markdown contains OS version")
        assertTrue(fullMarkdown.contains(BugReportBuilder.currentArchitecture()), "Markdown contains architecture")
        assertTrue(fullMarkdown.contains("Capture Mode:** Window"), "Markdown contains capture mode")
        assertTrue(fullMarkdown.contains("Delay:** 3s"), "Markdown contains delay")
        assertTrue(fullMarkdown.contains("Annotations:** 4"), "Markdown contains annotation count")
        assertTrue(fullMarkdown.contains("Zoom:** 150%"), "Markdown contains zoom percentage")
        assertTrue(fullMarkdown.contains("NSRangeException"), "Markdown contains last crash report")
        assertTrue(fullMarkdown.contains("Capture triggered"), "Markdown contains recent logs")

        let noDiagMarkdown = BugReportBuilder.formatMarkdownReport(
            title: "Minimal report",
            category: .feature,
            description: "Please add rulers",
            includeDiagnostics: false,
            includeLogs: false,
            stateSummary: state,
            logs: sampleLogs
        )
        assertTrue(!noDiagMarkdown.contains("System & App Diagnostics"), "Diagnostics omitted when disabled")
        assertTrue(!noDiagMarkdown.contains("Recent Logs"), "Logs omitted when disabled")
        assertTrue(!noDiagMarkdown.contains("Capture triggered"), "Log lines omitted when disabled")

        // 6. BugReportBuilder.saveReportToDisk & uncaught crash log
        let reportDir = tmpDir.appendingPathComponent("Logs", isDirectory: true)
        let savedURL = try BugReportBuilder.saveReportToDisk(fullMarkdown, directory: reportDir)
        assertTrue(savedURL.lastPathComponent.hasPrefix("bug-report-"), "Saved filename starts with bug-report-")
        assertTrue(savedURL.pathExtension == "md", "Saved filename has .md extension")
        assertTrue(FileManager.default.fileExists(atPath: savedURL.path), "Saved report file exists on disk")
        let savedContents = try String(contentsOf: savedURL, encoding: .utf8)
        assertTrue(savedContents == fullMarkdown, "Saved report contents match formatted markdown")

        BugReportBuilder.recordUncaughtException(
            name: "NSInvalidArgumentException",
            reason: "Test crash reason",
            callStack: ["0 MacSnip 0x0001 main"],
            directory: reportDir
        )
        let loadedCrash = BugReportBuilder.readLastCrashReport(directory: reportDir)
        assertTrue(loadedCrash?.contains("NSInvalidArgumentException") == true, "Crash file records exception name")
        assertTrue(loadedCrash?.contains("Test crash reason") == true, "Crash file records exception reason")

        // 7. BugReportBuilder.githubIssueURL
        let issueURL = BugReportBuilder.githubIssueURL(
            title: "[Bug] Crash on crop",
            body: "Detailed body with spaces & symbols"
        )
        assertTrue(issueURL != nil, "githubIssueURL returns non-nil URL")
        assertTrue(issueURL?.scheme == "https", "githubIssueURL scheme is https")
        assertTrue(issueURL?.host == "github.com", "githubIssueURL host is github.com")
        assertTrue(issueURL?.path == "/Kertik-Creative/rust-snip/issues/new", "githubIssueURL path matches repo")
        let comps = issueURL.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }
        let queryTitle = comps?.queryItems?.first(where: { $0.name == "title" })?.value
        let queryBody = comps?.queryItems?.first(where: { $0.name == "body" })?.value
        assertTrue(queryTitle == "[Bug] Crash on crop", "githubIssueURL preserves title query item")
        assertTrue(queryBody == "Detailed body with spaces & symbols", "githubIssueURL preserves body query item")

        let hugeBody = String(repeating: "A", count: 8000)
        let hugeURL = BugReportBuilder.githubIssueURL(title: "Huge", body: hugeBody)
        assertTrue(hugeURL != nil, "githubIssueURL handles oversized body")
        let hugeComps = hugeURL.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }
        let hugeQueryBody = hugeComps?.queryItems?.first(where: { $0.name == "body" })?.value ?? ""
        assertTrue(hugeQueryBody.count <= 6000 && hugeQueryBody.contains("truncated"), "Oversized body is safely truncated")

        // 8. Blur Z-order in ImageProcessor.flatten
        let zw = 48
        let zh = 48
        let zCtx = CGContext(
            data: nil,
            width: zw,
            height: zh,
            bitsPerComponent: 8,
            bytesPerRow: zw * 4,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        )!
        zCtx.setFillColor(CGColor(srgbRed: 0.0, green: 0.0, blue: 1.0, alpha: 1.0))
        zCtx.fill(CGRect(x: 0, y: 0, width: zw, height: zh))
        let zBase = zCtx.makeImage()!

        let zAnns: [Annotation] = [
            .rect(x0: 6, y0: 6, x1: 18, y1: 18, color: 0xFFFF_0000, width: 4.0),
            .blur(x0: 0, y0: 0, x1: 24, y1: 24),
            .rect(x0: 14, y0: 14, x1: 22, y1: 22, color: 0xFF00_FF00, width: 4.0),
        ]
        let zFlattened = ImageProcessor.flatten(image: zBase, annotations: zAnns)
        assertTrue(zFlattened != nil, "Z-order flattened image is non-nil")

        let readCtx = CGContext(
            data: nil,
            width: zw,
            height: zh,
            bitsPerComponent: 8,
            bytesPerRow: zw * 4,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        )!
        readCtx.draw(zFlattened!, in: CGRect(x: 0, y: 0, width: zw, height: zh))
        let readPtr = readCtx.data!.assumingMemoryBound(to: UInt8.self)
        let readStride = readCtx.bytesPerRow
        func pixelAt(_ x: Int, _ y: Int) -> (r: UInt8, g: UInt8, b: UInt8) {
            let off = y * readStride + x * 4
            return (readPtr[off], readPtr[off + 1], readPtr[off + 2])
        }

        // (2, 2) was originally pure blue, in same 12x12 blur block as earlier red rect -> gains red from blur
        let pBlurredBg = pixelAt(2, 2)
        assertTrue(pBlurredBg.r > 10 && pBlurredBg.b < 245, "Blur mixes earlier red annotation into block (got \(pBlurredBg))")
        // (6, 6) was on earlier red rect stroke -> averaged with blue by blur, not solid red
        let pBlurredRed = pixelAt(6, 6)
        assertTrue(pBlurredRed.r < 220 && pBlurredRed.b > 20, "Earlier annotation under blur is pixelated (got \(pBlurredRed))")
        // (14, 14) is on green rect drawn AFTER blur -> remains crisp bright green on top
        let pTopGreen = pixelAt(14, 14)
        assertTrue(pTopGreen.g > 200 && pTopGreen.r < 30 && pTopGreen.b < 30, "Annotation after blur stays crisp on top (got \(pTopGreen))")

        // 9. BugReportBuilder path redaction
        let home = NSHomeDirectory()
        let rawText = "Home=\(home)/Desktop/shot.png Other=/Users/alice/Documents/secret.txt"
        let redacted = BugReportBuilder.redactPaths(rawText)
        assertTrue(!redacted.contains(home), "redactPaths strips NSHomeDirectory()")
        assertTrue(!redacted.contains("/Users/alice"), "redactPaths strips /Users/<name>")
        assertTrue(redacted.contains("~/Desktop/shot.png"), "redactPaths replaces home with ~")
        assertTrue(redacted.contains("/Users/<redacted>/Documents/secret.txt"), "redactPaths replaces /Users/<name> with /Users/<redacted>")

        let pathState = BugReportStateSummary(
            lastCrashReport: "Fatal at /Users/bob/src/App.swift and \(home)/Library/Logs/MacSnip"
        )
        let pathLogs = ["[2026-12-18T15:00:00.000Z] Saved \(home)/Desktop/img.png and /Users/charlie/out.png"]
        let redactedReport = BugReportBuilder.formatMarkdownReport(
            title: "Error in \(home)/test",
            category: .bug,
            description: "Opened /Users/alice/file.png",
            includeDiagnostics: true,
            includeLogs: true,
            stateSummary: pathState,
            logs: pathLogs
        )
        assertTrue(!redactedReport.contains(home), "Markdown report redacts NSHomeDirectory()")
        assertTrue(!redactedReport.contains("/Users/alice") && !redactedReport.contains("/Users/bob") && !redactedReport.contains("/Users/charlie"), "Markdown report redacts all /Users/<name> paths")
        assertTrue(redactedReport.contains("/Users/<redacted>"), "Markdown report contains /Users/<redacted>")
        assertTrue(redactedReport.contains("~/Library/Logs/MacSnip"), "Markdown report contains ~ path")

        let redactedURL = BugReportBuilder.githubIssueURL(
            title: "Crash at \(home)/file",
            body: "Stack: /Users/bob/main.swift"
        )
        let redactedComps = redactedURL.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }
        let redactedQueryTitle = redactedComps?.queryItems?.first(where: { $0.name == "title" })?.value ?? ""
        let redactedQueryBody = redactedComps?.queryItems?.first(where: { $0.name == "body" })?.value ?? ""
        assertTrue(!redactedQueryTitle.contains(home) && redactedQueryTitle.contains("~/file"), "GitHub URL title redacts paths")
        assertTrue(!redactedQueryBody.contains("/Users/bob") && redactedQueryBody.contains("/Users/<redacted>/main.swift"), "GitHub URL body redacts paths")

        print("MacSnipSelfTest: ALL 9 TEST SUITES PASSED")
    }
}
