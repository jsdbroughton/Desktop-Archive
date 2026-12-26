import AppKit
import Foundation

private let home = FileManager.default.homeDirectoryForCurrentUser
private let support = home.appendingPathComponent("Library/Application Support/DesktopArchiveDrive")
private let settingsURL = support.appendingPathComponent("settings.json")
private let statusURL = support.appendingPathComponent("status.json")
private let helperURL = support.appendingPathComponent("archive.py")
private let logURL = support.appendingPathComponent("archive.log")
private let agentURL = home.appendingPathComponent("Library/LaunchAgents/com.jonathon.desktop-archive-drive.plist")
private let label = "com.jonathon.desktop-archive-drive"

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

private func shell(_ arguments: [String]) throws {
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

final class ArchiveApp: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private let menu = NSMenu()
    private var manualProcess: Process?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.image = NSImage(systemSymbolName: "archivebox", accessibilityDescription: "Desktop Archive")
        statusItem.button?.title = statusItem.button?.image == nil ? "Archive" : ""
        menu.delegate = self
        statusItem.menu = menu
        populateMenu()
    }

    func menuWillOpen(_ menu: NSMenu) { populateMenu() }

    private func item(_ title: String, action: Selector? = nil) -> NSMenuItem {
        let entry = NSMenuItem(title: title, action: action, keyEquivalent: "")
        entry.target = self
        return entry
    }

    private func populateMenu() {
        menu.removeAllItems()
        let settings = loadJSON(Settings.self, from: settingsURL) ?? Settings()
        let status = loadJSON(Status.self, from: statusURL)
        let schedule = settings.enabled ? "Every \(settings.period_days) day\(settings.period_days == 1 ? "" : "s")" : "Off"
        menu.addItem(item("Desktop Archive · \(schedule)"))
        menu.items.last?.isEnabled = false
        let result = String((status?.last_result ?? "Never run").prefix(80))
        menu.addItem(item("Last result: \(result)"))
        menu.items.last?.isEnabled = false
        if let verified = status?.last_success {
            menu.addItem(item("Last verified: \(String(verified.prefix(16)).replacingOccurrences(of: "T", with: " ")) UTC"))
            menu.items.last?.isEnabled = false
        }
        menu.addItem(.separator())
        let run = item(manualProcess == nil ? "Run now" : "Running…", action: #selector(runNow))
        run.isEnabled = manualProcess == nil
        menu.addItem(run)
        menu.addItem(item("Schedule…", action: #selector(editSchedule)))
        menu.addItem(item("View log", action: #selector(viewLog)))
        menu.addItem(.separator())
        menu.addItem(item("Quit", action: #selector(quit)))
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
            "Label": label,
            "ProgramArguments": ["/usr/bin/python3", helperURL.path, "auto", "--execute", "--clear-local"],
            "EnvironmentVariables": ["PATH": "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"],
            "StartInterval": 3600,
            "RunAtLoad": true,
            "StandardOutPath": logURL.path,
            "StandardErrorPath": logURL.path
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try data.write(to: agentURL, options: .atomic)
        try shell(["bootstrap", "gui/\(getuid())", agentURL.path])
    }

    private func disableSchedule() {
        if FileManager.default.fileExists(atPath: agentURL.path) {
            try? shell(["bootout", "gui/\(getuid())", agentURL.path])
            try? FileManager.default.removeItem(at: agentURL)
        }
    }

    @objc private func editSchedule() {
        let current = loadJSON(Settings.self, from: settingsURL) ?? Settings()
        let alert = NSAlert()
        alert.messageText = "Desktop Archive schedule"
        alert.informativeText = "Archive untagged Desktop items into monthly folders on Google Drive. The Mac must be on and connected."
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        let view = NSView(frame: NSRect(x: 0, y: 0, width: 330, height: 75))
        let label = NSTextField(labelWithString: "Run every (days):")
        label.frame = NSRect(x: 0, y: 48, width: 150, height: 22)
        let days = NSTextField(frame: NSRect(x: 155, y: 46, width: 65, height: 24))
        days.stringValue = String(current.period_days)
        let enabled = NSButton(checkboxWithTitle: "Enable automatic archiving", target: nil, action: nil)
        enabled.frame = NSRect(x: 0, y: 5, width: 300, height: 25)
        enabled.state = current.enabled ? .on : .off
        view.addSubview(label)
        view.addSubview(days)
        view.addSubview(enabled)
        alert.accessoryView = view
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        guard let period = Int(days.stringValue), (1...365).contains(period) else {
            showError("Choose a whole number from 1 to 365 days.")
            return
        }
        let updated = Settings(enabled: enabled.state == .on, period_days: period, remote: "stardotbmp")
        do {
            try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(updated)
            try data.write(to: settingsURL, options: .atomic)
            disableSchedule()
            if updated.enabled { try installSchedule() }
        } catch {
            showError(error.localizedDescription)
        }
        populateMenu()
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
                    self?.populateMenu()
                }
            }
            manualProcess = process
            try process.run()
        } catch {
            manualProcess = nil
            showError(error.localizedDescription)
        }
        populateMenu()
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
