import Foundation
import os

/// `reminders.json`, shared by the app and the `agent-reminders` CLI. Every access holds `flock` on `reminders.lock`; writes are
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
    /// The app: the longest wait for a command that holds the lock, so it never freezes. nil (the CLI) waits.
    private let patience: TimeInterval?
    /// The last `load` or `attempt` gave up waiting: nothing was read or changed.
    public private(set) var isBusy = false

    public init(url: URL?, repair: Bool = true, patience: TimeInterval? = nil) { self.url = url; self.repair = repair; self.patience = patience }

    /// `runs/` beside the file: prompts (0600) and scripts (0700), kept 7 days; nil for a memory store.
    public var runsDirectory: URL? { url?.deletingLastPathComponent().appendingPathComponent("runs") }

    public func load() -> ReminderFile {
        guard let url else { return memoryLock.withLock { memory } }
        return locked(url, patience) { read(url) ?? ReminderFile() } ?? ReminderFile()
    }

    /// flock → load → body → atomic save (only when changed) → unlock. Returns what body returns; a throwing body saves nothing.
    @discardableResult
    public func mutate<R>(_ body: (inout ReminderFile) throws -> R) rethrows -> R {
        try mutate(body, afterSave: { _ in })
    }

    /// `mutate` within the app's patience: nil = busy, `body` did not run.
    public func attempt<R>(_ body: (inout ReminderFile) -> R) -> R? {
        guard let url else { return mutate(body) }
        return locked(url, patience) { mutateLocked(url, body, afterSave: { _ in }) }
    }

    /// Lets the CLI finish history for this save before another process can read or change the reminders.
    func mutate<R>(_ body: (inout ReminderFile) throws -> R, afterSave: (R) -> Void) rethrows -> R {
        guard let url else {
            return try memoryLock.withLock {
                let result = try body(&memory)
                afterSave(result)
                return result
            }
        }
        return try locked(url, nil) { try mutateLocked(url, body, afterSave: afterSave) }!  // no limit: never nil
    }

    private func mutateLocked<R>(_ url: URL, _ body: (inout ReminderFile) throws -> R, afterSave: (R) -> Void) rethrows -> R {
        let loaded = read(url)
        var file = loaded ?? ReminderFile()
        let before = file
        let result = try body(&file)
        if file != before, loaded != nil { write(file, to: url) }
        if loaded != nil, failure == nil { afterSave(result) }
        return result
    }

    /// nil = another process held the lock for longer than `patience`.
    private func locked<R>(_ url: URL, _ patience: TimeInterval?, _ body: () throws -> R) rethrows -> R? {
        let dir = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let fd = open(dir.appendingPathComponent("reminders.lock").path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        defer { if fd >= 0 { flock(fd, LOCK_UN); close(fd) } }
        if fd < 0 { Self.log.error("reminders.lock could not be opened; going on without the lock") }
        else if let patience {
            let end = DispatchTime.now() + patience
            while flock(fd, LOCK_EX | LOCK_NB) != 0, errno == EWOULDBLOCK || errno == EINTR {
                guard DispatchTime.now() < end else { isBusy = true; return nil }
                usleep(10_000)
            }
        } else { flock(fd, LOCK_EX) }
        isBusy = false
        return try body()
    }

    /// Missing or 0 bytes = empty. Unreadable = renamed (`repairedName`), empty; without `repair`, left alone. nil = left
    /// alone and never written over: a read error other than a missing file, a file from a newer Agent Reminders, or unreadable
    /// without `repair`.
    private func read(_ url: URL) -> ReminderFile? {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return ReminderFile()
        } catch {
            isDenied = (error as? CocoaError)?.code == .fileReadNoPermission
            failure = failure ?? "\(url.path) could not be read (\(error.localizedDescription)); nothing was changed"
            return nil
        }
        if data.isEmpty { return ReminderFile() }  // 0 bytes (a crash mid-create, `touch`): empty, not unreadable
        do {
            return try Self.decoder.decode(ReminderFile.self, from: data)
        } catch let newer as ReminderFile.TooNew {
            failure = failure ?? "\(url.path) is from a newer version of Agent Reminders (file version \(newer.version)); update Agent Reminders. Nothing was changed"
            return nil
        } catch where !repair {
            failure = failure ?? "\(url.path) is unreadable; nothing was changed (fix the file or move it aside)"
            return nil
        } catch {
            // Every copy is kept: an older one can be all that is left of the reminders.
            func copy(_ n: Int) -> URL { url.deletingLastPathComponent().appendingPathComponent(n == 1 ? "reminders.broken.json" : "reminders.broken-\(n).json") }
            var n = 1
            while FileManager.default.fileExists(atPath: copy(n).path) { n += 1 }
            do { try FileManager.default.moveItem(at: url, to: copy(n)) } catch {
                failure = failure ?? "\(url.path) is unreadable and could not be moved aside (\(error.localizedDescription)); nothing was changed"
                return nil
            }
            repairedName = copy(n).lastPathComponent
            Self.log.error("reminders file unreadable, moved to \(copy(n).lastPathComponent, privacy: .public)")
            return ReminderFile()
        }
    }

    private func write(_ file: ReminderFile, to url: URL) {
        var isSaved = false
        do {
            try Self.encoder.encode(file).write(to: url, options: .atomic)
            isSaved = true
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        } catch {
            Self.log.error("reminders save failed: \(error.localizedDescription, privacy: .public)")
            // No such file: the folder could not be made either.
            isDenied = !isSaved && [.fileWriteNoPermission, .fileNoSuchFile].contains((error as? CocoaError)?.code)
            failure = failure ?? "could not save \(url.path): \(error.localizedDescription)"
        }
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
