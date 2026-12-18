import AppKit
import MacSnipCore
import UniformTypeIdentifiers

/// Native AppKit bug reporter window allowing users to compose, preview, copy, save, or submit GitHub issues.
final class BugReporterWindowController: NSWindowController, NSWindowDelegate {
    private var currentState = BugReportStateSummary()

    private let categoryPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let summaryField = NSTextField()
    private let descriptionScrollView: NSScrollView
    private let descriptionTextView: NSTextView
    private let includeDiagnosticsCheckbox: NSButton
    private let includeLogsCheckbox: NSButton
    private let previewScrollView: NSScrollView
    private let previewTextView: NSTextView
    private let feedbackLabel = NSTextField(labelWithString: "")
    private let copyButton: NSButton
    private let saveButton: NSButton
    private let githubButton: NSButton

    init() {
        let descPair = Self.makeScrollableTextView(
            editable: true,
            font: .systemFont(ofSize: 13)
        )
        self.descriptionScrollView = descPair.scrollView
        self.descriptionTextView = descPair.textView

        let prevPair = Self.makeScrollableTextView(
            editable: false,
            font: .monospacedSystemFont(ofSize: 11, weight: .regular)
        )
        self.previewScrollView = prevPair.scrollView
        self.previewTextView = prevPair.textView

        self.includeDiagnosticsCheckbox = NSButton(
            checkboxWithTitle: "Include system & app diagnostics",
            target: nil,
            action: nil
        )
        self.includeLogsCheckbox = NSButton(
            checkboxWithTitle: "Include recent logs",
            target: nil,
            action: nil
        )
        self.copyButton = NSButton(title: "Copy Report", target: nil, action: nil)
        self.saveButton = NSButton(title: "Save Report...", target: nil, action: nil)
        self.githubButton = NSButton(title: "Open GitHub Issue", target: nil, action: nil)

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 560, height: 540),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Report a Bug — Mac Snip"
        window.minSize = NSSize(width: 480, height: 440)
        window.isReleasedWhenClosed = false
        window.center()

        super.init(window: window)
        window.delegate = self

        configureControls()
        setupLayout(in: window)
        updateDiagnosticsPreview()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) not supported")
    }

    func showReporter(state: BugReportStateSummary) {
        currentState = state
        feedbackLabel.stringValue = ""
        updateDiagnosticsPreview()
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func configureControls() {
        categoryPopup.addItems(withTitles: BugReportCategory.allCases.map(\.rawValue))
        categoryPopup.selectItem(at: 0)

        summaryField.placeholderString = "Brief summary of the issue"
        summaryField.bezelStyle = .roundedBezel
        summaryField.isEditable = true
        summaryField.isSelectable = true

        descriptionTextView.isAutomaticQuoteSubstitutionEnabled = false
        descriptionTextView.isAutomaticDashSubstitutionEnabled = false
        descriptionTextView.allowsUndo = true

        includeDiagnosticsCheckbox.state = .on
        includeDiagnosticsCheckbox.target = self
        includeDiagnosticsCheckbox.action = #selector(optionsChanged(_:))

        includeLogsCheckbox.state = .on
        includeLogsCheckbox.target = self
        includeLogsCheckbox.action = #selector(optionsChanged(_:))

        feedbackLabel.font = .systemFont(ofSize: 11)
        feedbackLabel.textColor = .secondaryLabelColor
        feedbackLabel.lineBreakMode = .byTruncatingTail

        copyButton.bezelStyle = .rounded
        copyButton.target = self
        copyButton.action = #selector(copyReport(_:))

        saveButton.bezelStyle = .rounded
        saveButton.target = self
        saveButton.action = #selector(saveReport(_:))

        githubButton.bezelStyle = .rounded
        githubButton.target = self
        githubButton.action = #selector(openGitHubIssue(_:))
    }

    private func setupLayout(in window: NSWindow) {
        let root = NSView()
        root.translatesAutoresizingMaskIntoConstraints = false
        window.contentView = root

        let categoryLabel = makeFieldLabel("Category:")
        let summaryLabel = makeFieldLabel("Summary:")
        let descriptionLabel = makeFieldLabel("Description / Steps to Reproduce:")
        let previewLabel = makeFieldLabel("Diagnostics Preview:")

        let allViews: [NSView] = [
            categoryLabel, categoryPopup,
            summaryLabel, summaryField,
            descriptionLabel, descriptionScrollView,
            includeDiagnosticsCheckbox, includeLogsCheckbox,
            previewLabel, previewScrollView,
            feedbackLabel, copyButton, saveButton, githubButton
        ]
        for view in allViews {
            view.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(view)
        }

        let margin: CGFloat = 16
        let labelWidth: CGFloat = 72

        NSLayoutConstraint.activate([
            categoryLabel.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: margin),
            categoryLabel.widthAnchor.constraint(equalToConstant: labelWidth),
            categoryLabel.centerYAnchor.constraint(equalTo: categoryPopup.centerYAnchor),

            categoryPopup.topAnchor.constraint(equalTo: root.topAnchor, constant: margin),
            categoryPopup.leadingAnchor.constraint(equalTo: categoryLabel.trailingAnchor, constant: 8),
            categoryPopup.widthAnchor.constraint(greaterThanOrEqualToConstant: 180),
            categoryPopup.trailingAnchor.constraint(lessThanOrEqualTo: root.trailingAnchor, constant: -margin),

            summaryLabel.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: margin),
            summaryLabel.widthAnchor.constraint(equalToConstant: labelWidth),
            summaryLabel.centerYAnchor.constraint(equalTo: summaryField.centerYAnchor),

            summaryField.topAnchor.constraint(equalTo: categoryPopup.bottomAnchor, constant: 10),
            summaryField.leadingAnchor.constraint(equalTo: summaryLabel.trailingAnchor, constant: 8),
            summaryField.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -margin),

            descriptionLabel.topAnchor.constraint(equalTo: summaryField.bottomAnchor, constant: 14),
            descriptionLabel.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: margin),
            descriptionLabel.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -margin),

            descriptionScrollView.topAnchor.constraint(equalTo: descriptionLabel.bottomAnchor, constant: 6),
            descriptionScrollView.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: margin),
            descriptionScrollView.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -margin),
            descriptionScrollView.heightAnchor.constraint(greaterThanOrEqualToConstant: 100),

            includeDiagnosticsCheckbox.topAnchor.constraint(equalTo: descriptionScrollView.bottomAnchor, constant: 10),
            includeDiagnosticsCheckbox.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: margin),

            includeLogsCheckbox.centerYAnchor.constraint(equalTo: includeDiagnosticsCheckbox.centerYAnchor),
            includeLogsCheckbox.leadingAnchor.constraint(equalTo: includeDiagnosticsCheckbox.trailingAnchor, constant: 18),
            includeLogsCheckbox.trailingAnchor.constraint(lessThanOrEqualTo: root.trailingAnchor, constant: -margin),

            previewLabel.topAnchor.constraint(equalTo: includeDiagnosticsCheckbox.bottomAnchor, constant: 12),
            previewLabel.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: margin),
            previewLabel.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -margin),

            previewScrollView.topAnchor.constraint(equalTo: previewLabel.bottomAnchor, constant: 6),
            previewScrollView.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: margin),
            previewScrollView.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -margin),
            previewScrollView.heightAnchor.constraint(greaterThanOrEqualToConstant: 120),
            previewScrollView.heightAnchor.constraint(equalTo: descriptionScrollView.heightAnchor, multiplier: 1.05),

            githubButton.topAnchor.constraint(equalTo: previewScrollView.bottomAnchor, constant: 14),
            githubButton.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -margin),
            githubButton.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -margin),

            saveButton.centerYAnchor.constraint(equalTo: githubButton.centerYAnchor),
            saveButton.trailingAnchor.constraint(equalTo: githubButton.leadingAnchor, constant: -8),

            copyButton.centerYAnchor.constraint(equalTo: githubButton.centerYAnchor),
            copyButton.trailingAnchor.constraint(equalTo: saveButton.leadingAnchor, constant: -8),

            feedbackLabel.centerYAnchor.constraint(equalTo: githubButton.centerYAnchor),
            feedbackLabel.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: margin),
            feedbackLabel.trailingAnchor.constraint(lessThanOrEqualTo: copyButton.leadingAnchor, constant: -10)
        ])
    }

    private func makeFieldLabel(_ text: String) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: 12, weight: .medium)
        label.textColor = .labelColor
        return label
    }

    private static func makeScrollableTextView(
        editable: Bool,
        font: NSFont
    ) -> (scrollView: NSScrollView, textView: NSTextView) {
        let scrollView = NSScrollView()
        scrollView.borderType = .bezelBorder
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = true

        let textView = NSTextView()
        textView.minSize = NSSize(width: 0, height: 0)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.containerSize = NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude)
        textView.textContainer?.widthTracksTextView = true
        textView.isEditable = editable
        textView.isSelectable = true
        textView.isRichText = false
        textView.font = font
        textView.textColor = .labelColor
        textView.backgroundColor = .textBackgroundColor
        textView.textContainerInset = NSSize(width: 6, height: 6)

        scrollView.documentView = textView
        return (scrollView, textView)
    }

    private var selectedCategory: BugReportCategory {
        let idx = categoryPopup.indexOfSelectedItem
        if idx >= 0 && idx < BugReportCategory.allCases.count {
            return BugReportCategory.allCases[idx]
        }
        return .bug
    }

    private var includeDiagnostics: Bool {
        includeDiagnosticsCheckbox.state == .on
    }

    private var includeLogs: Bool {
        includeLogsCheckbox.state == .on
    }

    private func updateDiagnosticsPreview() {
        let text = BugReportBuilder.formatDiagnosticsPreview(
            includeDiagnostics: includeDiagnostics,
            includeLogs: includeLogs,
            stateSummary: currentState,
            logs: DiagnosticLog.shared.recentLogs()
        )
        previewTextView.string = text.isEmpty ? "(Diagnostics and recent logs excluded)" : text
    }

    private func buildFullReport() -> String {
        BugReportBuilder.formatMarkdownReport(
            title: summaryField.stringValue,
            category: selectedCategory,
            description: descriptionTextView.string,
            includeDiagnostics: includeDiagnostics,
            includeLogs: includeLogs,
            stateSummary: currentState,
            logs: DiagnosticLog.shared.recentLogs()
        )
    }

    // MARK: - Actions

    @objc private func optionsChanged(_ sender: Any?) {
        updateDiagnosticsPreview()
    }

    @objc private func copyReport(_ sender: Any?) {
        let report = buildFullReport()
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(report, forType: .string)
        DiagnosticLog.shared.record("Bug report copied to clipboard")
        feedbackLabel.stringValue = "Copied to clipboard"
    }

    @objc private func saveReport(_ sender: Any?) {
        let report = buildFullReport()
        let panel = NSSavePanel()
        panel.title = "Save Bug Report"
        panel.nameFieldStringValue = "bug-report.md"
        panel.allowedContentTypes = [UTType(filenameExtension: "md") ?? .plainText, .plainText]
        panel.allowsOtherFileTypes = true

        if panel.runModal() == .OK, let url = panel.url {
            do {
                try report.write(to: url, atomically: true, encoding: .utf8)
                DiagnosticLog.shared.record("Saved bug report to \(url.lastPathComponent)")
                feedbackLabel.stringValue = "Saved \(url.lastPathComponent)"
            } catch {
                DiagnosticLog.shared.record("Failed to save bug report: \(error.localizedDescription)")
                feedbackLabel.stringValue = "Save failed"
                NSAlert(error: error).runModal()
            }
        }
    }

    @objc private func openGitHubIssue(_ sender: Any?) {
        let summary = summaryField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let issueTitle = summary.isEmpty
            ? "[\(selectedCategory.rawValue)] Bug report"
            : "[\(selectedCategory.rawValue)] \(summary)"
        let reportBody = buildFullReport()

        guard let url = BugReportBuilder.githubIssueURL(title: issueTitle, body: reportBody) else {
            DiagnosticLog.shared.record("Failed to construct GitHub issue URL")
            feedbackLabel.stringValue = "Could not build GitHub URL"
            return
        }

        if NSWorkspace.shared.open(url) {
            DiagnosticLog.shared.record("Opened GitHub issue draft in browser")
            feedbackLabel.stringValue = "Opened GitHub in browser"
        } else {
            DiagnosticLog.shared.record("Failed to open GitHub issue URL in browser")
            feedbackLabel.stringValue = "Could not open browser"
        }
    }
}
