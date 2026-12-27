import AppKit
import Foundation
import ServiceManagement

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

private final class FlippedEffectView: NSVisualEffectView {
    override var isFlipped: Bool { true }
}

final class ArchiveApp: NSObject, NSApplicationDelegate {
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
    private var enabledButton: NSButton!
    private var loginButton: NSButton!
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
        let root = FlippedEffectView(frame: NSRect(x: 0, y: 0, width: 360, height: 427))
        root.material = .popover
        root.blendingMode = .behindWindow
        root.state = .active

        let icon = NSImageView(frame: NSRect(x: 20, y: 20, width: 24, height: 24))
        icon.image = NSImage(systemSymbolName: "archivebox", accessibilityDescription: nil)
        icon.contentTintColor = .controlAccentColor
        root.addSubview(icon)
        root.addSubview(label("Desktop Archive", frame: NSRect(x: 54, y: 16, width: 285, height: 24),
                              size: 16, weight: .semibold))
        root.addSubview(label("Google Drive · stardotbmp", frame: NSRect(x: 54, y: 42, width: 285, height: 18),
                              size: 12, color: .secondaryLabelColor))

        let firstSeparator = NSBox(frame: NSRect(x: 20, y: 70, width: 320, height: 1))
        firstSeparator.boxType = .separator
        root.addSubview(firstSeparator)

        statusIcon = NSImageView(frame: NSRect(x: 21, y: 89, width: 21, height: 21))
        root.addSubview(statusIcon)
        spinner = NSProgressIndicator(frame: NSRect(x: 318, y: 89, width: 18, height: 18))
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        root.addSubview(spinner)
        statusTitle = label("Ready", frame: NSRect(x: 52, y: 83, width: 260, height: 23),
                            size: 15, weight: .semibold)
        statusDetail = label("No archive run yet", frame: NSRect(x: 52, y: 107, width: 280, height: 19),
                             size: 12, color: .secondaryLabelColor)
        activity = label("", frame: NSRect(x: 52, y: 130, width: 280, height: 18),
                         size: 11, color: .secondaryLabelColor)
        root.addSubview(statusTitle)
        root.addSubview(statusDetail)
        root.addSubview(activity)

        let secondSeparator = NSBox(frame: NSRect(x: 20, y: 160, width: 320, height: 1))
        secondSeparator.boxType = .separator
        root.addSubview(secondSeparator)
        archiveButton = button("Archive Now", frame: NSRect(x: 20, y: 176, width: 320, height: 32),
                               action: #selector(runNow))
        archiveButton.bezelColor = .controlAccentColor
        archiveButton.contentTintColor = .white
        root.addSubview(archiveButton)

        root.addSubview(label("Schedule", frame: NSRect(x: 20, y: 226, width: 110, height: 21),
                              size: 13, weight: .semibold))
        scheduleDetail = label("Off", frame: NSRect(x: 138, y: 228, width: 202, height: 19),
                               size: 12, color: .secondaryLabelColor)
        scheduleDetail.alignment = .right
        root.addSubview(scheduleDetail)
        enabledButton = NSButton(checkboxWithTitle: "Archive automatically", target: nil, action: nil)
        enabledButton.frame = NSRect(x: 17, y: 254, width: 250, height: 25)
        root.addSubview(enabledButton)
        root.addSubview(label("Run every", frame: NSRect(x: 20, y: 293, width: 115, height: 21), size: 13))
        daysField = NSTextField(frame: NSRect(x: 139, y: 288, width: 52, height: 27))
        daysField.alignment = .center
        daysField.font = NSFont.systemFont(ofSize: 13)
        root.addSubview(daysField)
        root.addSubview(label("days", frame: NSRect(x: 199, y: 293, width: 45, height: 21), size: 13))
        root.addSubview(button("Save Schedule", frame: NSRect(x: 229, y: 319, width: 111, height: 29),
                               action: #selector(saveSchedule)))

        let thirdSeparator = NSBox(frame: NSRect(x: 20, y: 354, width: 320, height: 1))
        thirdSeparator.boxType = .separator
        root.addSubview(thirdSeparator)
        loginButton = NSButton(checkboxWithTitle: "Launch at login", target: self,
                               action: #selector(toggleLoginItem))
        loginButton.frame = NSRect(x: 17, y: 361, width: 250, height: 25)
        root.addSubview(loginButton)
        let fourthSeparator = NSBox(frame: NSRect(x: 20, y: 392, width: 320, height: 1))
        fourthSeparator.boxType = .separator
        root.addSubview(fourthSeparator)
        root.addSubview(button("View Log", frame: NSRect(x: 20, y: 396, width: 100, height: 27),
                               action: #selector(viewLog)))
        root.addSubview(button("Quit", frame: NSRect(x: 280, y: 396, width: 60, height: 27),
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
        let loginStatus = SMAppService.mainApp.status
        loginButton.state = loginStatus == .enabled || loginStatus == .requiresApproval ? .on : .off
        loginButton.toolTip = loginStatus == .requiresApproval
            ? "Approve Desktop Archive Drive in System Settings → General → Login Items & Extensions"
            : "Show the menu bar app when you log in; the archive schedule is separate"
    }

    @objc private func toggleLoginItem() {
        do {
            if loginButton.state == .on {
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
        let failed = status?.last_result?.hasPrefix("Failed") == true
        statusIcon.image = NSImage(systemSymbolName: running ? "arrow.up.circle.fill" :
            (failed ? "exclamationmark.triangle.fill" :
             (status?.last_success == nil ? "archivebox.circle" : "checkmark.circle.fill")),
            accessibilityDescription: nil)
        statusIcon.contentTintColor = running ? .controlAccentColor :
            (failed ? .systemOrange :
             (status?.last_success == nil ? .secondaryLabelColor : .systemGreen))
        if running { spinner.startAnimation(nil) } else { spinner.stopAnimation(nil) }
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
        let updated = Settings(enabled: enabledButton.state == .on, period_days: period,
                               remote: "stardotbmp")
        do {
            try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(updated)
            try data.write(to: settingsURL, options: .atomic)
            disableSchedule()
            if updated.enabled { try installSchedule() }
        } catch {
            let disabled = Settings(enabled: false, period_days: period, remote: "stardotbmp")
            if let data = try? JSONEncoder().encode(disabled) {
                try? data.write(to: settingsURL, options: .atomic)
            }
            disableSchedule()
            showError(error.localizedDescription)
        }
        refreshSettingsControls()
        refreshUI()
    }

    @objc private func runNow() {
        do {
            try ensureDesktopAccess()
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
