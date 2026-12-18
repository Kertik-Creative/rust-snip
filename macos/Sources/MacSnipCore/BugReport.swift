import Foundation

/// Thread-safe ring buffer holding up to a fixed capacity (default 200) of timestamped diagnostic log lines.
public final class DiagnosticLog: @unchecked Sendable {
    public static let shared = DiagnosticLog(capacity: 200)

    private let capacity: Int
    private let lock = NSLock()
    private var storage: [String?]
    private var head: Int = 0
    private var count: Int = 0
    private let formatter: ISO8601DateFormatter

    public init(capacity: Int = 200) {
        precondition(capacity > 0, "DiagnosticLog capacity must be positive")
        self.capacity = capacity
        self.storage = Array(repeating: nil, count: capacity)
        let fmt = ISO8601DateFormatter()
        fmt.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        self.formatter = fmt
    }

    public func record(_ message: String) {
        let now = Date()
        lock.lock()
        defer { lock.unlock() }
        let ts = formatter.string(from: now)
        let line = "[\(ts)] \(message)"
        if count < capacity {
            let idx = (head + count) % capacity
            storage[idx] = line
            count += 1
        } else {
            storage[head] = line
            head = (head + 1) % capacity
        }
    }

    public func recentLogs() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        var result: [String] = []
        result.reserveCapacity(count)
        for i in 0..<count {
            let idx = (head + i) % capacity
            if let line = storage[idx] {
                result.append(line)
            }
        }
        return result
    }

    public func clear() {
        lock.lock()
        defer { lock.unlock() }
        storage = Array(repeating: nil, count: capacity)
        head = 0
        count = 0
    }
}

public enum BugReportCategory: String, CaseIterable, Sendable {
    case bug = "Bug"
    case crash = "Crash"
    case ui = "UI / Layout"
    case performance = "Performance"
    case feature = "Feature Request"
}

/// Snapshot of live editor/app state included in bug report diagnostics.
public struct BugReportStateSummary: Sendable, Equatable {
    public var captureMode: CaptureMode
    public var delaySeconds: Int
    public var annotationCount: Int
    public var zoom: Double
    public var canvasImageSize: String?
    public var lastCrashReport: String?

    public init(
        captureMode: CaptureMode = .rect,
        delaySeconds: Int = 0,
        annotationCount: Int = 0,
        zoom: Double = 1.0,
        canvasImageSize: String? = nil,
        lastCrashReport: String? = nil
    ) {
        self.captureMode = captureMode
        self.delaySeconds = delaySeconds
        self.annotationCount = annotationCount
        self.zoom = zoom
        self.canvasImageSize = canvasImageSize
        self.lastCrashReport = lastCrashReport
    }
}

/// Collects system/app diagnostics and formats, saves, or shares bug reports.
public enum BugReportBuilder {
    public static let appName = "Mac Snip"
    public static let appVersion = "0.1.0"
    public static let githubIssuesNewBaseURL = "https://github.com/Kertik-Creative/rust-snip/issues/new"
    private static let maxGitHubBodyCharacters = 6000
    private static let maxCrashPreviewCharacters = 4000

    public static func defaultLogsDirectory() -> URL {
        let libraryDir = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library", isDirectory: true)
        return libraryDir
            .appendingPathComponent("Logs", isDirectory: true)
            .appendingPathComponent("MacSnip", isDirectory: true)
    }

    public static func lastCrashURL(directory: URL = defaultLogsDirectory()) -> URL {
        directory.appendingPathComponent("last-crash.txt")
    }

    public static func readLastCrashReport(directory: URL = defaultLogsDirectory()) -> String? {
        let url = lastCrashURL(directory: directory)
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : redactPaths(trimmed)
    }

    public static func redactPaths(_ text: String) -> String {
        var result = text
        let home = NSHomeDirectory()
        if !home.isEmpty {
            result = result.replacingOccurrences(of: home, with: "~")
        }
        if let regex = try? NSRegularExpression(pattern: "/Users/[^/\\s]+", options: []) {
            let range = NSRange(result.startIndex..<result.endIndex, in: result)
            result = regex.stringByReplacingMatches(
                in: result,
                options: [],
                range: range,
                withTemplate: "/Users/<redacted>"
            )
        }
        return result
    }

    public static func installUncaughtExceptionHandler() {
        NSSetUncaughtExceptionHandler { exception in
            BugReportBuilder.recordUncaughtException(
                name: exception.name.rawValue,
                reason: exception.reason,
                callStack: exception.callStackSymbols
            )
        }
    }

    public static func recordUncaughtException(
        name: String,
        reason: String?,
        callStack: [String],
        directory: URL = defaultLogsDirectory(),
        date: Date = Date()
    ) {
        let fmt = ISO8601DateFormatter()
        fmt.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let lines = [
            "Timestamp: \(fmt.string(from: date))",
            "App: \(appName) \(appVersion)",
            "macOS: \(ProcessInfo.processInfo.operatingSystemVersionString)",
            "Architecture: \(currentArchitecture())",
            "Exception: \(name)",
            "Reason: \(reason ?? "None")",
            "",
            "Call Stack:",
            callStack.joined(separator: "\n")
        ]
        let payload = lines.joined(separator: "\n") + "\n"
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? payload.write(to: lastCrashURL(directory: directory), atomically: true, encoding: .utf8)
    }

    public static func currentArchitecture() -> String {
        #if arch(arm64)
        return "arm64"
        #elseif arch(x86_64)
        return "x86_64"
        #else
        return "unknown"
        #endif
    }

    public static func formatDiagnosticsPreview(
        includeDiagnostics: Bool,
        includeLogs: Bool,
        stateSummary: BugReportStateSummary = BugReportStateSummary(),
        logs: [String] = DiagnosticLog.shared.recentLogs()
    ) -> String {
        var sections: [String] = []

        if includeDiagnostics {
            let zoomPct = Int((stateSummary.zoom * 100.0).rounded())
            var lines: [String] = [
                "### System & App Diagnostics",
                "- **App:** \(appName) \(appVersion)",
                "- **macOS:** \(ProcessInfo.processInfo.operatingSystemVersionString)",
                "- **Architecture:** \(currentArchitecture())",
                "- **Capture Mode:** \(stateSummary.captureMode.rawValue)",
                "- **Delay:** \(stateSummary.delaySeconds)s",
                "- **Annotations:** \(stateSummary.annotationCount)",
                "- **Zoom:** \(zoomPct)%"
            ]
            if let imageSize = stateSummary.canvasImageSize, !imageSize.isEmpty {
                lines.append("- **Canvas Image:** \(imageSize)")
            } else {
                lines.append("- **Canvas Image:** None")
            }
            if let crash = stateSummary.lastCrashReport?.trimmingCharacters(in: .whitespacesAndNewlines),
               !crash.isEmpty {
                let redactedCrash = redactPaths(crash)
                let clippedCrash: String
                if redactedCrash.count > maxCrashPreviewCharacters {
                    clippedCrash = String(redactedCrash.suffix(maxCrashPreviewCharacters))
                } else {
                    clippedCrash = redactedCrash
                }
                lines.append("")
                lines.append("#### Last Uncaught Exception (`last-crash.txt`)")
                lines.append("```text")
                lines.append(clippedCrash)
                lines.append("```")
            }
            sections.append(lines.joined(separator: "\n"))
        }

        if includeLogs {
            var logLines: [String] = ["### Recent Logs"]
            if logs.isEmpty {
                logLines.append("_No recent log entries._")
            } else {
                logLines.append("```text")
                logLines.append(contentsOf: logs.map { redactPaths($0) })
                logLines.append("```")
            }
            sections.append(logLines.joined(separator: "\n"))
        }

        return sections.joined(separator: "\n\n")
    }

    public static func formatMarkdownReport(
        title: String,
        category: BugReportCategory,
        description: String,
        includeDiagnostics: Bool,
        includeLogs: Bool,
        stateSummary: BugReportStateSummary = BugReportStateSummary(),
        logs: [String] = DiagnosticLog.shared.recentLogs()
    ) -> String {
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveTitle = redactPaths(trimmedTitle.isEmpty ? "Untitled Report" : trimmedTitle)
        let trimmedDesc = description.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveDesc = redactPaths(trimmedDesc.isEmpty ? "_No description provided._" : trimmedDesc)

        var parts: [String] = [
            "# [\(category.rawValue)] \(effectiveTitle)",
            "**Category:** \(category.rawValue)",
            "### Description\n\(effectiveDesc)"
        ]

        let diagnosticsSection = formatDiagnosticsPreview(
            includeDiagnostics: includeDiagnostics,
            includeLogs: includeLogs,
            stateSummary: stateSummary,
            logs: logs
        )
        if !diagnosticsSection.isEmpty {
            parts.append(diagnosticsSection)
        }

        return redactPaths(parts.joined(separator: "\n\n") + "\n")
    }

    @discardableResult
    public static func saveReportToDisk(
        _ markdown: String,
        directory: URL = defaultLogsDirectory(),
        date: Date = Date()
    ) throws -> URL {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.timeZone = TimeZone(secondsFromGMT: 0)
        fmt.dateFormat = "yyyy-MM-dd_HH-mm-ss-SSS"
        let stamp = fmt.string(from: date)

        var targetURL = directory.appendingPathComponent("bug-report-\(stamp).md")
        var suffix = 1
        while FileManager.default.fileExists(atPath: targetURL.path) {
            targetURL = directory.appendingPathComponent("bug-report-\(stamp)-\(suffix).md")
            suffix += 1
        }

        try markdown.write(to: targetURL, atomically: true, encoding: .utf8)
        return targetURL
    }

    public static func githubIssueURL(title: String, body: String) -> URL? {
        guard var components = URLComponents(string: githubIssuesNewBaseURL) else {
            return nil
        }

        let redactedTitle = redactPaths(title)
        let redactedBody = redactPaths(body)
        let safeBody: String
        if redactedBody.count > maxGitHubBodyCharacters {
            let suffix = "\n\n... (truncated; full report copied or saved locally)"
            let keepCount = max(0, maxGitHubBodyCharacters - suffix.count)
            safeBody = String(redactedBody.prefix(keepCount)) + suffix
        } else {
            safeBody = redactedBody
        }

        components.queryItems = [
            URLQueryItem(name: "title", value: redactedTitle),
            URLQueryItem(name: "body", value: safeBody)
        ]
        return components.url
    }
}
