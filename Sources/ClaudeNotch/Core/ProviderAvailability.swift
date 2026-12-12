import Foundation

/// Which providers this Mac can actually show numbers for.
///
/// Clicking the island's icon cycles providers, and a cycle that walks through tools the user has
/// never installed is just a dead end they have to click past. Detection here is deliberately
/// cheap and side-effect free: file existence only, so it never prompts for the Keychain, never
/// launches a CLI, and costs nothing to ask.
///
/// Results are cached briefly because the closed pill re-renders constantly and this must never
/// become a filesystem stat per frame.
@MainActor
enum ProviderAvailability {
    private static var cache: (providers: Set<UsageProviderID>, at: Date)?
    private static let ttl: TimeInterval = 30

    /// Providers that look usable right now, in menu order.
    static func available() -> [UsageProviderID] {
        let usable = usableSet()
        return UsageProviderID.allCases.filter { usable.contains($0) }
    }

    static func isAvailable(_ provider: UsageProviderID) -> Bool {
        usableSet().contains(provider)
    }

    /// Forget the cached answer, e.g. after the user installs a CLI while the app is running.
    static func invalidate() { cache = nil }

    private static func usableSet() -> Set<UsageProviderID> {
        if let cache, Date().timeIntervalSince(cache.at) < ttl { return cache.providers }
        let providers = Set(UsageProviderID.allCases.filter(detect))
        cache = (providers, Date())
        return providers
    }

    private static func detect(_ provider: UsageProviderID) -> Bool {
        switch provider {
        // Served by the home server; a failed read says so on the card instead of hiding it.
        case .labUltra, .labSecundaria, .labTemporal, .labCodex: true
        // Maxios Lab build: this Mac's own Claude and Codex are already among the server's accounts,
        // so they stay out of the icon-click cycle and rotation (and out of the Keychain, which
        // an ad-hoc signed build would prompt for again on every update). Both remain in the
        // Provider menu for a manual look.
        case .claude, .codex: false
        // Either half is enough: the CLI alone gives quota rings, and local stores alone still
        // fill the chart and tiles when `agy` is missing.
        // A bare ~/.gemini dir (e.g. left by the Gemini CLI) is not Antigravity: require
        // the executable or at least one conversation store, so the icon click can never
        // land on an empty placeholder the way Codex and DeepSeek never do.
        case .antigravity:
            AntigravityPaths.executable() != nil || !AntigravityPaths.conversationStores().isEmpty
        // A key in the environment or one saved from the menu; the saved one is known from a
        // flag, so this never reads the Keychain.
        case .deepseek: DeepSeekCredentials.isConfigured
        // Local gateway key or local history: file-existence only, never the Keychain.
        // The web-cookie path upgrades the numbers once offered; it needs no new secret.
        case .opencodeGo:
            OpencodeGoPaths.hasAuth || OpencodeGoPaths.databaseExists
        }
    }
}
