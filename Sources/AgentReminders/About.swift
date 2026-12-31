import AppKit
import PadinaDesignSystem
import SwiftUI

enum AboutInfo {
    static let kofi = URL(string: "https://ko-fi.com/roypadina")!
    static let github = URL(string: "https://github.com/roypadina/AgentReminders")!
}

// Custom About window (the standard panel's fixed-height credits box clipped the text).
@MainActor
enum AboutWindow {
    private static var window: NSWindow?

    static func show() {
        if window == nil {
            let w = NSWindow(contentViewController: NSHostingController(rootView: AboutView()))
            w.title = "About Agent Reminders"
            w.styleMask = [.titled, .closable]
            w.isReleasedWhenClosed = false
            w.center()
            window = w
        }
        if let window { AccessoryWindows.shared.show(window) }
    }
}

struct AboutView: View {
    @ObservedObject private var notice = Updates.notice
    /// The app's own; renders pass the repo's icon and a fixed version (under XCTest both are the test runner's).
    var icon: NSImage = NSApp.applicationIconImage
    var version = "\(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "") (\(Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? ""))"

    var body: some View {
        VStack(spacing: 12) {
            Image(nsImage: icon)
                .resizable()
                .frame(width: 96, height: 96)
                .accessibilityHidden(true)  // decorative; the title below names the app

            VStack(spacing: 2) {
                Text("Agent Reminders").font(PDType.sentence)
                Text("Version \(version)")
                    .font(.callout)
                    .foregroundStyle(Look.theme.secondaryInk)
                Button("Check for Updates…") { Updates.check() }.disabled(!notice.canCheck).pdButton(tip: "Look for a newer version").padding(.top, 4)
            }

            VStack(spacing: 8) {
                Text("Made by Roy Padina").font(PDType.title)
                Text("I'm a software engineer from Israel who builds small, focused Mac tools to fix the little annoyances in my own day — then shares them free and open source. If this app saves you time, a coffee on Ko-fi keeps the next one coming. ☕")
            }
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)

            HStack {
                Link(destination: AboutInfo.kofi) {
                    Text("Support on Ko-fi ☕").frame(minWidth: 140)
                }
                .pdButton(.filled, tip: "Open ko-fi.com in the browser")

                Link(destination: AboutInfo.github) {
                    Text("GitHub").frame(minWidth: 70)
                }
                .pdButton(tip: "Open the source code in the browser")
            }

            Link("Report an issue", destination: AboutInfo.github.appendingPathComponent("issues"))
                .font(.callout).foregroundStyle(Look.theme.accent)
            Button("Agent Reminders Guide") { GuideWindow.showTour() }
                .buttonStyle(.plain)
                .font(.callout).foregroundStyle(Look.theme.accent)
                .help("A short tour: reminders from agents, the panel, one-click resume, and setting up your agents")

            Divider()

            VStack(spacing: 8) {
                Text("Have an idea, or want to help build it?").font(PDType.title)
                Text("Feature requests and pull requests are welcome. Ko-fi supporters go to the front of the queue.")
                    .font(.callout)
                    .foregroundStyle(Look.theme.secondaryInk)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)

                HStack {
                    Link(destination: URL(string: "https://github.com/roypadina/AgentReminders/issues/new?template=feature_request.yml")!) {
                        Text("Request a feature").frame(minWidth: 120)
                    }
                    .pdButton(tip: "Open the form on GitHub")

                    Link(destination: URL(string: "https://github.com/roypadina/AgentReminders/blob/main/CONTRIBUTING.md")!) {
                        Text("Contribute").frame(minWidth: 90)
                    }
                    .pdButton(tip: "How to help, on GitHub")
                }
            }

            Divider()

            VStack(spacing: 2) {
                Text("Updates by Sparkle (MIT).")
                Text("© Roy Padina · MIT")
            }
            .font(.caption)
            .foregroundStyle(Look.theme.secondaryInk)
        }
        .padding(24)
        .frame(width: 380)
        .background(Look.theme.window)
        .windowLook()
    }
}
