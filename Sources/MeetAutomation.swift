import AppKit
import Carbon

// Send the same dictionary commands as Chrome's "execute" and Safari's
// "do JavaScript" on one serial queue, without launching a helper process.
struct MeetAutomation {
    private typealias Descriptor = NSAppleEventDescriptor
    private let function: String
    init() {
        function = Bundle.main.url(forResource: "meet", withExtension: "js")
            .flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""
    }

    func run(action: String, token: String, expiry: Int64, browsers: [MeetingBrowser]) -> Set<String> {
        guard !function.isEmpty, ["mute", "restore", "check"].contains(action),
              action == "check" || UUID(uuidString: token) != nil else { return ["unavailable"] }
        let token = UUID(uuidString: token)?.uuidString ?? ""
        let javascript = function + "(\"\(action)\", \"\(token)\", \(expiry))"
        var results = Set<String>()
        for browser in browsers {
            guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: browser.rawValue).first else { continue }
            if browser.needsAccess { results.insert("permission-" + browser.rawValue); continue }
            do {
                let target = Descriptor(processIdentifier: app.processIdentifier)
                results.formUnion(try run(javascript, in: browser, target: target))
            } catch {
                let error = error as NSError
                if error.code == -1743 { results.insert("permission-" + browser.rawValue) }
                else if error.localizedDescription.localizedCaseInsensitiveContains("JavaScript") {
                    results.insert("javascript-" + browser.rawValue)
                } else if [-1719, -1728].contains(error.code) { results.insert("changed") }
                else { results.insert("unavailable") }
            }
        }
        return results.isEmpty ? ["closed"] : results
    }

    private func run(_ javascript: String, in browser: MeetingBrowser, target: Descriptor) throws -> Set<String> {
        var results = Set<String>()
        // One property query per browser, including background windows.
        let all = Descriptor(descriptorType: typeAbsoluteOrdinal,
            data: withUnsafeBytes(of: OSType(kAEAll)) { Data($0) })!
        let windows = object("cwin", in: .null(), selectedBy: "indx", value: all)
        let tabClass = browser == .safari ? "bTab" : "CrTb"
        let tabs = object(tabClass, in: windows, selectedBy: "indx", value: all)
        let urls = object("prop", in: tabs, selectedBy: "prop",
                          value: Descriptor(typeCode: code(browser == .safari ? "pURL" : "URL ")))
        let get = event("core", "getd", target, direct: urls)
        let groups = try reply(get)
        var found = false
        for wi in 0..<groups.numberOfItems {
            guard let group = groups.atIndex(wi + 1) else { continue }
            for ti in 0..<group.numberOfItems {
                guard let url = group.atIndex(ti + 1)?.stringValue,
                      url.hasPrefix("https://meet.google.com/") else { continue }
                found = true
                let window = object("cwin", in: .null(), selectedBy: "indx", value: Descriptor(int32: Int32(wi + 1)))
                let tab = object(tabClass, in: window, selectedBy: "indx", value: Descriptor(int32: Int32(ti + 1)))
                let script = Descriptor(string: javascript)
                let execute: Descriptor
                if browser == .safari {
                    execute = event("sfri", "dojs", target, direct: script)
                    execute.setParam(tab, forKeyword: code("dcnm"))
                } else {
                    execute = event("CrSu", "ExJa", target, direct: tab)
                    execute.setParam(script, forKeyword: code("JvSc"))
                }
                let result = try reply(execute)
                results.insert(result.stringValue ?? "unknown")
                results.insert("access-" + browser.rawValue)
            }
        }
        if !found { results.insert("absent") }
        return results
    }

    private func code(_ value: String) -> OSType {
        value.utf8.reduce(0) { ($0 << 8) | OSType($1) }
    }

    private func object(_ kind: String, in container: Descriptor, selectedBy form: String, value: Descriptor) -> Descriptor {
        let record = Descriptor.record()
        record.setDescriptor(Descriptor(typeCode: code(kind)), forKeyword: AEKeyword(keyAEDesiredClass))
        record.setDescriptor(container, forKeyword: AEKeyword(keyAEContainer))
        record.setDescriptor(Descriptor(enumCode: code(form)), forKeyword: AEKeyword(keyAEKeyForm))
        record.setDescriptor(value, forKeyword: AEKeyword(keyAEKeyData))
        return record.coerce(toDescriptorType: typeObjectSpecifier)!
    }

    private func event(_ suite: String, _ command: String, _ target: Descriptor, direct: Descriptor) -> Descriptor {
        let event = Descriptor(eventClass: code(suite), eventID: code(command), targetDescriptor: target,
                               returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
        event.setParam(direct, forKeyword: keyDirectObject)
        return event
    }

    private func reply(_ request: Descriptor) throws -> Descriptor {
        let result = try request.sendEvent(options: [.waitForReply, .neverInteract], timeout: 3)
        if let number = result.paramDescriptor(forKeyword: keyErrorNumber)?.int32Value, number != 0 {
            let message = result.paramDescriptor(forKeyword: keyErrorString)?.stringValue ?? "Browser command failed"
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(number), userInfo: [NSLocalizedDescriptionKey: message])
        }
        return result.paramDescriptor(forKeyword: keyDirectObject) ?? .null()
    }
}
