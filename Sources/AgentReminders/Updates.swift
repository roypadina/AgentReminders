import AppKit
import Sparkle

/// Sparkle updater: feed URL + public key come from Info.plist.
@MainActor enum Updates {
    static let notice = UpdateNotice(
        name: GuideApp.name, theme: GuideApp.theme,
        releaseNotes: URL(string: "https://github.com/roypadina/AgentReminders/blob/main/CHANGELOG.md")!,
        isBusy: { GuideApp.isBusy || GuideWindow.isShowing || !AlertPanels.shared.isEmpty || AppDelegate.store?.quitWarning != nil },
        makeWay: { SupportPrompt.shared.makeWay() },
        userCheck: { StatusItem.shared.closePopover(); $0.checkForUpdates() }
    )
    static let controller: SPUStandardUpdaterController = {
        let controller = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: presenter, userDriverDelegate: presenter)
        notice.bind(controller.updater)
        return controller
    }()
    static func check() { notice.checkForUpdates() }
    static func menuAction() {
        if notice.offeredVersion != nil { notice.showWhatsNew() } else { check() }
    }
    static var menuTitle: String { notice.offeredVersion.map { "Install Update \($0)…" } ?? "Check for Updates…" }
    private static let presenter = Presenter(notice: notice)

    private final class Presenter: NSObject, SPUUpdaterDelegate, @preconcurrency SPUStandardUserDriverDelegate {
        private let notice: UpdateNotice

        init(notice: UpdateNotice) { self.notice = notice }

        @MainActor
        func updater(_ updater: SPUUpdater, shouldProceedWithUpdate item: SUAppcastItem, updateCheck: SPUUpdateCheck) throws {
            try notice.updater(updater, shouldProceedWithUpdate: item, updateCheck: updateCheck)
        }

        @MainActor
        func updaterDidNotFindUpdate(_ updater: SPUUpdater, error: Error) {
            notice.updaterDidNotFindUpdate(updater, error: error)
        }

        @MainActor
        func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: Error?) {
            notice.updater(updater, didFinishUpdateCycleFor: updateCheck, error: error)
        }

        @MainActor
        func updater(_ updater: SPUUpdater, userDidMake choice: SPUUserUpdateChoice, forUpdate item: SUAppcastItem, state: SPUUserUpdateState) {
            notice.updater(updater, userDidMake: choice, forUpdate: item, state: state)
        }

        nonisolated func standardUserDriverWillShowReleaseNotesText(_ original: NSAttributedString, forUpdate item: SUAppcastItem,
                                                                   withBundleDisplayVersion installed: String,
                                                                   bundleVersion: String) -> NSAttributedString? {
            notice.standardUserDriverWillShowReleaseNotesText(original, forUpdate: item, withBundleDisplayVersion: installed,
                                                              bundleVersion: bundleVersion)
        }

        var supportsGentleScheduledUpdateReminders: Bool { true }

        func standardUserDriverWillHandleShowingUpdate(_ handleShowingUpdate: Bool, forUpdate update: SUAppcastItem, state: SPUUserUpdateState) {
            guard handleShowingUpdate else { return }
            MainActor.assumeIsolated {
                notice.standardUserDriverWillHandleShowingUpdate(handleShowingUpdate, forUpdate: update, state: state)
                SupportPrompt.shared.makeWay()  // the update alert comes first, also when activation is refused
                NSApp.setActivationPolicy(.regular)
                // Check for Updates… is a click: come to the front; a scheduled check only asks (never steals focus).
                if state.userInitiated { NSApp.activate(ignoringOtherApps: true) } else { NSApp.activate() }
            }
        }

        func standardUserDriverWillFinishUpdateSession() {
            DispatchQueue.main.async {  // after Sparkle's window has closed
                if !NSApp.windows.contains(where: { $0.isVisible && $0.canBecomeMain }) {
                    NSApp.setActivationPolicy(.accessory)
                }
            }
        }
    }
}
