import AppKit
import SQLite3

/// The installed Wispr version creates a History row when listening starts and
/// fills in its status on release, dismissal, or completion. Only the row ID
/// and whether its status is NULL are queried.
final class DictationActivity {
    private let changed: (Bool?) -> Void
    private lazy var audio = WisprInput { [weak self] state in
        self?.audioChanged(state)
    }
    private let path = NSHomeDirectory() + "/Library/Application Support/Wispr Flow/flow.sqlite"
    private var database: OpaquePointer?
    private var query: OpaquePointer?
    private var watcher: DispatchSourceFileSystemObject?
    private var timer: Timer?
    private var audioState: Bool?
    private var historyState: Bool?
    private var published: Bool?
    private var firstRow: Int64?
    private var hasBaseline = false
    private var wisprPID: pid_t?
    private var inode: UInt64?
    private func audioChanged(_ state: Bool?) {
        audioState = state
        // A pending row found at launch may be stale. Once capture confirms
        // it is live, its completion owns the stop, just like a new row.
        if firstRow != nil && state == true {
            firstRow = nil
            historyState = true
        }
        publish()
    }

    init(changed: @escaping (Bool?) -> Void) { self.changed = changed }

    func start() {
        audio.start()
        maintain()
        let timer = Timer(timeInterval: 0.8, repeats: true) { [weak self] _ in self?.maintain() }
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        audio.stop()
        close()
    }

    private func publish() {
        let next = wisprPID == nil ? false : (historyState ?? audioState)
        if next != published { published = next; changed(next) }
    }

    private func maintain() {
        let pid = NSRunningApplication.runningApplications(withBundleIdentifier: "com.electron.wispr-flow").first?.processIdentifier
        let number = pid.flatMap { _ in
            (try? FileManager.default.attributesOfItem(atPath: path)[.systemFileNumber] as? NSNumber)?.uint64Value
        }
        if pid != wisprPID || number != inode {
            close()
            wisprPID = pid
            inode = number
        }
        guard pid != nil else { publish(); return }
        if database == nil, number != nil {
            if sqlite3_open_v2(path, &database, SQLITE_OPEN_READONLY, nil) == SQLITE_OK,
               sqlite3_prepare_v2(database, "SELECT rowid, status IS NULL FROM History ORDER BY rowid DESC LIMIT 1",
                                  -1, &query, nil) == SQLITE_OK {
                attachWatcher()
            } else { close() }
        }
        if watcher == nil, query != nil { attachWatcher() }
        read()
        if historyState == nil { audio.refresh() }
        publish()
    }

    private func attachWatcher() {
        let descriptor = open(path + "-wal", O_EVTONLY | O_CLOEXEC)
        guard descriptor >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor,
            eventMask: [.write, .extend, .rename, .delete], queue: .main)
        source.setEventHandler { [weak self] in
            guard let self, let watcher = self.watcher else { return }
            if !watcher.data.intersection([.delete, .rename]).isEmpty {
                watcher.cancel()
                self.watcher = nil
            }
            self.read()
        }
        source.setCancelHandler { Darwin.close(descriptor) }
        watcher = source
        source.resume()
    }

    private func read() {
        guard let query else { return }
        let result = sqlite3_step(query)
        defer { sqlite3_reset(query) }
        if result == SQLITE_ROW {
            let id = sqlite3_column_int64(query, 0)
            let pending = sqlite3_column_int(query, 1) != 0
            // A pending row predating launch can belong to an interrupted run.
            if !hasBaseline { firstRow = pending && audioState != true ? id : nil }
            hasBaseline = true
            if !pending || id != firstRow { firstRow = nil }
            // Releasing the activation keys is part of starting hands-free.
            // Keep a known session active until Wispr changes the row status.
            historyState = firstRow == nil ? pending : nil
        } else if result == SQLITE_DONE {
            hasBaseline = true
            historyState = false
        } else if result != SQLITE_BUSY && result != SQLITE_LOCKED && historyState != true {
            historyState = nil
        }
        publish()
    }

    private func close() {
        watcher?.cancel()
        watcher = nil
        sqlite3_finalize(query)
        query = nil
        sqlite3_close(database)
        database = nil
        hasBaseline = false
        firstRow = nil
        historyState = nil
    }
}
