import Foundation
import os

/// The reminders and runs files shared by the app and the CLI. Changes hold `flock` on `reminders.lock`; writes are
/// atomic (temp file + rename), owner-only (folder 0700, file 0600: prompts can hold private text). Not cached: callers
/// `load()` when they need it.
public final class ReminderStore: @unchecked Sendable {
    /// `AGENT_REMINDERS_STORE=<path>` points the app and the CLI at another file (tests, scratch runs).
    public static var defaultURL: URL {
        if let path = ProcessInfo.processInfo.environment["AGENT_REMINDERS_STORE"], !path.isEmpty { return URL(fileURLWithPath: path) }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Agent Reminders/reminders.json")
    }

    private static let log = Logger(subsystem: "com.padina.agentreminders", category: "store")
    /// nil = memory only (tests, demo).
    public let url: URL?
    private let memoryLock = NSLock()
    private var memory = ReminderFile()
    // Tests inspect the saved runs immediately before replacing the reminders.
    var beforeReplacingReminders: (() -> Void)?
    /// false (the CLI): an unreadable file is never moved aside; it reads as empty, nothing is written and `failure` says so.
    private let repair: Bool
    /// The first file left alone (unreadable without `repair`, a read error, a newer version) or failed save; the CLI
    /// reports it and exits 1, the app shows it in a note.
    public private(set) var failure: String?
    /// No right to read the file or to write in its folder (an agent's sandbox); nothing was changed.
    public private(set) var isDenied = false
    /// The app: the unreadable file was moved aside (`repairedName`; it shows a note). Cleared by the caller.
    public var repaired: Bool { get { repairedName != nil } set { if !newValue { repairedName = nil } } }
    /// `reminders.broken.json`, then `reminders.broken-2.json`…
    public private(set) var repairedName: String?
    /// The app: the run record was lost. Cleared after showing the note.
    public var lostRuns: String?
    /// The date read with reminders.json, or after saving it, under the same lock.
    public private(set) var modified: Date?
    /// The app: the longest wait for a command that holds the lock, so it never freezes. nil (the CLI) waits.
    private let patience: TimeInterval?
    /// The last `load` or `attempt` gave up waiting: nothing was read or changed.
    public private(set) var isBusy = false

    public init(url: URL?, repair: Bool = true, patience: TimeInterval? = nil) { self.url = url; self.repair = repair; self.patience = patience }

    /// `runs/` beside the file: prompts (0600) and scripts (0700), kept 7 days; nil for a memory store.
    public var runsDirectory: URL? { url?.deletingLastPathComponent().appendingPathComponent("runs") }

    public var runRecordURL: URL? {
        url.map { $0.deletingLastPathComponent()
            .appendingPathComponent($0.deletingPathExtension().lastPathComponent + "-runs.json") }
    }

    public func load() -> ReminderFile {
        guard let url else { return memoryLock.withLock { memory } }
        return locked(url, patience, reading: true) { hasLock in
            let (file, _, _, broken) = readFiles(url)
            if broken, hasLock {
                repairedName = moveAside(url)
                if repaired { modified = nil }
            }
            return file
        } ?? ReminderFile()
    }

    /// flock → load → body → atomic save (only when changed) → unlock. A throwing body saves nothing.
    @discardableResult
    public func mutate<R>(_ body: (inout ReminderFile) throws -> R) rethrows -> R? {
        try mutate(body, afterSave: { _ in })
    }

    /// Like `mutate`, within the app's patience. nil = busy or a file problem.
    public func attempt<R>(_ body: (inout ReminderFile) -> R) -> R? {
        mutate(body, patience: patience, afterSave: { _ in })
    }

    /// Lets the CLI finish history for this save before another process can read or change the reminders.
    func mutate<R>(_ body: (inout ReminderFile) throws -> R, patience: TimeInterval? = nil, afterSave: (R) -> Void) rethrows -> R? {
        guard let url else {
            return try memoryLock.withLock {
                var file = memory
                let result = try body(&file)
                memory = file
                afterSave(result)
                return result
            }
        }
        return try locked(url, patience) { _ -> R? in
            guard let runURL = runRecordURL else { return nil }
            let (before, status, previousRuns, broken) = readFiles(url)
            guard failure == nil else { return nil }
            var file = before
            let result = try body(&file)
            let changed = file.version != before.version || file.reminders != before.reminders
            let marked = before.runRecord == RunRecord.currentVersion
            let lost = marked ? status != .ready : status == .ready
            let canWriteRuns = repair || !(marked && lost)
            let saveRuns = canWriteRuns && (file.runs != before.runs || (changed && (!marked || status != .ready)) || (repair && lost))
            var moved: String?
            var wroteRuns = false, saved = false
            defer {
                if wroteRuns, !saved {
                    if let previousRuns { try? save(previousRuns, to: runURL) }
                    else { try? FileManager.default.removeItem(at: runURL) }
                }
            }
            if saveRuns {
                if status == .damaged {
                    guard let name = moveAside(runURL) else { return nil }
                    moved = name
                }
                guard write(file.runs, to: runURL) else {
                    if let moved { try? FileManager.default.moveItem(at: runURL.deletingLastPathComponent().appendingPathComponent(moved), to: runURL) }
                    return nil
                }
                wroteRuns = true
            }
            if broken {
                guard let name = moveAside(url) else { return nil }
                repairedName = name
                modified = nil
            }
            // A partial first save leaves the new record in place. A restart with an old list moves over again.
            if changed || (saveRuns && before.runRecord != RunRecord.currentVersion) {
                file.runRecord = RunRecord.currentVersion
                beforeReplacingReminders?()
                guard write(file, to: url) else { return nil }
                modified = fileDate(url)
            }
            if saveRuns, repair, lost, !before.reminders.isEmpty {
                lostRuns = (moved.map { "Agent Reminders moved it to \($0) beside it. " } ?? "") + Self.lostText
            }
            saved = true
            afterSave(result)
            return result
        } ?? nil
    }

    private func locked<R>(_ url: URL, _ patience: TimeInterval?, reading: Bool = false, _ body: (Bool) throws -> R) rethrows -> R? {
        let dir = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let lockURL = dir.appendingPathComponent("reminders.lock")
        let fd = open(lockURL.path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        defer { if fd >= 0 { close(fd) } }
        isBusy = false
        isDenied = false
        failure = nil
        if fd >= 0 {
            let end = patience.map { DispatchTime.now() + $0 }
            while true {
                if flock(fd, end == nil ? LOCK_EX : LOCK_EX | LOCK_NB) == 0 { return try body(true) }
                guard errno == EINTR || errno == EWOULDBLOCK else { break }
                if let end, DispatchTime.now() >= end { isBusy = true; return nil }
                usleep(10_000)
            }
        }
        if reading { return try body(false) }
        let code = errno
        isDenied = code == EACCES || code == EPERM || code == EROFS || code == ENOENT
        failure = "\(lockURL.path) could not be locked (\(String(cString: strerror(code)))); nothing was changed"
        return nil
    }

    private enum RecordStatus { case ready, missing, damaged, refused }

    private static let lostText = "Each automatic reminder waits for your click once, for it may have run already."

    private func readFiles(_ url: URL) -> (ReminderFile, RecordStatus, Data?, Bool) {
        let (data, loaded, broken) = read(url)
        modified = fileDate(url)
        guard var file = loaded, let runURL = runRecordURL else { return (ReminderFile(), .refused, nil, false) }
        let (record, status, recordData) = readRuns(runURL)
        let marked = file.runRecord == RunRecord.currentVersion
        file.runs = record
        if status == .damaged, !marked {
            failure = unreadable(runURL)
        } else if status != .refused {
            if !marked, let data { file.runs.include(RunRecord.movedOver(from: data)) }
            if (marked && status != .ready && repair) || (!marked && status == .ready) {
                file.runs.lost(file.reminders)
            }
        }
        return (file, status, recordData, broken && failure == nil)
    }

    private func fileDate(_ url: URL) -> Date? {
        try? FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date
    }

    private func unreadable(_ url: URL) -> String {
        "\(url.path) is unreadable; nothing was changed (fix the file or move it aside)"
    }

    private func reportReadError(_ error: Error, at url: URL) {
        let ns = error as NSError
        isDenied = (error as? CocoaError)?.code == .fileReadNoPermission ||
            (ns.domain == NSPOSIXErrorDomain && (ns.code == Int(EACCES) || ns.code == Int(EPERM)))
        failure = "\(url.path) could not be read (\(error.localizedDescription)); nothing was changed"
    }

    private func reportNewer(_ version: Int, at url: URL) {
        failure = "\(url.path) is from a newer version of Agent Reminders (file version \(version)); update Agent Reminders. Nothing was changed"
    }

    private func readRuns(_ url: URL) -> (RunRecord, RecordStatus, Data?) {
        var info = stat()
        if lstat(url.path, &info) != 0 {
            if errno == ENOENT { return (RunRecord(), .missing, nil) }
            reportReadError(NSError(domain: NSPOSIXErrorDomain, code: Int(errno)), at: url)
            return (RunRecord(), .refused, nil)
        }
        let data: Data
        do {
            guard (info.st_mode & S_IFMT) == S_IFREG else { throw CocoaError(.fileReadUnknown) }
            data = try Data(contentsOf: url)
        } catch {
            reportReadError(error, at: url)
            return (RunRecord(), .refused, nil)
        }
        do {
            let record = try Self.decoder.decode(RunRecord.self, from: data)
            return record.version == 0 ? (RunRecord(), .missing, data) : (record, .ready, data)
        } catch let newer as ReminderFile.TooNew {
            reportNewer(newer.version, at: url)
        } catch is RunRecord.ForeignFile {
            failure = unreadable(url)
        } catch {
            return (RunRecord(), .damaged, data)
        }
        return (RunRecord(), .refused, nil)
    }

    /// Missing or 0 bytes = empty. A damaged file is moved aside only while holding the lock.
    private func read(_ url: URL) -> (Data?, ReminderFile?, Bool) {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return (nil, ReminderFile(), false)
        } catch {
            reportReadError(error, at: url)
            return (nil, nil, false)
        }
        if data.isEmpty { return (nil, ReminderFile(), false) }
        do {
            return (data, try Self.decoder.decode(ReminderFile.self, from: data), false)
        } catch let newer as ReminderFile.TooNew {
            reportNewer(newer.version, at: url)
        } catch is RunRecord.ForeignFile {
            failure = unreadable(url)
        } catch where !repair {
            failure = unreadable(url)
        } catch {
            return (nil, ReminderFile(), true)
        }
        return (nil, nil, false)
    }

    /// Every copy is kept: an older one can be all that is left of the reminders.
    private func moveAside(_ url: URL) -> String? {
        let base = url.deletingPathExtension().path + ".broken"
        func copy(_ n: Int) -> URL { URL(fileURLWithPath: base + (n == 1 ? "" : "-\(n)") + ".json") }
        var n = 1, info = stat()
        while lstat(copy(n).path, &info) == 0 { n += 1 }
        do {
            try FileManager.default.moveItem(at: url, to: copy(n))
            return copy(n).lastPathComponent
        } catch {
            failure = "\(url.path) is unreadable and could not be moved aside (\(error.localizedDescription)); nothing was changed"
            return nil
        }
    }

    private func write<T: Encodable>(_ file: T, to url: URL) -> Bool {
        do {
            try save(Self.encoder.encode(file), to: url)
            return true
        } catch {
            Self.log.error("save failed: \(error.localizedDescription, privacy: .public)")
            // No such file: the folder could not be made either.
            isDenied = [.fileWriteNoPermission, .fileNoSuchFile].contains((error as? CocoaError)?.code)
            failure = "could not save \(url.path): \(error.localizedDescription)"
            return false
        }
    }

    private func save(_ data: Data, to url: URL) throws {
        try data.write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    public static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]  // hand-readable: agents and users may inspect it
        return encoder
    }()

    public static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()
}
