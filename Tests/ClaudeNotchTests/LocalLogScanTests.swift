import Testing
import Foundation
@testable import ClaudeNotch

@Suite struct LocalLogScanTests {
    /// A throwaway projects folder; the caller removes it.
    private func makeFolder() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("notch-logs-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func line(id: String, at date: Date, tokens: Int, cwd: String = "/Users/me/demo") -> String {
        let stamp = ISO8601DateFormatter().string(from: date)
        return #"{"type":"assistant","timestamp":"\#(stamp)","sessionId":"s1","requestId":"r-\#(id)","cwd":"\#(cwd)","message":{"id":"m-\#(id)","model":"claude-opus-4-8","usage":{"input_tokens":\#(tokens),"output_tokens":0}}}"# + "\n"
    }

    private func write(_ text: String, to url: URL, modified: Date) throws {
        try Data(text.utf8).write(to: url)
        try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: url.path)
    }

    /// Regression: with nothing recent this used to return the whole history, so a Mac where
    /// Claude Code hadn't run for two days parsed gigabytes of old logs.
    @Test func noRecentLogsMeansNothingToRead() throws {
        let dir = try makeFolder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let now = Date()
        try write("{}\n", to: dir.appendingPathComponent("old.jsonl"), modified: now.addingTimeInterval(-3 * 86_400))
        #expect(ClaudePaths.recentLogFiles(within: 2, in: dir).isEmpty)

        try write("{}\n", to: dir.appendingPathComponent("new.jsonl"), modified: now.addingTimeInterval(-3_600))
        #expect(ClaudePaths.recentLogFiles(within: 2, in: dir).map(\.lastPathComponent) == ["new.jsonl"])
    }

    /// Regression: every ten minutes the scan used to read every file again, changed or not.
    @Test func rescanReadsOnlyChangedFiles() async throws {
        let dir = try makeFolder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let now = Date()
        let a = dir.appendingPathComponent("a.jsonl"), b = dir.appendingPathComponent("b.jsonl")
        let first = line(id: "1", at: now.addingTimeInterval(-3_600), tokens: 100)
        try write(first + first, to: a, modified: now.addingTimeInterval(-600))      // duplicated row
        try write(line(id: "2", at: now.addingTimeInterval(-30 * 86_400), tokens: 1_000, cwd: "/x/old"),
                  to: b, modified: now.addingTimeInterval(-30 * 86_400))

        let scanner = LifetimeScanner(directory: dir)
        let initial = try #require(await scanner.scan(now: now))
        #expect(await scanner.filesRead == 2)
        #expect(initial.tokens == 1_100)
        #expect(initial.recentDays.values.reduce(0) { $0 + $1.tokens } == 100)
        #expect(initial.projects.map(\.name).sorted() == ["demo", "old"])

        let unchanged = await scanner.scan(now: now)
        #expect(unchanged == initial)
        #expect(await scanner.filesRead == 0)

        try write(first + line(id: "3", at: now.addingTimeInterval(-60), tokens: 7), to: a, modified: now)
        let grown = await scanner.scan(now: now)
        #expect(grown?.tokens == 1_107)
        #expect(await scanner.filesRead == 1)

        // Time alone ages events out of the day and week figures, without reading anything.
        let later = try #require(await scanner.scan(now: now.addingTimeInterval(9 * 86_400)))
        #expect(await scanner.filesRead == 0)
        #expect(later.recentDays.isEmpty && later.weekModelCost.isEmpty)
        #expect(later.tokens == 1_107)

        try FileManager.default.removeItem(at: b)
        let trimmed = await scanner.scan(now: now)
        #expect(trimmed?.tokens == 107)
    }

    @Test func cancelledScanReturnsNothing() async throws {
        let dir = try makeFolder()
        defer { try? FileManager.default.removeItem(at: dir) }
        try write(line(id: "1", at: Date(), tokens: 1), to: dir.appendingPathComponent("a.jsonl"), modified: Date())
        let scanner = LifetimeScanner(directory: dir)
        let task = Task {
            while !Task.isCancelled { await Task.yield() }
            return await scanner.scan()
        }
        task.cancel()
        let result = await task.value
        #expect(result == nil)
    }
}
