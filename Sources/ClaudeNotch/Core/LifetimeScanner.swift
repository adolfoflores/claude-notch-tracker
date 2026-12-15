import Foundation

/// Scans *every* Claude Code log (not just the recent window the live store holds) to total
/// lifetime tokens and cost. Runs off the main actor; one file at a time so memory stays bounded,
/// and only files that changed since the last scan are read again.
actor LifetimeScanner {
    struct DayTotal: Sendable, Equatable {
        var tokens: Int = 0
        var cost: Double = 0
    }

    struct Totals: Sendable, Equatable {
        var tokens: Int = 0
        var cost: Double = 0
        var fableTokens: Int = 0     // Fable is a separate model line, tracked on its own
        var fableCost: Double = 0
        var projects: [ProjectUsage] = []   // biggest-spending projects of all time, cost-desc
        /// Per-day totals for the last ~7 days, keyed by local "yyyy-MM-dd" — feeds the week chart.
        var recentDays: [String: DayTotal] = [:]
        /// Spend per Claude model over the last 7 days. Cost, not tokens: it tracks what draws down
        /// the plan limits, where raw tokens are mostly cheap cache reads.
        var weekModelCost: [String: Double] = [:]

        /// The week's top model by spend and its share of that spend (0…1); nil without any.
        var topWeekModel: (model: String, share: Double)? {
            let total = weekModelCost.values.reduce(0, +)
            guard total > 0, let top = weekModelCost.max(by: { $0.value < $1.value }) else { return nil }
            return (top.key, top.value / total)
        }
    }

    /// What one log file adds to the totals. Kept between scans so an unchanged file, which is
    /// nearly all of them, is never read again.
    private struct FileTotals {
        struct Recent {
            let timestamp: Date
            let model: String
            let tokens: Int
            let cost: Double
        }

        let modified: Date
        let size: Int
        var tokens = 0
        var cost: Double = 0
        var fableTokens = 0
        var fableCost: Double = 0
        var projects: [String: (tokens: Int, cost: Double, last: Date)] = [:]
        /// Events young enough for the day and week figures. Their cutoffs move with the clock, so
        /// they are applied again on every scan.
        var recent: [Recent] = []
    }

    private var cache: [URL: FileTotals] = [:]
    private let directory: URL
    /// Files actually read by the last scan, as opposed to answered from the cache.
    private(set) var filesRead = 0

    init(directory: URL = ClaudePaths.projectsDir) { self.directory = directory }

    /// nil when the surrounding task was cancelled; the files read so far stay cached, so the next
    /// scan picks up where this one left off.
    func scan(now: Date = Date()) -> Totals? {
        filesRead = 0
        let recentCutoff = now.addingTimeInterval(-8 * 86_400)
        let weekCutoff = now.addingTimeInterval(-7 * 86_400)

        let files = ClaudePaths.allLogFiles(in: directory)
        let present = Set(files)
        cache = cache.filter { present.contains($0.key) }
        for url in files {
            if Task.isCancelled { return nil }
            // Stat before reading: bytes appended meanwhile then show up as a change next time.
            guard let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]),
                  let modified = values.contentModificationDate, let size = values.fileSize
            else { continue }
            if let known = cache[url], known.modified == modified, known.size == size { continue }
            guard let events = try? LogParser.parse(fileURL: url) else { continue }
            filesRead += 1
            cache[url] = Self.totals(of: events, modified: modified, size: size,
                                     recentCutoff: recentCutoff)
        }

        var totals = Totals()
        var byProject: [String: (tokens: Int, cost: Double, last: Date)] = [:]
        let dayFormatter = DateFormatter()
        dayFormatter.calendar = Calendar(identifier: .gregorian)
        dayFormatter.locale = Locale(identifier: "en_US_POSIX")
        dayFormatter.dateFormat = "yyyy-MM-dd"
        for file in cache.values {
            totals.tokens += file.tokens
            totals.cost += file.cost
            totals.fableTokens += file.fableTokens
            totals.fableCost += file.fableCost
            for e in file.recent where e.timestamp > recentCutoff {
                let key = dayFormatter.string(from: e.timestamp)
                var day = totals.recentDays[key] ?? DayTotal()
                day.tokens += e.tokens
                day.cost += e.cost
                totals.recentDays[key] = day
                // Other backends and Claude Code's "<synthetic>" rows aren't Claude models.
                if e.timestamp > weekCutoff, e.model.hasPrefix("claude-") {
                    totals.weekModelCost[e.model, default: 0] += e.cost
                }
            }
            for (name, spent) in file.projects {
                var p = byProject[name] ?? (0, 0, .distantPast)
                p.tokens += spent.tokens
                p.cost += spent.cost
                p.last = max(p.last, spent.last)
                byProject[name] = p
            }
        }
        totals.projects = byProject
            .map { ProjectUsage(id: $0.key, name: $0.key, cost: $0.value.cost, tokens: $0.value.tokens, last: $0.value.last) }
            .sorted { $0.cost > $1.cost }
        return totals
    }

    private static func totals(of events: [UsageEvent], modified: Date, size: Int,
                               recentCutoff: Date) -> FileTotals {
        var file = FileTotals(modified: modified, size: size)
        var seen = Set<String>()                 // dedup streaming duplicates within a session
        for e in events where seen.insert(e.dedupeKey).inserted {
            let cost = PricingTable.cost(for: e)
            file.tokens += e.totalTokens
            file.cost += cost
            if e.model.contains("fable") {
                file.fableTokens += e.totalTokens
                file.fableCost += cost
            }
            if e.timestamp > recentCutoff {
                file.recent.append(.init(timestamp: e.timestamp, model: e.model,
                                         tokens: e.totalTokens, cost: cost))
            }
            let name = e.cwd.isEmpty ? "unknown" : (e.cwd as NSString).lastPathComponent
            var p = file.projects[name] ?? (0, 0, .distantPast)
            p.tokens += e.totalTokens
            p.cost += cost
            p.last = max(p.last, e.timestamp)
            file.projects[name] = p
        }
        return file
    }
}
