import AppKit
import AgentRemindersCore

let environment = ProcessInfo.processInfo.environment
let arguments = Array(CommandLine.arguments.dropFirst())

func finish(_ result: (output: String, error: String, status: Int32)) -> Never {
    if !result.output.isEmpty { print(result.output) }
    if !result.error.isEmpty { FileHandle.standardError.write(Data((result.error + "\n").utf8)) }
    exit(result.status)
}

if CLI.isCLIInvocation(arguments, program: CommandLine.arguments[0]) {
    // `agent-reminders …` (the cask symlinks this binary as `agent-reminders`): no app, just the shared reminders file. The CLI never starts
    // or signals the app: it only asks whether one is running (not this process).
    let appRunning = { NSRunningApplication.runningApplications(withBundleIdentifier: "com.padina.agentreminders").contains { $0.processIdentifier != getpid() } }
    finish(CLI.run(arguments.isEmpty ? ["--help"] : arguments, store: ReminderStore(url: ReminderStore.defaultURL, repair: false), env: environment,
                   now: Date(), clock: { Date() }, appRunning: appRunning, installed: { $0.isInstalled },
                   settings: { LaunchSettings.saved() },
                   version: AppVersion.current))
} else {
    AgentRemindersApp.main()
}
