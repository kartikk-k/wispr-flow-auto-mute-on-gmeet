import AppKit
import CoreAudio

/// Core Audio sends both notifications on the main queue. No audio samples are requested.
final class WisprInput {
    private let system = AudioObjectID(kAudioObjectSystemObject)
    private let changed: (Bool?) -> Void
    private var inputs = Set<AudioObjectID>()
    private var state: Bool?
    private lazy var processListChanged: AudioObjectPropertyListenerBlock = { [weak self] _, _ in self?.refresh() }
    private lazy var inputChanged: AudioObjectPropertyListenerBlock = { [weak self] _, _ in self?.readState() }

    init(changed: @escaping (Bool?) -> Void) { self.changed = changed }

    private func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                   mElement: kAudioObjectPropertyElementMain)
    }

    func start() {
        var property = address(kAudioHardwarePropertyProcessObjectList)
        AudioObjectAddPropertyListenerBlock(system, &property, .main, processListChanged)
        refresh()
    }

    func stop() {
        var list = address(kAudioHardwarePropertyProcessObjectList)
        AudioObjectRemovePropertyListenerBlock(system, &list, .main, processListChanged)
        var input = address(kAudioProcessPropertyIsRunningInput)
        for id in inputs { AudioObjectRemovePropertyListenerBlock(id, &input, .main, inputChanged) }
        inputs.removeAll()
    }

    func refresh() {
        var property = address(kAudioHardwarePropertyProcessObjectList)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &property, 0, nil, &size) == noErr else {
            publish(nil)
            return
        }
        var processes = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        if !processes.isEmpty {
            let result = processes.withUnsafeMutableBytes {
                AudioObjectGetPropertyData(system, &property, 0, nil, &size, $0.baseAddress!)
            }
            guard result == noErr else { publish(nil); return }
        }
        let current = Set(processes.prefix(Int(size) / MemoryLayout<AudioObjectID>.size).filter(isWispr))
        var input = address(kAudioProcessPropertyIsRunningInput)
        for id in inputs.subtracting(current) {
            AudioObjectRemovePropertyListenerBlock(id, &input, .main, inputChanged)
        }
        for id in current.subtracting(inputs) {
            AudioObjectAddPropertyListenerBlock(id, &input, .main, inputChanged)
        }
        inputs = current
        readState()
    }

    private func isWispr(_ id: AudioObjectID) -> Bool {
        var property = address(kAudioProcessPropertyBundleID)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout.size(ofValue: value))
        guard AudioObjectGetPropertyData(id, &property, 0, nil, &size, &value) == noErr,
              let bundle = value?.takeRetainedValue() as String? else { return false }
        return bundle == "com.electron.wispr-flow" || bundle.hasPrefix("com.electron.wispr-flow.")
    }

    private func readState() {
        var unknown = false
        for id in inputs {
            var property = address(kAudioProcessPropertyIsRunningInput)
            var running: UInt32 = 0
            var size = UInt32(MemoryLayout.size(ofValue: running))
            if AudioObjectGetPropertyData(id, &property, 0, nil, &size, &running) != noErr {
                unknown = true
            } else if running != 0 {
                publish(true)
                return
            }
        }
        publish(unknown ? nil : false)
    }

    private func publish(_ next: Bool?) {
        if next != state { state = next; changed(next) }
    }
}
