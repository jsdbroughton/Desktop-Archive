import AppKit
import Foundation

private let home = FileManager.default.homeDirectoryForCurrentUser
private let support = home.appendingPathComponent("Library/Application Support/DesktopArchiveDrive")
private let settingsURL = support.appendingPathComponent("settings.json")
private let statusURL = support.appendingPathComponent("status.json")
private let helperURL = support.appendingPathComponent("archive.py")
private let logURL = support.appendingPathComponent("archive.log")
private let agentURL = home.appendingPathComponent("Library/LaunchAgents/com.jonathon.desktop-archive-drive.plist")
private let agentLabel = "com.jonathon.desktop-archive-drive"

private struct Settings: Codable {
    var enabled = false
    var period_days = 7
    var remote = "stardotbmp"
}

private struct Status: Decodable {
    var last_started: String?
    var last_success: String?
    var last_result: String?
}

private func loadJSON<T: Decodable>(_ type: T.Type, from url: URL) -> T? {
    guard let data = try? Data(contentsOf: url) else { return nil }
    return try? JSONDecoder().decode(type, from: data)
}

private func launchctl(_ arguments: [String]) throws {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
    process.arguments = arguments
    try process.run()
    process.waitUntilExit()
    if process.terminationStatus != 0 {
        throw NSError(domain: "launchctl", code: Int(process.terminationStatus),
                      userInfo: [NSLocalizedDescriptionKey: "Could not update the scheduled job"])
    }
}

private final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

final class ArchiveApp: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem!
    private let popover = NSPopover()
    private var manualProcess: Process?
    private var timer: Timer?
    private var statusTitle: NSTextField!
    private var statusDetail: NSTextField!
    private var activity: NSTextField!
    private var scheduleDetail: NSTextField!
    private var daysField: NSTextField!
    private var enabledButton: NSButton!
    private var archiveButton: NSButton!

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.image = NSImage(systemSymbolName: "archivebox.fill", accessibilityDescription: "Desktop Archive")
        statusItem.button?.title = statusItem.button?.image == nil ? "Archive" : ""
        statusItem.button?.toolTip = "Desktop Archive Drive"
        statusItem.button?.target = self
        statusItem.button?.action = #selector(togglePopover)
        buildPopover()
        timer = Timer.scheduledTimer(timeInterval: 5, target: self,
                                     selector: #selector(refreshUI), userInfo: nil, repeats: true)
    }

    private func label(_ value: String, frame: NSRect, size: CGFloat = 13,
                       weight: NSFont.Weight = .regular, color: NSColor = .labelColor) -> NSTextField {
        let field = NSTextField(labelWithString: value)
        field.frame = frame
        field.font = NSFont.systemFont(ofSize: size, weight: weight)
        field.textColor = color
        field.lineBreakMode = .byTruncatingTail
        field.toolTip = value
        return field
    }

    private func button(_ title: String, frame: NSRect, action: Selector) -> NSButton {
        let control = NSButton(title: title, target: self, action: action)
        control.frame = frame
        control.bezelStyle = .rounded
        control.font = NSFont.systemFont(ofSize: 13, weight: .medium)
        return control
    }

    private func buildPopover() {
        let root = FlippedView(frame: NSRect(x: 0, y: 0, width: 410, height: 500))
        root.wantsLayer = true
        root.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor

        let icon = NSImageView(frame: NSRect(x: 20, y: 21, width: 30, height: 30))
        icon.image = NSImage(systemSymbolName: "archivebox.fill", accessibilityDescription: nil)
        icon.contentTintColor = .systemBlue
        root.addSubview(icon)
        root.addSubview(label("Desktop Archive", frame: NSRect(x: 62, y: 16, width: 300, height: 27),
                              size: 20, weight: .semibold))
        root.addSubview(label("Google Drive · stardotbmp", frame: NSRect(x: 62, y: 44, width: 300, height: 20),
                              color: .secondaryLabelColor))

        let card = FlippedView(frame: NSRect(x: 20, y: 83, width: 370, height: 124))
        card.wantsLayer = true
        card.layer?.backgroundColor = NSColor.controlBackgroundColor.cgColor
        card.layer?.cornerRadius = 12
        card.addSubview(label("ARCHIVE STATUS", frame: NSRect(x: 16, y: 13, width: 334, height: 18),
                              size: 11, weight: .semibold, color: .secondaryLabelColor))
        statusTitle = label("Ready", frame: NSRect(x: 16, y: 37, width: 340, height: 27),
                            size: 19, weight: .semibold)
        statusDetail = label("No archive run yet", frame: NSRect(x: 16, y: 70, width: 340, height: 19),
                             color: .secondaryLabelColor)
        activity = label("", frame: NSRect(x: 16, y: 95, width: 340, height: 18),
                         size: 12, color: .secondaryLabelColor)
        card.addSubview(statusTitle)
        card.addSubview(statusDetail)
        card.addSubview(activity)
        root.addSubview(card)

        archiveButton = button("Archive now", frame: NSRect(x: 20, y: 223, width: 370, height: 42),
                               action: #selector(runNow))
        archiveButton.bezelColor = .systemBlue
        archiveButton.contentTintColor = .white
        root.addSubview(archiveButton)

        root.addSubview(label("SCHEDULE", frame: NSRect(x: 20, y: 287, width: 100, height: 18),
                              size: 11, weight: .semibold, color: .secondaryLabelColor))
        scheduleDetail = label("Automatic archiving is off", frame: NSRect(x: 128, y: 286, width: 255, height: 19),
                               size: 12, color: .secondaryLabelColor)
        scheduleDetail.alignment = .right
        root.addSubview(scheduleDetail)
        root.addSubview(label("Run every", frame: NSRect(x: 20, y: 323, width: 115, height: 21), size: 14))
        daysField = NSTextField(frame: NSRect(x: 139, y: 317, width: 64, height: 29))
        daysField.alignment = .center
        daysField.font = NSFont.systemFont(ofSize: 14)
        root.addSubview(daysField)
        root.addSubview(label("days", frame: NSRect(x: 213, y: 323, width: 55, height: 21), size: 14))
        enabledButton = NSButton(checkboxWithTitle: "Enable automatic archiving", target: nil, action: nil)
        enabledButton.frame = NSRect(x: 17, y: 359, width: 260, height: 25)
        root.addSubview(enabledButton)
        root.addSubview(button("Save schedule", frame: NSRect(x: 260, y: 394, width: 130, height: 32),
                               action: #selector(saveSchedule)))

        let separator = NSView(frame: NSRect(x: 20, y: 443, width: 370, height: 1))
        separator.wantsLayer = true
        separator.layer?.backgroundColor = NSColor.separatorColor.cgColor
        root.addSubview(separator)
        root.addSubview(button("View activity log", frame: NSRect(x: 20, y: 455, width: 145, height: 29),
                               action: #selector(viewLog)))
        root.addSubview(button("Quit", frame: NSRect(x: 320, y: 455, width: 70, height: 29),
                               action: #selector(quit)))

        let controller = NSViewController()
        controller.view = root
        popover.contentViewController = controller
        popover.contentSize = root.frame.size
        popover.behavior = .transient
        refreshSettingsControls()
        refreshUI()
    }

    @objc private func togglePopover() {
        if popover.isShown { popover.performClose(nil); return }
        refreshSettingsControls()
        refreshUI()
        if let anchor = statusItem.button {
            popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .minY)
        }
    }

    private func latestActivity() -> String? {
        guard let handle = try? FileHandle(forReadingFrom: logURL) else { return nil }
        defer { try? handle.close() }
        let length = (try? handle.seekToEnd()) ?? 0
        try? handle.seek(toOffset: length > 16384 ? length - 16384 : 0)
        let data = handle.readDataToEndOfFile()
        guard let tail = String(data: data, encoding: .utf8) else { return nil }
        return tail.split(whereSeparator: { $0 == "\n" || $0 == "\r" })
            .reversed().map(String.init).first(where: { $0.contains("Transferred:") })?
            .trimmingCharacters(in: .whitespaces)
    }

    private func refreshSettingsControls() {
        let settings = loadJSON(Settings.self, from: settingsURL) ?? Settings()
        daysField.stringValue = String(settings.period_days)
        enabledButton.state = settings.enabled ? .on : .off
    }

    private func nextRun(_ verified: String, period: Int) -> String? {
        let parser = ISO8601DateFormatter()
        parser.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        guard let date = parser.date(from: verified) else { return nil }
        let next = date.addingTimeInterval(TimeInterval(period * 86400))
        if next <= Date() { return "Due now" }
        let display = DateFormatter()
        display.dateStyle = .medium
        display.timeStyle = .short
        return "Next \(display.string(from: next))"
    }

    @objc private func refreshUI() {
        guard statusTitle != nil else { return }
        let settings = loadJSON(Settings.self, from: settingsURL) ?? Settings()
        let status = loadJSON(Status.self, from: statusURL)
        let running = manualProcess != nil || status?.last_result == "Running"
        statusTitle.stringValue = running ? "Archiving to Drive…" : (status?.last_result?.hasPrefix("Failed") == true ? "Needs attention" : "Ready to archive")
        statusDetail.stringValue = running ? "Uploading and verifying files" : (status?.last_result ?? "No archive run yet")
        statusDetail.toolTip = statusDetail.stringValue
        if running {
            activity.stringValue = latestActivity() ?? "Preparing the transfer…"
        } else if let verified = status?.last_success {
            activity.stringValue = "Last verified: \(String(verified.prefix(16)).replacingOccurrences(of: "T", with: " ")) UTC"
        } else {
            activity.stringValue = "Local files are kept until verified on Drive"
        }
        activity.toolTip = activity.stringValue
        archiveButton.title = manualProcess == nil ? "Archive now" : "Archiving…"
        archiveButton.isEnabled = manualProcess == nil
        if settings.enabled {
            scheduleDetail.stringValue = status?.last_success.flatMap {
                nextRun($0, period: settings.period_days)
            } ?? "Due now"
        } else {
            scheduleDetail.stringValue = "Automatic archiving is off"
        }
    }

    private func showError(_ message: String) {
        let alert = NSAlert()
        alert.messageText = "Desktop Archive"
        alert.informativeText = message
        alert.runModal()
    }

    private func installHelper() throws {
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        guard let bundled = Bundle.main.url(forResource: "archive", withExtension: "py") else {
            throw NSError(domain: "Archive", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "Bundled archive helper is missing"])
        }
        if FileManager.default.fileExists(atPath: helperURL.path) {
            try FileManager.default.removeItem(at: helperURL)
        }
        try FileManager.default.copyItem(at: bundled, to: helperURL)
    }

    private func installSchedule() throws {
        try installHelper()
        try FileManager.default.createDirectory(at: agentURL.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        let plist: [String: Any] = [
            "Label": agentLabel,
            "ProgramArguments": ["/usr/bin/python3", helperURL.path, "auto", "--execute", "--clear-local"],
            "EnvironmentVariables": ["PATH": "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"],
            "StartInterval": 3600,
            "RunAtLoad": true,
            "StandardOutPath": logURL.path,
            "StandardErrorPath": logURL.path
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try data.write(to: agentURL, options: .atomic)
        try launchctl(["bootstrap", "gui/\(getuid())", agentURL.path])
    }

    private func disableSchedule() {
        if FileManager.default.fileExists(atPath: agentURL.path) {
            try? launchctl(["bootout", "gui/\(getuid())", agentURL.path])
            try? FileManager.default.removeItem(at: agentURL)
        }
    }

    @objc private func saveSchedule() {
        guard let period = Int(daysField.stringValue), (1...365).contains(period) else {
            showError("Choose a whole number from 1 to 365 days.")
            return
        }
        let updated = Settings(enabled: enabledButton.state == .on, period_days: period,
                               remote: "stardotbmp")
        do {
            try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(updated)
            try data.write(to: settingsURL, options: .atomic)
            disableSchedule()
            if updated.enabled { try installSchedule() }
        } catch {
            showError(error.localizedDescription)
        }
        refreshSettingsControls()
        refreshUI()
    }

    @objc private func runNow() {
        do {
            try installHelper()
            FileManager.default.createFile(atPath: logURL.path, contents: nil)
            let log = try FileHandle(forWritingTo: logURL)
            try log.seekToEnd()
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
            process.arguments = [helperURL.path, "run", "--execute", "--clear-local"]
            var environment = ProcessInfo.processInfo.environment
            environment["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
            process.environment = environment
            process.standardOutput = log
            process.standardError = log
            process.terminationHandler = { [weak self] _ in
                try? log.close()
                DispatchQueue.main.async {
                    self?.manualProcess = nil
                    self?.refreshUI()
                }
            }
            manualProcess = process
            try process.run()
        } catch {
            manualProcess = nil
            showError(error.localizedDescription)
        }
        refreshUI()
    }

    @objc private func viewLog() {
        if FileManager.default.fileExists(atPath: logURL.path) {
            NSWorkspace.shared.open(logURL)
        } else {
            showError("No archive log yet. Run the archive first.")
        }
    }

    @objc private func quit() { NSApp.terminate(nil) }
}

let app = NSApplication.shared
let delegate = ArchiveApp()
app.delegate = delegate
app.run()
