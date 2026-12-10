import Foundation

/// Where a Claude Code session was started. `claude --resume <id>` finds a session only from that folder, and the agent
/// that sets a reminder can't know it (its shell may have moved); the transcript records it.
public enum ClaudeSessions {
    static let maxBytes = 256 * 1024
    static let maxLines = 20

    /// The first `cwd` in the first lines of `<config>/projects/*/<id>.jsonl`, for `$CLAUDE_CONFIG_DIR` then `~/.claude`.
    /// nil = no transcript, or none of those lines has one.
    public static func launchDirectory(sessionID: String, env: [String: String]) -> String? {
        guard LaunchPlanner.isValidSessionID(sessionID) else { return nil }  // never a path
        let fm = FileManager.default
        for projects in projectDirectories(env: env).map(URL.init(fileURLWithPath:)) {
            for entry in (try? fm.contentsOfDirectory(atPath: projects.path)) ?? [] {
                let path = projects.appendingPathComponent(entry).appendingPathComponent("\(sessionID).jsonl").path
                if let cwd = head(path)?.cwd { return cwd }
            }
        }
        return nil
    }

    /// `<config>/projects/*/<id>.jsonl` for `$CLAUDE_CONFIG_DIR` then `~/.claude`; nil when no transcript has that id.
    public static func transcriptPath(sessionID: String, env: [String: String]) -> String? {
        guard LaunchPlanner.isValidSessionID(sessionID) else { return nil }
        for projects in projectDirectories(env: env) {
            for entry in (try? FileManager.default.contentsOfDirectory(atPath: projects)) ?? [] {
                let path = projects + "/" + entry + "/" + sessionID + ".jsonl"
                if FileManager.default.fileExists(atPath: path) { return path }
            }
        }
        return nil
    }

    /// The existing `projects` folders of `$CLAUDE_CONFIG_DIR` and `~/.claude`, one per real folder (profiles may share one).
    public static func projectDirectories(env: [String: String]) -> [String] {
        var seen = Set<String>(), dirs: [String] = []
        for config in [env["CLAUDE_CONFIG_DIR"] ?? "", (env["HOME"] ?? NSHomeDirectory()) + "/.claude"] where !config.isEmpty {
            let projects = config + "/projects"
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: projects, isDirectory: &isDirectory), isDirectory.boolValue,
                  seen.insert(URL(fileURLWithPath: projects).resolvingSymlinksInPath().path).inserted else { continue }
            dirs.append(projects)
        }
        return dirs
    }

    /// One transcript for the editor's Recent… menu.
    public struct Recent: Equatable, Sendable {
        public var sessionID: String
        /// The launch folder; nil when the first lines have none.
        public var cwd: String?
        /// The transcript's summary line, when the first lines have one.
        public var title: String?
        public var modifiedAt: Date
    }

    /// The `limit` newest transcripts (by modification date) across `projectDirectories`. Reads only the first lines of each.
    public static func recent(limit: Int = 15, env: [String: String]) -> [Recent] {
        let fm = FileManager.default
        var files: [(id: String, path: String, at: Date)] = []
        for projects in projectDirectories(env: env) {
            for entry in (try? fm.contentsOfDirectory(atPath: projects)) ?? [] {
                let folder = projects + "/" + entry
                for name in (try? fm.contentsOfDirectory(atPath: folder)) ?? [] where name.hasSuffix(".jsonl") {
                    let id = String(name.dropLast(6)), path = folder + "/" + name
                    guard LaunchPlanner.isValidSessionID(id), let at = (try? fm.attributesOfItem(atPath: path))?[.modificationDate] as? Date
                    else { continue }
                    files.append((id, path, at))
                }
            }
        }
        return files.sorted { $0.at > $1.at }.prefix(limit).map { file in
            let head = head(file.path)
            return Recent(sessionID: file.id, cwd: head?.cwd, title: head?.title, modifiedAt: file.at)
        }
    }

    /// The first `cwd` and summary in the first `maxLines` lines (at most `maxBytes`); nil when the file can't be opened.
    static func head(_ path: String) -> (cwd: String?, title: String?)? {
        guard let handle = FileHandle(forReadingAtPath: path) else { return nil }
        let data = (try? handle.read(upToCount: maxBytes)) ?? Data()
        try? handle.close()
        var cwd: String?, title: String?
        for line in data.split(separator: UInt8(ascii: "\n")).prefix(maxLines) {
            guard let parsed = try? JSONDecoder().decode(Line.self, from: line) else { continue }
            if cwd == nil, let value = parsed.cwd, !value.isEmpty { cwd = value }
            if title == nil, parsed.type == "summary", let value = parsed.summary, !value.isEmpty { title = PromptTemplate.clean(value, max: 120) }
        }
        return (cwd, title)
    }

    private struct Line: Decodable { var cwd: String?; var type: String?; var summary: String? }
}
