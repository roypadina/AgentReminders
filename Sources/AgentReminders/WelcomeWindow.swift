import PadinaDesignSystem
import ServiceManagement
import SwiftUI

/// First-launch welcome (MBX-18): where the icon is, how agents add reminders, how to get back in without the icon
/// (MBX-8, MBX-9), and the login item (MBX-17), recommended here because a closed app cannot alert. Shown once from
/// AppDelegate; the Guide tour follows it.
@MainActor
enum WelcomeWindow {
    private static var window: NSWindow?
    static var isShowing: Bool { window?.isVisible == true }

    static func show() {
        if window == nil {
            let w = NSWindow(contentViewController: NSHostingController(rootView: WelcomeView(
                onSetUpAgents: { window?.close(); SettingsWindow.shared.show(tab: "Agents") },
                onDone: { window?.close() })))
            w.title = "Welcome"
            w.styleMask = [.titled, .closable]
            w.isReleasedWhenClosed = false
            w.center()
            window = w
            // Release on close: a kept-alive window keeps the login toggle's activation subscription running.
            Task { @MainActor in
                for await _ in NotificationCenter.default.notifications(named: NSWindow.willCloseNotification, object: w) { break }
                window = nil
            }
        }
        if let window {
            UsageData.holdUntilClosed(window)
            AccessoryWindows.shared.show(window)
        }
    }
}

struct WelcomeView: View {
    let onSetUpAgents: () -> Void
    let onDone: () -> Void
    /// Renders pass the repo's icon and a fixed login state (under XCTest both are the test runner's).
    var icon: NSImage = NSApp.applicationIconImage
    var loginStatus: SMAppService.Status?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top, spacing: 12) {
                Image(nsImage: icon).resizable().frame(width: 56, height: 56).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Welcome to Agent Reminders").font(PDType.sentence)
                    Text("Your coding agent says it will check again in three days. Agent Reminders makes that true: the agent leaves a reminder, and when it is due one click brings the same session back.")
                        .foregroundStyle(Look.theme.secondaryInk).fixedSize(horizontal: false, vertical: true)
                }
            }
            row("clock.arrow.circlepath", "Agent Reminders lives in the menu bar.",
                "Its icon shows a dot and a count when a reminder is due. Click it for what is due and what comes next.")
            row("terminal", "Agents add reminders with `agent-reminders`.",
                "Set Up Agents installs a small skill so Claude Code and Codex know the command. Nothing runs until you click, unless you allow automatic runs in Settings.")
            row("questionmark.circle", "Icon missing?",
                "Open Agent Reminders again from Applications to get its window, or check System Settings › Menu Bar.")
            PDGroup(caption: "Recommended: Agent Reminders can only alert you while it is open.") {
                LaunchAtLoginToggle(preview: loginStatus)
            }
            UsageDataWelcomeToggle()
            SupportBox()
            HStack {
                Button("Set Up Agents…", action: onSetUpAgents).pdButton(tip: "Teach Claude Code and Codex the agent-reminders command")
                Spacer()
                Button("Done", action: onDone).keyboardShortcut(.defaultAction).pdButton(.filled, tip: "Close this (↩)")
            }
        }
        .padding(24)
        .frame(width: 480)
        .background(Look.theme.window)
        .windowLook()
    }

    private func row(_ symbol: String, _ title: LocalizedStringKey, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            PDCircle(.news, icon: PDIcon(symbol))
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(PDType.title)
                Text(detail).foregroundStyle(Look.theme.secondaryInk).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// Free-and-open-source note with the Ko-fi link; the welcome window's own next step stays the primary action.
struct SupportBox: View {
    var body: some View {
        Group {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Free and open source").font(PDType.title)
                    Text("If Agent Reminders saves you time, a coffee on Ko-fi keeps the next one coming.")
                        .font(.callout).foregroundStyle(Look.theme.secondaryInk).fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                Button("Support on Ko-fi ☕") { SupportPrompt.shared.openKofi() }.pdButton(tip: "Open ko-fi.com in the browser")
            }
            .padding(PDSpace.inner)
        }
        .pdCard()
    }
}

/// Settings › General and the welcome window (MBX-17): user action only, status re-read on activation.
struct LaunchAtLoginToggle: View {
    /// Renders: a fixed status instead of this process's (the test runner has no login item).
    var preview: SMAppService.Status?
    @State private var status = SMAppService.mainApp.status

    var body: some View {
        let status = preview ?? status
        Group {
            PDToggle("Open at Login", caption: status == .notFound ? "Move Agent Reminders to Applications to open it at login." : "", isOn: Binding(
                get: { status == .enabled },
                set: { on in
                    try? on ? SMAppService.mainApp.register() : SMAppService.mainApp.unregister()
                    self.status = SMAppService.mainApp.status
                }))
            if status == .requiresApproval {
                PDBlock { Button("Allow in Login Items…") { SMAppService.openSystemSettingsLoginItems() }.pdButton(small: true, tip: "Opens System Settings, where macOS asks for your OK") }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            self.status = SMAppService.mainApp.status  // the user may change it in System Settings
        }
    }
}

/// The switch with one short line, for the Welcome window.
@MainActor
struct UsageDataWelcomeToggle: View {
    @State private var on = UsageData.enabled

    var body: some View {
        if !UsageData.endpoint().isEmpty {
            PDGroup {
                PDToggle("Share anonymous usage data",
                         caption: "Once a day, with a random ID: app and macOS versions, settings, use counts and which of my other apps are installed. Change it later in Settings › General › Usage Data.",
                         isOn: Binding(get: { on }, set: {
                             on = $0
                             UsageData.enabled = $0
                         }))
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }
}
