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
        .package(url: "https://github.com/roypadina/PadinaDesignSystem", exact: "0.1.3")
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
            linkerSettings: [.unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"])]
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
