import AppKit
import Carbon

enum MeetingBrowser: String, CaseIterable {
    case safari = "com.apple.Safari"
    case chrome = "com.google.Chrome"

    var name: String { self == .safari ? "Safari" : "Google Chrome" }
    var script: String { self == .safari ? "SafariMeet" : "Meet" }
    var isRunning: Bool { !NSRunningApplication.runningApplications(withBundleIdentifier: rawValue).isEmpty }

    func permission(prompt: Bool) -> OSStatus {
        let target = NSAppleEventDescriptor(bundleIdentifier: rawValue)
        return AEDeterminePermissionToAutomateTarget(target.aeDesc, typeWildCard, typeWildCard, prompt)
    }

    var needsAccess: Bool {
        guard isRunning else { return false }
        let status = permission(prompt: false)
        return status == errAEEventNotPermitted || status == errAEEventWouldRequireUserConsent
    }
}
