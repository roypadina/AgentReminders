import Darwin
import Foundation

/// Runs a reminder's shell command: `/bin/zsh -l -c <command>` in its folder, in a process group of its own, with the
/// launch environment (no agent-session variables or tokens: `LaunchPlanner.launchEnvironment`), stdin empty, stdout and
/// stderr into one owner-only log of at most `outputMax` bytes. After `timeout`: SIGTERM to the group, SIGKILL after
/// `grace`. Blocks: call it off the main thread.
public enum CommandRunner {
    public static let timeout: TimeInterval = 600, grace: TimeInterval = 5, outputMax = 1 << 20
    public static let timeoutMessage = "The command did not finish within 10 minutes and was stopped"

    public struct Result: Equatable, Sendable {
        /// The exit status, or 128 + the signal that ended it.
        public var status: Int32
        public var timedOut: Bool
        /// Some of the output could not be written (a full disk).
        public var outputLost = false
    }

    /// The pipe's reader and the log, shared with the readability handler.
    private final class Output: @unchecked Sendable {
        let lock = NSLock()
        let log: FileHandle
        let max: Int
        let write: (FileHandle, Data) throws -> Void
        var kept = 0, cut = false, lost = false
        let eof = DispatchSemaphore(value: 0)
        init(log: FileHandle, max: Int, write: @escaping (FileHandle, Data) throws -> Void) { self.log = log; self.max = max; self.write = write }

        func take(_ data: Data) {
            lock.lock(); defer { lock.unlock() }
            let room = Swift.max(0, max - kept)
            if room > 0 { do { try write(log, data.prefix(room)) } catch { lost = true } }
            kept += Swift.min(room, data.count)
            if data.count > room { cut = true }
        }
    }

    /// The process groups that run now, for `endAll`.
    private static let running = NSLock()
    nonisolated(unsafe) private static var groups: Set<pid_t> = []
    nonisolated(unsafe) private static var closed = false

    /// The app ends: every running command ends too, with what it started. Blocks for `grace` at most. Programs a finished
    /// command left open stay. `closing`: none starts after this.
    public static func endAll(closing: Bool, grace: TimeInterval = 2) {
        let all = running.withLock {
            closed = closing
            return groups
        }
        for group in all { kill(-group, SIGTERM) }
        let end = DispatchTime.now() + grace
        while all.contains(where: { kill(-$0, 0) == 0 }), DispatchTime.now() < end { usleep(20_000) }
        for group in all { kill(-group, SIGKILL) }
    }

    private final class Exit: @unchecked Sendable {
        var status: Int32 = 0
        let done = DispatchSemaphore(value: 0)
    }

    public static func run(_ command: String, cwd: String, env: [String: String], log: URL, timeout: TimeInterval = timeout,
                           grace: TimeInterval = grace, outputMax: Int = outputMax,
                           write: @escaping (FileHandle, Data) throws -> Void = { try $0.write(contentsOf: $1) }, didStart: () -> Void = {}) throws -> Result {
        guard FileManager.default.createFile(atPath: log.path, contents: nil, attributes: [.posixPermissions: 0o600]),
              let logHandle = FileHandle(forWritingAtPath: log.path) else { throw CocoaError(.fileWriteUnknown) }
        defer { try? logHandle.close() }
        var fds: [Int32] = [0, 0]
        guard pipe(&fds) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let reader = FileHandle(fileDescriptor: fds[0], closeOnDealloc: true)

        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_adddup2(&actions, fds[1], 1)
        posix_spawn_file_actions_adddup2(&actions, fds[1], 2)
        posix_spawn_file_actions_addchdir_np(&actions, cwd)
        var attr: posix_spawnattr_t?
        posix_spawnattr_init(&attr)
        defer { posix_spawnattr_destroy(&attr) }
        // Its own process group, so a timeout ends everything it started; only 0–2 are inherited; default signals.
        posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK))
        posix_spawnattr_setpgroup(&attr, 0)
        var all = sigset_t(), none = sigset_t()
        sigfillset(&all)
        sigemptyset(&none)
        posix_spawnattr_setsigdefault(&attr, &all)
        posix_spawnattr_setsigmask(&attr, &none)

        let argv: [UnsafeMutablePointer<CChar>?] = (["/bin/zsh", "-l", "-c", command] as [String]).map { strdup($0) } + [nil]
        let envp: [UnsafeMutablePointer<CChar>?] = LaunchPlanner.launchEnvironment(env).map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { (argv + envp).forEach { free($0) } }
        var pid: pid_t = 0
        let spawned: Int32 = running.withLock {
            guard !closed else { return ECANCELED }
            let result = posix_spawn(&pid, "/bin/zsh", &actions, &attr, argv, envp)
            if result == 0 { groups.insert(pid) }
            return result
        }
        close(fds[1])
        guard spawned == 0 else { throw POSIXError(POSIXErrorCode(rawValue: spawned) ?? .EIO) }
        didStart()

        // Drained as it comes (a full pipe would stall the command), kept up to `outputMax`.
        let output = Output(log: logHandle, max: outputMax, write: write)
        reader.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
                output.eof.signal()
            } else {
                output.take(data)
            }
        }
        let exit = Exit()
        Thread.detachNewThread {
            var status: Int32 = 0
            while waitpid(pid, &status, 0) == -1, errno == EINTR {}
            running.withLock { _ = groups.remove(pid) }
            exit.status = status
            exit.done.signal()
        }
        var timedOut = false
        if exit.done.wait(timeout: .now() + timeout) == .timedOut {
            timedOut = true
            kill(-pid, SIGTERM)
            if exit.done.wait(timeout: .now() + grace) == .timedOut {
                kill(-pid, SIGKILL)
                exit.done.wait()
            }
        }
        // A background job still holding the pipe must not hold the run: a short wait for the rest of the output.
        _ = output.eof.wait(timeout: .now() + 1)
        reader.readabilityHandler = nil
        output.lock.lock()
        if output.cut { try? logHandle.write(contentsOf: Data("\n[Agent Reminders: output cut at \(outputMax) bytes]\n".utf8)) }
        if timedOut { try? logHandle.write(contentsOf: Data("\n[Agent Reminders: \(timeoutMessage)]\n".utf8)) }
        let lost = output.lost
        output.lock.unlock()
        let raw = exit.status
        return Result(status: raw & 0x7f == 0 ? (raw >> 8) & 0xff : 128 + (raw & 0x7f), timedOut: timedOut, outputLost: lost)
    }
}
