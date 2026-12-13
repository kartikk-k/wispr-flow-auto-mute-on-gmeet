import AppKit
import OSLog
import Carbon
import ServiceManagement

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let loginItem = NSMenuItem(title: "Start at Login", action: #selector(toggleLogin), keyEquivalent: "")
    private let accessItem = NSMenuItem(title: "Allow Access…", action: #selector(allowAccess), keyEquivalent: "")
    private var status = "Checking Wispr Flow…"
    private var result = "Checking Meet…"
    private var javascriptBlocked = Set<MeetingBrowser>()
    private lazy var monitor = DictationActivity { [weak self] in self?.inputChanged($0) }
    private let log = Logger(subsystem: "local.automicmute", category: "state")
    private var listening: Bool?
    private var command: Process?
    private var timer: Timer?
    private var session: String?
    private var pendingRestores: [(token: String, deadline: Date)] = []
    private var lastRun = Date.distantPast
    private var lastFailure = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        let menu = NSMenu()
        menu.delegate = self
        loginItem.target = self
        accessItem.target = self
        menu.addItem(loginItem)
        menu.addItem(accessItem)
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        item.menu = menu
        updateIcon()
        monitor.start()
        if command == nil { runMeet(action: "check", token: "") }
        // Pick up a meeting joined during an ongoing dictation.
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            guard let self else { return }
            if self.listening == true && (!self.lastFailure || Date().timeIntervalSince(self.lastRun) >= 10) {
                self.reconcile()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if missingAccess != nil { allowAccess() }
        return false
    }

    private func inputChanged(_ active: Bool?) {
        listening = active
        if let active {
            status = active ? "Wispr Flow is dictating" : "Waiting for Wispr Flow"
        } else {
            status = "Couldn’t read Wispr’s mic state"
        }
        log.notice("Wispr input: \(String(describing: active), privacy: .public)")
        updateIcon()
        guard let active else { return }
        if active {
            session = session ?? UUID().uuidString
        } else if let ended = session {
            session = nil
            pendingRestores.append((ended, Date().addingTimeInterval(8)))
        }
        reconcile()
    }

    private func reconcile() {
        guard command == nil else { return }
        if let session {
            runMeet(action: "mute", token: session)
        } else if let job = pendingRestores.first {
            if job.deadline < Date() {
                pendingRestores.removeFirst()
                display("Couldn’t confirm mic restoration in Meet", failure: true)
                reconcile()
            } else {
                runMeet(action: "restore", token: job.token)
            }
        }
    }

    private func updateIcon() {
        let symbol = lastFailure ? "exclamationmark.circle" : (listening == true ? "waveform" : "mic.badge.xmark")
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: "Auto Mic Mute")
        image?.isTemplate = true
        item.button?.image = image
        item.button?.toolTip = [status, result].joined(separator: "\n")
    }

    private var missingAccess: MeetingBrowser? {
        MeetingBrowser.allCases.first { $0.needsAccess || ($0.isRunning && javascriptBlocked.contains($0)) }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        loginItem.state = SMAppService.mainApp.status == .enabled ? .on : .off
        accessItem.isHidden = missingAccess == nil
        if !javascriptBlocked.isEmpty && command == nil { runMeet(action: "check", token: "") }
    }

    @objc private func toggleLogin() {
        let service = SMAppService.mainApp
        do {
            switch service.status {
            case .enabled: try service.unregister()
            case .requiresApproval: SMAppService.openSystemSettingsLoginItems()
            default:
                try service.register()
                if service.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
            }
        } catch {
            let alert = NSAlert(error: error)
            alert.runModal()
        }
    }

    @objc private func allowAccess() {
        guard let browser = missingAccess else { return }
        if browser.needsAccess && browser.permission(prompt: true) != noErr {
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation") {
                NSWorkspace.shared.open(url)
            }
            return
        }
        if javascriptBlocked.contains(browser) {
            let alert = NSAlert()
            alert.messageText = "Allow access in " + browser.name
            alert.informativeText = browser == .safari
                ? "In Safari Settings → Developer, enable “Allow JavaScript from Apple Events.”"
                : "In Chrome, open View → Developer and enable “Allow JavaScript from Apple Events.”"
            alert.runModal()
        }
        runMeet(action: "check", token: "")
    }

    private func runMeet(action: String, token: String) {
        guard command == nil else { return }
        let process = Process()
        let output = Pipe()
        let expiry = Int64(Date().addingTimeInterval(action == "restore" ? 4 : 1.5).timeIntervalSince1970 * 1000)
        process.executableURL = Bundle.main.executableURL
        process.arguments = ["--meet", action, token, String(expiry)]
        process.standardOutput = output
        process.terminationHandler = { [weak self] finished in
            let data = output.fileHandleForReading.readDataToEndOfFile()
            DispatchQueue.main.async {
                guard let self, self.command === finished else { return }
                self.command = nil
                var retryRestore = finished.terminationStatus != 0
                if finished.terminationStatus != 0 {
                    self.display("Couldn’t reach Meet", failure: true)
                } else {
                    let responses = Set(String(decoding: data, as: UTF8.self)
                        .trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: ","))
                    let blocked = MeetingBrowser.allCases.filter { browser in
                        if responses.contains("access-" + browser.rawValue) { self.javascriptBlocked.remove(browser) }
                        if responses.contains("javascript-" + browser.rawValue) { self.javascriptBlocked.insert(browser) }
                        return responses.contains("permission-" + browser.rawValue) || responses.contains("javascript-" + browser.rawValue)
                    }
                    self.accessItem.isHidden = blocked.isEmpty && self.javascriptBlocked.isEmpty
                    retryRestore = !responses.isDisjoint(with: ["unknown", "pending", "expired", "changed", "unavailable", "closed"])
                    if responses.contains("closed") && responses.count == 1 { self.display("Safari and Chrome are closed") }
                    else if responses.contains("pending") { self.display("Checking Meet microphone…") }
                    else if responses.contains("expired") { self.display("Waiting for Meet…") }
                    else if responses.contains("unknown") { self.display("Couldn’t identify Meet’s mic control", failure: true) }
                    else if responses.contains("live") { self.display("Meet microphone is on") }
                    else if responses.contains("requested") { self.display("Sent mute to Meet") }
                    else if responses.contains("muted") { self.display("Meet microphone was muted at last check") }
                    else if let browser = blocked.first { self.display("Choose Allow Access for " + browser.name, failure: true) }
                    else if responses.contains("unavailable") { self.display("Couldn’t reach Meet", failure: true) }
                    else { self.display("No active Meet call found") }
                }
                self.finished(action: action, token: token, retryRestore: retryRestore)
            }
        }
        command = process
        lastRun = Date()
        do { try process.run() }
        catch {
            command = nil
            display("Couldn’t start browser automation", failure: true)
            finished(action: action, token: token, retryRestore: true)
        }
    }

    private func finished(action: String, token: String, retryRestore: Bool) {
        if action == "restore" && !retryRestore {
            pendingRestores.removeAll { $0.token == token }
        }
        if let session {
            if token != session { reconcile() }
        } else if !pendingRestores.isEmpty {
            if action == "restore" && retryRestore {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in self?.reconcile() }
            } else { reconcile() }
        }
    }

    private func display(_ message: String, failure: Bool = false) {
        if result != message { log.notice("\(message, privacy: .public)") }
        lastFailure = failure
        result = message
        updateIcon()
    }


}

if let mode = CommandLine.arguments.dropFirst().first, ["--meet", "--chrome"].contains(mode) {
    exit(runMeetingScripts(Array(CommandLine.arguments.dropFirst(2)), browsers: mode == "--chrome" ? [.chrome] : MeetingBrowser.allCases))
}

let application = NSApplication.shared
application.setActivationPolicy(.accessory)
let delegate = AppDelegate()
application.delegate = delegate
application.run()
