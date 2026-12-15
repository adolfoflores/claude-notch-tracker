import Foundation

enum ClaudePaths {
    static var projectsDir: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".claude/projects", isDirectory: true)
    }

    static func allLogFiles(in directory: URL = projectsDir) -> [URL] {
        let fm = FileManager.default
        guard let en = fm.enumerator(at: directory,
            includingPropertiesForKeys: nil) else { return [] }
        return en.compactMap { $0 as? URL }.filter { $0.pathExtension == "jsonl" }
    }

    /// Log files modified within the last `days` days (cheap stat, no parse).
    /// None recent means none to read: falling back to the whole history would parse gigabytes on
    /// a Mac where Claude Code simply hasn't run for a couple of days.
    static func recentLogFiles(within days: Int, in directory: URL = projectsDir) -> [URL] {
        let cutoff = Date().addingTimeInterval(-Double(days) * 86_400)
        return allLogFiles(in: directory).filter { url in
            let d = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?
                .contentModificationDate
            return (d ?? .distantPast) >= cutoff
        }
    }
}
