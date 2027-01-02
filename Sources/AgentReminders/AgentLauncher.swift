import AppKit
import os
import AgentRemindersCore

extension Launcher {
    /// Settings › Sessions' picker, `agent-reminders show --plan` and every launch: is the launcher's app installed (Custom: always)?
    var isInstalled: Bool { bundleIDs.isEmpty || bundleIDs.contains { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) != nil } }
}

/// Writes a run's prompt (0600) and script (0700) under `runs/`, then runs the launch line and stops: Agent Reminders never talks
/// to the agent. The prompt text never reaches a shell line or the log.
enum AgentLauncher {
    /// What one `/bin/zsh` run left behind: `status` nil = timed out (or `startError`: it never started or its files failed).
    struct Run { var status: Int32? = nil, stdout = Data(), stderr = "", startError: String? = nil }
    /// Runs `/bin/zsh <arguments>` in `cwd` (nil = inherited) with `environment`, at most `timeout` seconds. Tests pass a fake,
    /// which never spawns.
    typealias Runner = (_ arguments: [String], _ cwd: String?, _ environment: [String: String], _ captureStdout: Bool, _ timeout: TimeInterval) -> Run

    static let log = Logger(subsystem: "com.padina.agentreminders", category: "launch")
    static var runsDir: URL { ReminderStore.defaultURL.deletingLastPathComponent().appendingPathComponent("runs") }
    private static let keep: TimeInterval = 7 * 86_400
    /// `ghostex` calls; the launch line's own limit is `LaunchPlan.timeout`.
    private static let timeout: TimeInterval = 10

    /// `error` nil = launched (or, resuming in Ghostex, sent to the session open there); else the exit status and stderr tail, or
    /// the timeout. `timedOut` means the launch line was stopped and the session may have started. `note` goes after the launcher's name in the run detail: " (focused running session)", " (not shown)".
    static func launch(_ plan: LaunchPlan) async -> (error: String?, note: String, timedOut: Bool) {
        let result = await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async { continuation.resume(returning: run(plan, runsDir: runsDir, runner: processRunner(runsDir: runsDir), watch: Watch())) }
        }
        if let error = result.error {
            log.error("launch failed: \(plan.title, privacy: .private): \(error, privacy: .public)")
        } else {
            log.info("launched \(plan.title, privacy: .private)\(result.note, privacy: .public)")
        }
        return result
    }

    /// How long the launcher waits for the script to reach the agent, and then for an agent that ends at once (its program is
    /// missing, the session can't be resumed). A script that never says it started counts as launched: a custom command may
    /// open it later.
    struct Watch { var start: TimeInterval = 10, agent: TimeInterval = 2 }

    /// `watch` nil: only the launch line's own answer counts.
    static func run(_ plan: LaunchPlan, runsDir: URL, runner: Runner, watch: Watch? = nil) -> (error: String?, note: String, timedOut: Bool) {
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: runsDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        } catch {
            return ("Couldn't write the run files: \(error.localizedDescription)", "", false)
        }
        var environment = LaunchPlanner.launchEnvironment(ProcessInfo.processInfo.environment)
        // A resume whose session is already open in Ghostex: send it the draft line (focused first on Open & Show), no second copy
        // on one transcript.
        if let check = plan.focusRunning {
            switch ask(check, environment: environment, runner: runner, read: { GhostexSessions.found($0, plan: plan) }) {
            case .open(let ref)?: return draft(plan, ref: ref, environment: environment, runsDir: runsDir, runner: runner)
            case .notOpen?: break
            case nil: return ("Ghostex did not answer when asked if this session is already open, so no second copy was started; make sure it is running, then try again", "", false)
            }
        }
        do {
            removeOldRuns(in: runsDir)
            if !plan.promptPath.isEmpty { try write(plan.promptText, to: plan.promptPath, mode: 0o600) }
            try write(watch == nil ? plan.script : watched(plan), to: plan.scriptPath, mode: 0o700)
        } catch {
            return ("Couldn't write the run files: \(error.localizedDescription)", "", false)
        }
        if plan.needsGhostexProject {
            guard let projects = ghostex(["projects", "--json"], environment: environment, runner: runner) else {
                return ("Ghostex did not answer when asked for its projects; make sure it is running, then try again", "", false)
            }
            guard let project = GhostexProjects.pick(projects, cwd: plan.cwd) else {
                return ("Ghostex listed no project; open a folder in Ghostex once, then try again", "", false)
            }
            environment["AGENT_REMINDERS_GHOSTEX_PROJECT"] = project
        }
        // login shell: Homebrew and ~/.local/bin on PATH
        let result = runner(["-lc", plan.launchLine], plan.cwd, environment, plan.needsGhostexProject, plan.timeout.seconds)
        if let startError = result.startError { return (startError, "", false) }
        guard let status = result.status else { return (plan.timeout.message, "", true) }
        guard status == 0 else {
            let tail = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines).suffix(300)
            return ("The launcher exited with status \(status)" + (tail.isEmpty ? "" : ": \(tail)"), "", false)
        }
        if let watch, let status = earlyExit(plan, watch) {
            return ("The agent ended at once with status \(status). Its terminal window shows why", "", false)
        }
        // Ghostex starts the new session off-screen: Open & Show brings it forward by the ref create-session printed (a miss is
        // no failure); Open Without Showing leaves it there.
        guard plan.needsGhostexProject else { return (nil, "", false) }
        guard plan.focus == .show else { return (nil, GhostexSessions.notShownNote, false) }
        let focused = GhostexSessions.globalRef(result.stdout).flatMap { ghostex(GhostexSessions.focus(globalRef: $0), environment: environment, runner: runner) }
        return (nil, focused != nil ? "" : " (not focused)", false)
    }

    private static func startedPath(_ plan: LaunchPlan) -> String { plan.scriptPath + ".started" }
    private static func exitPath(_ plan: LaunchPlan) -> String { plan.scriptPath + ".exit" }

    /// The plan's script with a mark before the agent and its exit status after it. Not in the plan: `show --plan` shows what runs.
    private static func watched(_ plan: LaunchPlan) -> String {
        let q = LaunchPlanner.shellQuote
        return plan.script.replacingOccurrences(of: "\n\(plan.command)\n", with: "\nprint >| \(q(startedPath(plan)))\n\(plan.command)\nprint $? >| \(q(exitPath(plan)))\n")
    }

    /// The exit status of an agent that failed right after its start; nil = it runs, ended well, or nobody knows.
    private static func earlyExit(_ plan: LaunchPlan, _ watch: Watch) -> Int? {
        guard watched(plan) != plan.script else { return nil }  // VS Code: no agent in the script
        func wait<T>(_ seconds: TimeInterval, _ read: () -> T?) -> T? {
            let end = DispatchTime.now() + seconds
            while true {
                if let found = read() { return found }
                guard DispatchTime.now() < end else { return nil }
                usleep(50_000)
            }
        }
        guard wait(watch.start, { FileManager.default.fileExists(atPath: startedPath(plan)) ? true : nil }) != nil else { return nil }
        let status = wait(watch.agent) {
            (try? String(contentsOfFile: exitPath(plan), encoding: .utf8)).flatMap { Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
        }
        // A launch line that waits for the agent comes back late: how long the agent ran counts.
        func written(_ path: String) -> Date? { try? FileManager.default.attributesOfItem(atPath: path)[.modificationDate] as? Date }
        if let from = written(startedPath(plan)), let to = written(exitPath(plan)), to.timeIntervalSince(from) > watch.agent { return nil }
        return status == 0 ? nil : status
    }

    /// The session is open in Ghostex: writes the prompt (0600) and sends it the draft line. `ref`: its Ghostex ref from the
    /// reuse check; without one the line keeps the agent session id.
    private static func draft(_ plan: LaunchPlan, ref: String?, environment: [String: String], runsDir: URL, runner: Runner) -> (error: String?, note: String, timedOut: Bool) {
        do {
            removeOldRuns(in: runsDir)
            try write(plan.promptText, to: plan.promptPath, mode: 0o600)
        } catch {
            return ("Couldn't write the run files: \(error.localizedDescription)", "", false)
        }
        var line = plan.draftLine
        if let ref, line?.count == 3 { line?[1] = ref }
        let failed = "Couldn't send the prompt to the running session in Ghostex (prompt not sent)"
        guard let line else { return (failed, "", false) }
        let result = runner(GhostexSessions.shell(line), nil, environment, true, timeout)
        if result.status == nil, result.startError == nil {
            return ("Timed out sending the prompt to the running session in Ghostex. It may have been sent.", "", true)
        }
        guard result.status == 0 else { return (failed, "", false) }
        return (nil, plan.focus == .show ? GhostexSessions.focusedNote : GhostexSessions.runningNote, false)
    }

    /// `read` of what `ghostex <args>` printed, whatever its exit status (`focus --if-running` exits 3 for "not running"); asked
    /// once more when that gives nil. Still nil = no answer, logged.
    private static func ask<T>(_ args: [String], environment: [String: String], runner: Runner, read: (Data) -> T?) -> T? {
        for _ in 0..<2 {
            let result = runner(GhostexSessions.shell(args), nil, environment, true, timeout)
            if result.status != nil, let answer = read(result.stdout) { return answer }
        }
        log.error("ghostex \(args.first ?? "", privacy: .public) gave no usable answer, twice: not known whether the session is open")
        return nil
    }

    /// stdout of `ghostex <args>` in a login shell; nil on failure.
    private static func ghostex(_ args: [String], environment: [String: String], runner: Runner) -> Data? {
        let result = runner(GhostexSessions.shell(args), nil, environment, true, timeout)
        return result.status == 0 ? result.stdout : nil
    }

    /// The real runner. stderr and stdout go to files, not pipes: a launcher that leaves a child holding a pipe open would block
    /// the read.
    static func processRunner(runsDir: URL) -> Runner {
        { arguments, cwd, environment, captureStdout, timeout in
            let fm = FileManager.default
            let base = runsDir.appendingPathComponent(UUID().uuidString).path
            let stderrPath = base + ".stderr", stdoutPath = base + ".stdout"
            guard fm.createFile(atPath: stderrPath, contents: nil), let stderr = FileHandle(forWritingAtPath: stderrPath),
                  fm.createFile(atPath: stdoutPath, contents: nil), let stdout = FileHandle(forWritingAtPath: stdoutPath) else {
                return Run(startError: "Couldn't write the run files")
            }
            defer {
                try? stderr.close(); try? fm.removeItem(atPath: stderrPath)
                try? stdout.close(); try? fm.removeItem(atPath: stdoutPath)
            }
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/zsh")
            process.arguments = arguments
            if let cwd { process.currentDirectoryURL = URL(fileURLWithPath: cwd) }
            process.environment = environment
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = captureStdout ? stdout : FileHandle.nullDevice
            process.standardError = stderr
            let done = DispatchSemaphore(value: 0)
            process.terminationHandler = { _ in done.signal() }
            do { try process.run() } catch { return Run(startError: "Couldn't start the launcher: \(error.localizedDescription)") }
            if done.wait(timeout: .now() + timeout) == .timedOut { process.terminate(); return Run() }
            return Run(status: process.terminationStatus, stdout: fm.contents(atPath: stdoutPath) ?? Data(),
                       stderr: (try? String(contentsOfFile: stderrPath, encoding: .utf8)) ?? "")
        }
    }

    private static func write(_ text: String, to path: String, mode: Int) throws {
        guard FileManager.default.createFile(atPath: path, contents: Data(text.utf8), attributes: [.posixPermissions: mode]) else {
            throw CocoaError(.fileWriteUnknown)
        }
    }

    /// Prompts and scripts older than 7 days.

    static func removeOldRuns(in runsDir: URL) {
        let fm = FileManager.default
        let cutoff = Date().addingTimeInterval(-keep)
        for url in (try? fm.contentsOfDirectory(at: runsDir, includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey])) ?? [] {
            if let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .isRegularFileKey]), values.isRegularFile == true,
               let date = values.contentModificationDate, date < cutoff {
                try? fm.removeItem(at: url)
            }
        }
    }
}
