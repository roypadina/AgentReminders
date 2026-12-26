import AppKit
import PadinaDesignSystem
import SwiftUI

/// Own Settings window (MBX-16): `SettingsLink`/`openSettings` are unreliable in a menu-bar-only app.
@MainActor
final class SettingsWindow {
    static let shared = SettingsWindow()
    var store: Store?  // set once at launch
    private var window: NSWindow?

    /// `tab`: a page name ("Agents") to switch to; nil reopens on the last one.
    func show(tab: String? = nil) {
        guard let store else { return }
        if window?.isVisible != true { UsageData.count("settingsOpened") }  // the window is kept: count shows, not re-focus
        if let tab { UserDefaults.standard.set(tab, forKey: DefaultsKey.settingsTab) }  // an open window follows it
        if window == nil { window = PDSettingsWindow.make(SettingsRoot(store: store), autosave: "SettingsWindow") }
        if let window { AccessoryWindows.shared.show(window) }
    }
}

/// The pages; the last one is remembered for the next open (SET-3).
struct SettingsRoot: View {
    /// What a page has for itself beside the sidebar (renders and Guide pictures draw pages alone).
    static let paneWidth: CGFloat = 583
    let store: Store
    @AppStorage(DefaultsKey.settingsTab) private var page = "General"

    var body: some View {
        PDSettings([
            PDSettingsPage("General", symbol: "gearshape") { GeneralTab(store: store) },
            PDSettingsPage("Pop-ups", symbol: "rectangle.stack") { PopupsTab(store: store) },
            PDSettingsPage("Sessions", symbol: "terminal") { SessionsTab() },
            PDSettingsPage("Agents", symbol: "sparkles") { AgentsTab() },
            PDSettingsPage("Phone", symbol: "iphone") { PhoneTab(store: store) },
        ], selection: $page)
        .windowLook()
    }
}
