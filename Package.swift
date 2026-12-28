// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "AgentReminders",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(
            name: "AgentRemindersCore",
            targets: ["AgentRemindersCore"]
        ),
        .executable(
            name: "AgentReminders",
            targets: ["AgentReminders"]
        )
    ],
    dependencies: [
        .package(url: "https://github.com/sparkle-project/Sparkle", from: "2.10.0"),
        // The look. An exact version: a new one may change how the app looks.
        .package(url: "https://github.com/roypadina/PadinaDesignSystem", revision: "b07390a7792746b31991701069415bf8e1f8c86d")
    ],
    targets: [
        .target(
            name: "AgentRemindersCore"
        ),
        .executableTarget(
            name: "AgentReminders",
            dependencies: ["AgentRemindersCore", .product(name: "Sparkle", package: "Sparkle"), "PadinaDesignSystem"],
            // Sparkle.framework is embedded in Contents/Frameworks (Scripts/package_app.sh). dyld resolves
            // @executable_path through the cask's `agent-reminders` symlink, so the CLI finds it too.
            // SwiftPM marks a binary as built with the SDK of its oldest macOS (14), and macOS then draws the controls of that time: say which SDK it is.
            linkerSettings: [.unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks",
                                           "-Xlinker", "-platform_version", "-Xlinker", "macos", "-Xlinker", "14.0", "-Xlinker", "27.0"])]
        ),
        .testTarget(
            name: "AgentRemindersCoreTests",
            dependencies: ["AgentRemindersCore"]
        ),
        .testTarget(
            name: "AgentRemindersScreenshotTests",
            dependencies: ["AgentReminders", "AgentRemindersCore", "PadinaDesignSystem"]
        )
    ],
    // Tools 6.0 would switch to the Swift 6 language mode; the code is written for (and tested in) Swift 5 mode.
    swiftLanguageModes: [.v5]
)
