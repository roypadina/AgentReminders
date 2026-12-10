import Foundation

/// `agent-reminders --version` and `setup status`: Bundle.main's, else the Info.plist beside the real executable (through the cask's
/// `agent-reminders` symlink Bundle.main may be the link's folder); "" in a development build.
enum AppVersion {
    static var current: String {
        if let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String { return version }
        guard let exe = Bundle.main.executableURL?.resolvingSymlinksInPath() else { return "" }
        let plist = exe.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Info.plist")
        return NSDictionary(contentsOf: plist)?["CFBundleShortVersionString"] as? String ?? ""
    }
}
