import AppKit
import OSLog
import Carbon
import ServiceManagement

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let enabledItem = NSMenuItem(title: "Enabled", action: #selector(toggleEnabled), keyEquivalent: "")
    private let detectItem = NSMenuItem(title: "Auto-detect", action: #selector(toggleDetection), keyEquivalent: "")
    private let loginItem = NSMenuItem(title: "Start at Login", action: #selector(toggleLogin), keyEquivalent: "")
    private let accessItem = NSMenuItem(title: "Allow Access…", action: #selector(allowAccess), keyEquivalent: "")
    private var status = "Checking Wispr Flow…"
    private var result = "Checking Meet…"
    private var javascriptBlocked = Set<MeetingBrowser>()
    private var monitor: DictationActivity?
    private var enabled: Bool { UserDefaults.standard.bool(forKey: "enabled") }
    private var automatic: Bool { UserDefaults.standard.bool(forKey: "autoDetect") }
    private var inMeeting = false
    private let worker = DispatchQueue(label: "local.automicmute.browser")
    private let automation = MeetAutomation()
    private var settingsRevision = 0
    private var needsCheck = false
    private let log = Logger(subsystem: "local.automicmute", category: "state")
    private var listening: Bool?
    private var busy = false
    private var timer: Timer?
    private var detectionTimer: Timer?
    private var session: String?
    private var pendingRestores: [(token: String, deadline: Date)] = []
    private var lastRun = Date.distantPast
    private var lastFailure = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        UserDefaults.standard.register(defaults: ["enabled": true, "autoDetect": true])
        let menu = NSMenu()
        menu.delegate = self
        enabledItem.target = self
        detectItem.target = self
        menu.addItem(enabledItem)
        menu.addItem(detectItem)
        menu.addItem(.separator())
        loginItem.target = self
        accessItem.target = self
        menu.addItem(loginItem)
        menu.addItem(accessItem)
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        item.menu = menu
        let center = NSWorkspace.shared.notificationCenter
        for event in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            center.addObserver(self, selector: #selector(browserChanged(_:)), name: event, object: nil)
        }
        applySettings()
    }

    @objc private func toggleEnabled() {
        UserDefaults.standard.set(!enabled, forKey: "enabled")
        applySettings()
    }

    @objc private func toggleDetection() {
        UserDefaults.standard.set(!automatic, forKey: "autoDetect")
        applySettings()
    }

    @objc private func browserChanged(_ note: Notification) {
        guard enabled && automatic,
              let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
              MeetingBrowser.allCases.contains(where: { $0.rawValue == app.bundleIdentifier }) else { return }
        configureDetection()
    }

    private func applySettings() {
        settingsRevision += 1
        if !enabled { inMeeting = false }
        needsCheck = false
        // Switching to automatic during dictation must not briefly restore the mic.
        if !enabled || !automatic || monitor == nil { configureMonitoring() }
        configureDetection()
        updateIcon()
    }

    private func configureDetection() {
        detectionTimer?.invalidate()
        detectionTimer = nil
        guard enabled && automatic else { return }
        guard MeetingBrowser.allCases.contains(where: { $0.isRunning }) else {
            inMeeting = false
            configureMonitoring()
            return
        }
        // The browsers provide no notification when a background tab joins a call.
        // Check their tab lists; only Meet tabs receive a read-only page check.
        let timer = Timer(timeInterval: 4, repeats: true) { [weak self] _ in self?.checkMeeting() }
        timer.tolerance = 0.5
        RunLoop.main.add(timer, forMode: .common)
        detectionTimer = timer
        checkMeeting()
    }

    private func checkMeeting() {
        guard !busy else { needsCheck = true; return }
        needsCheck = false
        runMeet(action: "check", token: "")
    }

    private func configureMonitoring() {
        let shouldMonitor = enabled && (!automatic || inMeeting)
        if shouldMonitor && monitor == nil {
            let activity = DictationActivity { [weak self] active in self?.inputChanged(active) }
            monitor = activity
            activity.start()
        } else if !shouldMonitor, let activity = monitor {
            monitor = nil
            activity.stop()
            inputChanged(false)
        }
        updateIcon()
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
        timer?.invalidate()
        timer = nil
        if active {
            let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
                guard let self, !self.lastFailure || Date().timeIntervalSince(self.lastRun) >= 10 else { return }
                self.reconcile()
            }
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
        }
        reconcile()
    }

    private func reconcile() {
        guard !busy else { return }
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
        let symbol = !enabled ? "pause.circle" : lastFailure ? "exclamationmark.circle" : (listening == true ? "waveform" : "mic.badge.xmark")
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: "Auto Mic Mute")
        image?.isTemplate = true
        item.button?.image = image
        item.button?.toolTip = !enabled ? "Auto Mic Mute is disabled" :
            (automatic && !inMeeting && !lastFailure ? "Waiting for a Google Meet call" : [status, result].joined(separator: "\n"))
    }

    private var missingAccess: MeetingBrowser? {
        MeetingBrowser.allCases.first { $0.needsAccess || ($0.isRunning && javascriptBlocked.contains($0)) }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        enabledItem.state = enabled ? .on : .off
        detectItem.state = automatic ? .on : .off
        loginItem.state = SMAppService.mainApp.status == .enabled ? .on : .off
        accessItem.isHidden = missingAccess == nil
        if enabled && !javascriptBlocked.isEmpty && !busy { runMeet(action: "check", token: "") }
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
        guard !busy else { return }
        let expiry = Int64(Date().addingTimeInterval(action == "restore" ? 4 : 1.5).timeIntervalSince1970 * 1000)
        let revision = settingsRevision
        busy = true
        lastRun = Date()
        worker.async { [automation] in
            let responses = autoreleasepool {
                automation.run(action: action, token: token, expiry: expiry, browsers: MeetingBrowser.allCases)
            }
            DispatchQueue.main.async {
                self.busy = false
                let blocked = MeetingBrowser.allCases.filter { browser in
                    if responses.contains("access-" + browser.rawValue) { self.javascriptBlocked.remove(browser) }
                    if responses.contains("javascript-" + browser.rawValue) { self.javascriptBlocked.insert(browser) }
                    return responses.contains("permission-" + browser.rawValue) || responses.contains("javascript-" + browser.rawValue)
                }
                self.accessItem.isHidden = blocked.isEmpty && self.javascriptBlocked.isEmpty
                let retryRestore = !responses.isDisjoint(with: ["unknown", "pending", "expired", "changed", "unavailable", "closed"])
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
                if revision == self.settingsRevision && self.enabled && self.automatic {
                    let present = !responses.isDisjoint(with: ["live", "muted", "unknown", "pending", "requested"])
                    let inconclusive = !responses.isDisjoint(with: ["unavailable", "changed", "expired"])
                    if (present || !inconclusive) && (self.inMeeting != present || (self.monitor != nil) != present) {
                        self.inMeeting = present
                        self.configureMonitoring()
                    }
                }
                self.finished(action: action, token: token, retryRestore: retryRestore)
            }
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
        if needsCheck && enabled && automatic && !busy { checkMeeting() }
    }

    private func display(_ message: String, failure: Bool = false) {
        if result != message { log.notice("\(message, privacy: .public)") }
        lastFailure = failure
        result = message
        updateIcon()
    }


}

if let mode = CommandLine.arguments.dropFirst().first, ["--meet", "--chrome"].contains(mode) {
    let args = Array(CommandLine.arguments.dropFirst(2))
    guard args.count == 3, let expiry = Int64(args[2]) else { exit(1) }
    print(MeetAutomation().run(action: args[0], token: args[1], expiry: expiry,
                               browsers: mode == "--chrome" ? [.chrome] : MeetingBrowser.allCases).sorted().joined(separator: ","))
    exit(0)
}

let application = NSApplication.shared
application.setActivationPolicy(.accessory)
let delegate = AppDelegate()
application.delegate = delegate
application.run()
