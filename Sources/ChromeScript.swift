import Foundation
import Carbon

/// Run on the helper's main thread. Loading the compiled script in memory
/// avoids recompiling it or writing AppleScript variables into the signed bundle.
func runMeetingScripts(_ arguments: [String], browsers: [MeetingBrowser]) -> Int32 {
    guard arguments.count == 3,
          ["mute", "restore", "check"].contains(arguments[0]),
          let expiry = Int64(arguments[2]),
          let source = Bundle.main.url(forResource: "meet", withExtension: "js"),
          let function = try? String(contentsOf: source, encoding: .utf8) else { return 1 }
    let action = arguments[0]
    let token = UUID(uuidString: arguments[1])?.uuidString ?? ""
    guard action == "check" || !token.isEmpty else { return 1 }
    let javascript = function + "(\"\(action)\", \"\(token)\", \(expiry))"

    let results = browsers.filter(\.isRunning).map { browser -> String in
        if browser.needsAccess { return "permission-" + browser.rawValue }
        return execute(javascript, in: browser)
    }
    print(results.isEmpty ? "closed" : results.joined(separator: ","))
    return 0
}

private func execute(_ javascript: String, in browser: MeetingBrowser) -> String {
    var error: NSDictionary?
    guard let url = Bundle.main.url(forResource: browser.script, withExtension: "scpt"),
          let script = NSAppleScript(contentsOf: url, error: &error) else { return "unavailable" }
    let event = NSAppleEventDescriptor(eventClass: AEEventClass(kCoreEventClass),
                                       eventID: AEEventID(kAEOpenApplication),
                                       targetDescriptor: nil, returnID: AEReturnID(kAutoGenerateReturnID),
                                       transactionID: AETransactionID(kAnyTransactionID))
    let arguments = NSAppleEventDescriptor.list()
    arguments.insert(NSAppleEventDescriptor(string: javascript), at: 1)
    event.setParam(arguments, forKeyword: AEKeyword(keyDirectObject))
    let result = script.executeAppleEvent(event, error: &error)
    if let error {
        if (error[NSAppleScript.errorNumber] as? NSNumber)?.intValue == -1743 {
            return "permission-" + browser.rawValue
        }
        if (error[NSAppleScript.errorMessage] as? String)?.localizedCaseInsensitiveContains("JavaScript") == true {
            return "javascript-" + browser.rawValue
        }
        return "unavailable"
    }
    let outcome = result.stringValue ?? ""
    // Empty means no Meet tabs. A page result proves scripting access for this browser.
    return outcome.isEmpty ? "absent" : outcome + ",access-" + browser.rawValue
}
