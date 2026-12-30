import AppKit
import Foundation
import ServiceManagement

private let home = FileManager.default.homeDirectoryForCurrentUser
private let support = home.appendingPathComponent("Library/Application Support/DesktopArchiveDrive")
private let settingsURL = support.appendingPathComponent("settings.json")
private let statusURL = support.appendingPathComponent("status.json")
private let helperURL = support.appendingPathComponent("archive.py")
private let logURL = support.appendingPathComponent("archive.log")
private let localArchiveURL = home.appendingPathComponent("DesktopArchive")
private let agentURL = home.appendingPathComponent("Library/LaunchAgents/com.jonathon.desktop-archive-drive.plist")
private let agentLabel = "com.jonathon.desktop-archive-drive"

private struct Settings: Codable {
    var enabled = false
    var period_days = 7
    var remote = "stardotbmp"
    var archive_downloads = false

    init(enabled: Bool = false, period_days: Int = 7, remote: String = "stardotbmp",
         archive_downloads: Bool = false) {
        self.enabled = enabled
        self.period_days = period_days
        self.remote = remote
        self.archive_downloads = archive_downloads
    }

    private enum CodingKeys: String, CodingKey {
        case enabled, period_days, remote, archive_downloads
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try values.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
        period_days = try values.decodeIfPresent(Int.self, forKey: .period_days) ?? 7
        remote = try values.decodeIfPresent(String.self, forKey: .remote) ?? "stardotbmp"
        archive_downloads = try values.decodeIfPresent(Bool.self, forKey: .archive_downloads) ?? false
    }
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

private final class FlippedEffectView: NSVisualEffectView {
    override var isFlipped: Bool { true }
}

final class ArchiveApp: NSObject, NSApplicationDelegate, NSTextFieldDelegate {
    private var statusItem: NSStatusItem!
    private let popover = NSPopover()
    private var manualProcess: Process?
    private var timer: Timer?
    private var statusIcon: NSImageView!
    private var spinner: NSProgressIndicator!
    private var statusTitle: NSTextField!
    private var statusDetail: NSTextField!
    private var activity: NSTextField!
    private var scheduleDetail: NSTextField!
    private var daysField: NSTextField!
    private var enabledSwitch: NSSwitch!
    private var downloadsSwitch: NSSwitch!
    private var loginSwitch: NSSwitch!
    private var saveButton: NSButton!
    private var archiveButton: NSButton!
    private var localArchiveButton: NSButton!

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
        let root = FlippedEffectView(frame: NSRect(x: 0, y: 0, width: 332, height: 472))
        root.material = .menu
        root.blendingMode = .behindWindow
        root.state = .active

        func separator(_ y: CGFloat) {
            let line = NSBox(frame: NSRect(x: 18, y: y, width: 296, height: 1))
            line.boxType = .separator
            root.addSubview(line)
        }

        root.addSubview(label("Desktop Archive", frame: NSRect(x: 18, y: 15, width: 296, height: 23),
                              size: 15, weight: .semibold))
        root.addSubview(label("Google Drive · stardotbmp", frame: NSRect(x: 18, y: 40, width: 296, height: 17),
                              size: 11, color: .secondaryLabelColor))
        separator(72)

        statusIcon = NSImageView(frame: NSRect(x: 19, y: 88, width: 19, height: 19))
        root.addSubview(statusIcon)
        spinner = NSProgressIndicator(frame: NSRect(x: 294, y: 89, width: 16, height: 16))
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        root.addSubview(spinner)
        statusTitle = label("Ready", frame: NSRect(x: 48, y: 86, width: 240, height: 20),
                            size: 13, weight: .medium)
        statusDetail = label("No archive run yet", frame: NSRect(x: 48, y: 110, width: 263, height: 17),
                         size: 11, color: .secondaryLabelColor)
        activity = label("", frame: NSRect(x: 48, y: 131, width: 263, height: 17),
                         size: 11, color: .secondaryLabelColor)
        root.addSubview(statusTitle)
        root.addSubview(statusDetail)
        root.addSubview(activity)
        archiveButton = button("Archive…", frame: NSRect(x: 18, y: 161, width: 296, height: 32),
                               action: #selector(chooseArchiveSource))
        archiveButton.bezelStyle = .rounded
        archiveButton.alignment = .center
        root.addSubview(archiveButton)
        separator(205)

        root.addSubview(label("AUTOMATION", frame: NSRect(x: 18, y: 218, width: 296, height: 15),
                              size: 10, weight: .semibold, color: .secondaryLabelColor))

        root.addSubview(label("Archive automatically", frame: NSRect(x: 18, y: 241, width: 242, height: 20),
                              size: 13))
        enabledSwitch = NSSwitch()
        enabledSwitch.controlSize = .small
        enabledSwitch.sizeToFit()
        enabledSwitch.setFrameOrigin(NSPoint(x: 314 - enabledSwitch.frame.width, y: 240))
        enabledSwitch.target = self
        enabledSwitch.action = #selector(saveSchedule)
        enabledSwitch.setAccessibilityLabel("Archive automatically")
        root.addSubview(enabledSwitch)
        scheduleDetail = label("Off", frame: NSRect(x: 18, y: 263, width: 296, height: 17),
                               size: 11, color: .secondaryLabelColor)
        root.addSubview(scheduleDetail)
        root.addSubview(label("Every", frame: NSRect(x: 18, y: 292, width: 42, height: 20), size: 12))
        daysField = NSTextField(frame: NSRect(x: 63, y: 287, width: 40, height: 25))
        daysField.alignment = .center
        daysField.font = NSFont.systemFont(ofSize: 13)
        daysField.delegate = self
        root.addSubview(daysField)
        root.addSubview(label("days", frame: NSRect(x: 111, y: 292, width: 40, height: 20), size: 12))
        saveButton = button("Save", frame: NSRect(x: 248, y: 286, width: 66, height: 28),
                            action: #selector(saveSchedule))
        root.addSubview(saveButton)
        separator(323)

        root.addSubview(label("Include Downloads in schedule", frame: NSRect(x: 18, y: 335, width: 242, height: 20),
                              size: 13))
        root.addSubview(label("Only items older than 7 days", frame: NSRect(x: 18, y: 357, width: 242, height: 17),
                              size: 11, color: .secondaryLabelColor))
        downloadsSwitch = NSSwitch()
        downloadsSwitch.controlSize = .small
        downloadsSwitch.sizeToFit()
        downloadsSwitch.setFrameOrigin(NSPoint(x: 314 - downloadsSwitch.frame.width, y: 338))
        downloadsSwitch.target = self
        downloadsSwitch.action = #selector(saveSchedule)
        downloadsSwitch.setAccessibilityLabel("Include Downloads older than 7 days")
        root.addSubview(downloadsSwitch)
        separator(384)

        root.addSubview(label("Launch at login", frame: NSRect(x: 18, y: 395, width: 242, height: 22),
                              size: 13))
        loginSwitch = NSSwitch()
        loginSwitch.controlSize = .small
        loginSwitch.sizeToFit()
        loginSwitch.setFrameOrigin(NSPoint(x: 314 - loginSwitch.frame.width, y: 393))
        loginSwitch.target = self
        loginSwitch.action = #selector(toggleLoginItem)
        loginSwitch.setAccessibilityLabel("Launch at login")
        root.addSubview(loginSwitch)
        separator(425)

        localArchiveButton = button("Open local archive", frame: NSRect(x: 18, y: 435, width: 137, height: 22),
                                    action: #selector(openLocalArchive))
        localArchiveButton.isBordered = false
        localArchiveButton.alignment = .left
        localArchiveButton.font = NSFont.systemFont(ofSize: 12, weight: .medium)
        localArchiveButton.toolTip = "Open ~/DesktopArchive in Finder when it exists"
        root.addSubview(localArchiveButton)
        let logButton = button("Activity…", frame: NSRect(x: 162, y: 435, width: 87, height: 22),
                               action: #selector(viewLog))
        logButton.isBordered = false
        logButton.alignment = .left
        logButton.font = NSFont.systemFont(ofSize: 12, weight: .medium)
        root.addSubview(logButton)
        let quitButton = button("Quit", frame: NSRect(x: 259, y: 435, width: 55, height: 22),
                                action: #selector(quit))
        quitButton.isBordered = false
        quitButton.alignment = .right
        quitButton.font = NSFont.systemFont(ofSize: 12, weight: .medium)
        root.addSubview(quitButton)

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

    private func transferActivity() -> (phase: String, progress: String) {
        guard let handle = try? FileHandle(forReadingFrom: logURL) else {
            return ("Preparing the archive", "Checking files…")
        }
        defer { try? handle.close() }
        let length = (try? handle.seekToEnd()) ?? 0
        try? handle.seek(toOffset: length > 16384 ? length - 16384 : 0)
        let data = handle.readDataToEndOfFile()
        guard let tail = String(data: data, encoding: .utf8) else {
            return ("Preparing the archive", "Checking files…")
        }
        let lines = tail.split(whereSeparator: { $0 == "\n" || $0 == "\r" }).map(String.init)
        let currentRun = lines.lastIndex(where: { $0.hasPrefix("Archive run started:") })
            .map { Array(lines.suffix(from: $0 + 1)) } ?? lines
        let command = currentRun.last(where: { $0.hasPrefix("+ rclone ") }) ?? ""
        let phase = command.contains("rclone move ") ? "Clearing verified local files" :
            (command.contains("rclone check ") ? "Verifying files on Drive" :
             (command.contains("rclone copy ") ? "Uploading to Drive" : "Checking Drive connection"))
        let raw = currentRun.last(where: {
            $0.contains("Transferred:") ||
            ($0.contains("NOTICE:") && $0.contains(" / ") && $0.contains("ETA"))
        }) ?? ""
        let marker = raw.contains("Transferred:") ? "Transferred:" : "NOTICE:"
        let fields = raw.components(separatedBy: marker).last?
            .components(separatedBy: ",").map { $0.trimmingCharacters(in: .whitespaces) } ?? []
        let summary = fields.count >= 4 ? [fields[0], fields[2], fields[3]] : fields
        let progress = fields.isEmpty || fields[0] == "0 B / 0 B" ? "Checking files…" :
            summary.filter { !$0.isEmpty && $0 != "-" && $0 != "ETA -" }.joined(separator: " · ")
        return (phase, progress)
    }

    private func refreshSettingsControls() {
        let settings = loadJSON(Settings.self, from: settingsURL) ?? Settings()
        daysField.stringValue = String(settings.period_days)
        enabledSwitch.state = settings.enabled ? .on : .off
        downloadsSwitch.state = settings.archive_downloads ? .on : .off
        saveButton.isEnabled = false
        let loginStatus = SMAppService.mainApp.status
        loginSwitch.state = loginStatus == .enabled || loginStatus == .requiresApproval ? .on : .off
        loginSwitch.toolTip = loginStatus == .requiresApproval
            ? "Approve Desktop Archive Drive in System Settings → General → Login Items & Extensions"
            : "Show the menu bar app when you log in; the archive schedule is separate"
    }

    func controlTextDidChange(_ notification: Notification) {
        let settings = loadJSON(Settings.self, from: settingsURL) ?? Settings()
        saveButton.isEnabled = Int(daysField.stringValue) != settings.period_days
    }

    @objc private func toggleLoginItem() {
        do {
            if loginSwitch.state == .on {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            showError("Could not change Launch at Login: \(error.localizedDescription)")
        }
        refreshSettingsControls()
        if SMAppService.mainApp.status == .requiresApproval {
            showError("Approve Desktop Archive Drive in System Settings → General → Login Items & Extensions.")
        }
    }

    private func nextRun(_ verified: String, period: Int) -> String? {
        guard let date = parseTimestamp(verified) else { return nil }
        let next = date.addingTimeInterval(TimeInterval(period * 86400))
        if next <= Date() { return "Due now" }
        let display = DateFormatter()
        display.setLocalizedDateFormatFromTemplate("dMMMjm")
        return "Next \(display.string(from: next))"
    }

    private func parseTimestamp(_ value: String) -> Date? {
        let parser = ISO8601DateFormatter()
        parser.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return parser.date(from: value)
    }

    @objc private func refreshUI() {
        guard statusTitle != nil else { return }
        let settings = loadJSON(Settings.self, from: settingsURL) ?? Settings()
        let status = loadJSON(Status.self, from: statusURL)
        let running = manualProcess != nil || status?.last_result == "Running"
        let failed = status?.last_result?.hasPrefix("Failed") == true
        statusIcon.image = NSImage(systemSymbolName: running ? "arrow.up.circle.fill" :
            (failed ? "exclamationmark.triangle.fill" :
             (status?.last_success == nil ? "archivebox.circle" : "checkmark.circle.fill")),
            accessibilityDescription: nil)
        statusIcon.contentTintColor = running ? .controlAccentColor :
            (failed ? .systemOrange :
             (status?.last_success == nil ? .secondaryLabelColor : .systemGreen))
        if running { spinner.startAnimation(nil) } else { spinner.stopAnimation(nil) }
        statusTitle.stringValue = running ? "Archiving to Drive…" :
            (failed ? "Needs attention" : (status?.last_success == nil ? "Ready to archive" : "Up to date"))
        let transfer = running ? transferActivity() : nil
        statusDetail.stringValue = transfer?.phase ?? (failed ? "Archive stopped. Local files kept." :
            (status?.last_result ?? "No archive run yet"))
        statusDetail.toolTip = failed ? status?.last_result : statusDetail.stringValue
        if running {
            activity.stringValue = transfer?.progress ?? "Preparing transfer…"
        } else if failed {
            activity.stringValue = "Open Activity for details"
        } else if let verified = status?.last_success, let date = parseTimestamp(verified) {
            let display = DateFormatter()
            display.dateStyle = .medium
            display.timeStyle = .short
            display.doesRelativeDateFormatting = true
            activity.stringValue = "Last verified \(display.string(from: date))"
        } else {
            activity.stringValue = "Local files are kept until verified on Drive"
        }
        activity.toolTip = activity.stringValue
        archiveButton.title = running ? "Archiving…" : "Archive…"
        archiveButton.isEnabled = !running
        var isDirectory: ObjCBool = false
        localArchiveButton.isEnabled = FileManager.default.fileExists(
            atPath: localArchiveURL.path, isDirectory: &isDirectory) && isDirectory.boolValue
        if settings.enabled {
            scheduleDetail.stringValue = status?.last_success.flatMap {
                nextRun($0, period: settings.period_days)
            } ?? "Due now"
        } else {
            scheduleDetail.stringValue = "Automatic archiving is off"
        }
        scheduleDetail.toolTip = scheduleDetail.stringValue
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

    private func ensureDesktopAccess() throws {
        do {
            _ = try FileManager.default.contentsOfDirectory(
                at: home.appendingPathComponent("Desktop"),
                includingPropertiesForKeys: nil)
        } catch {
            throw NSError(domain: "Archive", code: 4,
                          userInfo: [NSLocalizedDescriptionKey:
                            "Allow Desktop access for Desktop Archive Drive in System Settings → Privacy & Security → Files and Folders, then try again."])
        }
    }

    private func ensureDownloadsAccess() throws {
        do {
            _ = try FileManager.default.contentsOfDirectory(
                at: home.appendingPathComponent("Downloads"),
                includingPropertiesForKeys: nil)
        } catch {
            throw NSError(domain: "Archive", code: 5,
                          userInfo: [NSLocalizedDescriptionKey:
                            "Allow Downloads access for Desktop Archive Drive in System Settings → Privacy & Security → Files and Folders, then try again."])
        }
    }

    private func installSchedule() throws {
        try installHelper()
        guard let executable = Bundle.main.executableURL else {
            throw NSError(domain: "Archive", code: 2,
                          userInfo: [NSLocalizedDescriptionKey: "App executable is missing"])
        }
        let appPath = Bundle.main.bundleURL.path
        guard appPath.hasPrefix("/Applications/") ||
              appPath.hasPrefix(home.appendingPathComponent("Applications/").path) else {
            throw NSError(domain: "Archive", code: 3,
                          userInfo: [NSLocalizedDescriptionKey:
                            "Move Desktop Archive Drive.app to Applications before enabling its schedule."])
        }
        try ensureDesktopAccess()
        if (loadJSON(Settings.self, from: settingsURL) ?? Settings()).archive_downloads {
            try ensureDownloadsAccess()
        }
        try FileManager.default.createDirectory(at: agentURL.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        let plist: [String: Any] = [
            "Label": agentLabel,
            "AssociatedBundleIdentifiers": Bundle.main.bundleIdentifier ?? agentLabel,
            "ProgramArguments": [executable.path, "--scheduled"],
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
        let existing = loadJSON(Settings.self, from: settingsURL) ?? Settings()
        let updated = Settings(enabled: enabledSwitch.state == .on, period_days: period,
                               remote: existing.remote,
                               archive_downloads: downloadsSwitch.state == .on)
        if updated.archive_downloads {
            do { try ensureDownloadsAccess() }
            catch {
                showError(error.localizedDescription)
                refreshSettingsControls()
                return
            }
        }
        do {
            try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(updated)
            try data.write(to: settingsURL, options: .atomic)
            disableSchedule()
            if updated.enabled { try installSchedule() }
        } catch {
            let disabled = Settings(enabled: false, period_days: period, remote: existing.remote,
                                    archive_downloads: existing.archive_downloads)
            if let data = try? JSONEncoder().encode(disabled) {
                try? data.write(to: settingsURL, options: .atomic)
            }
            disableSchedule()
            showError(error.localizedDescription)
        }
        refreshSettingsControls()
        refreshUI()
    }

    @objc private func chooseArchiveSource() {
        let menu = NSMenu()
        for (title, source) in [("Desktop", "desktop"),
                                ("Downloads (older than 7 days)", "downloads"),
                                ("Desktop and Downloads", "both")] {
            let item = NSMenuItem(title: title, action: #selector(runSelectedSource(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = source
            menu.addItem(item)
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: archiveButton.bounds.height), in: archiveButton)
    }

    @objc private func runSelectedSource(_ sender: NSMenuItem) {
        guard let source = sender.representedObject as? String else { return }
        runNow(source: source)
    }

    private func runNow(source: String) {
        do {
            if source != "downloads" { try ensureDesktopAccess() }
            if source != "desktop" {
                try ensureDownloadsAccess()
            }
            try installHelper()
            FileManager.default.createFile(atPath: logURL.path, contents: nil)
            let log = try FileHandle(forWritingTo: logURL)
            try log.seekToEnd()
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
            process.arguments = ["-u", helperURL.path, "run", "--execute", "--clear-local",
                                 "--source", source]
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

    @objc private func openLocalArchive() {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: localArchiveURL.path,
                                             isDirectory: &isDirectory), isDirectory.boolValue else {
            refreshUI()
            return
        }
        NSWorkspace.shared.open(localArchiveURL)
    }

    @objc private func quit() { NSApp.terminate(nil) }
}

if CommandLine.arguments.contains("--scheduled") {
    guard let worker = Bundle.main.url(forResource: "archive", withExtension: "py") else {
        fputs("Bundled archive helper is missing\n", stderr)
        exit(1)
    }
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
    process.arguments = [worker.path, "auto", "--execute", "--clear-local"]
    var environment = ProcessInfo.processInfo.environment
    environment["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
    process.environment = environment
    do {
        try process.run()
        process.waitUntilExit()
        exit(process.terminationStatus)
    } catch {
        fputs("Archive helper could not start: \(error)\n", stderr)
        exit(1)
    }
} else {
    let app = NSApplication.shared
    let delegate = ArchiveApp()
    app.delegate = delegate
    app.run()
}
