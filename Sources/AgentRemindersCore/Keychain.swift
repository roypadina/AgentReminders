import Foundation
import os

/// Generic-password items for the phone secrets (the ntfy access token and the fallback topic URL): never in UserDefaults
/// or `reminders.json`. Created and read by Apple-signed `/usr/bin/security`, never `SecItemAdd`: with no Team ID an item
/// this app creates is tied to this build's cdhash, so every rebuild would ask for the login password. A CLI-made item
/// trusts the CLI (partition `apple-tool:`), so every build reads it silently. Adapted from PullPing.
public enum Keychain {
    private static let account = "agent-reminders"
    private static let log = Logger(subsystem: "com.padina.agentreminders", category: "keychain")

    public static let ntfyTokenService = "com.padina.agentreminders.ntfy-token"
    public static let ntfyFallbackService = "com.padina.agentreminders.ntfy-fallback"

    /// Runs `/usr/bin/security` with these arguments and stdin; its stderr on exit 0, nil otherwise (44 = not found). The
    /// test seam: tests replace it, so they never touch the real keychain.
    nonisolated(unsafe) public static var security: ([String], String?) -> String? = runSecurity

    public static func get(_ service: String) -> String {
        security(["find-generic-password", "-s", service, "-a", account, "-g"], nil).flatMap(password) ?? ""
    }

    /// Empty value deletes the item. False (logged, service name only) when `security` fails.
    @discardableResult
    public static func set(_ service: String, _ value: String) -> Bool {
        guard get(service) != value else { return true }
        let ok: Bool
        if value.isEmpty {
            ok = security(["delete-generic-password", "-s", service, "-a", account], nil) != nil
        } else {
            // Secret goes in as hex on stdin, never argv: other users' `ps` can read argv.
            // shortcut: `security -i` truncates lines past ~4 KB (a ~2 KB secret); fine for ntfy tokens and topic URLs.
            let hex = Data(value.utf8).map { String(format: "%02x", $0) }.joined()
            ok = security(["-i"], "add-generic-password -U -s \"\(service)\" -a \"\(account)\" -X \(hex)\n") != nil
        }
        if !ok { log.error("keychain write failed: \(service, privacy: .public)") }
        return ok
    }

    /// The `-g` stderr line: `password: "text"` when printable, `password: 0xHEX` otherwise.
    static func password(_ stderr: String) -> String? {
        guard let line = stderr.split(separator: "\n").last(where: { $0.hasPrefix("password: ") }) else { return nil }
        let value = line.dropFirst("password: ".count)
        if value.hasPrefix("0x") {
            let hex = Array(value.dropFirst(2).prefix(while: \.isHexDigit))
            guard hex.count % 2 == 0 else { return nil }
            let bytes = stride(from: 0, to: hex.count, by: 2).compactMap { UInt8(String(hex[$0..<$0 + 2]), radix: 16) }
            return String(decoding: bytes, as: UTF8.self)
        }
        guard value.count >= 2, value.hasPrefix("\""), value.hasSuffix("\"") else { return nil }
        return String(value.dropFirst().dropLast())
    }

    private static func runSecurity(_ args: [String], stdin: String?) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        process.arguments = args
        let stderr = Pipe(), input = Pipe()
        process.standardError = stderr
        process.standardOutput = FileHandle.nullDevice
        if stdin != nil { process.standardInput = input }
        do { try process.run() } catch { return nil }
        if let stdin {
            input.fileHandleForWriting.write(Data(stdin.utf8))
            try? input.fileHandleForWriting.close()
        }
        let data = stderr.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return process.terminationStatus == 0 ? String(decoding: data, as: UTF8.self) : nil
    }
}
