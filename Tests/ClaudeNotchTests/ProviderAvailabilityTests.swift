import Foundation
import Testing
@testable import ClaudeNotch

/// The detection itself reads the real filesystem, so these pin the parts that decide what the
/// user sees: that Claude is always offered, that detection is side-effect free, and that a
/// provider which isn't installed explains itself instead of erroring.
@MainActor
@Suite struct ProviderAvailabilityTests {
    @Test func claudeIsAlwaysOffered() {
        // Maxios Lab build: the server's accounts are always offered, so the island always has
        // something to show; this Mac's own Claude stays out of the cycle.
        #expect(ProviderAvailability.isAvailable(.labUltra))
        #expect(ProviderAvailability.available().first == .labUltra)
        #expect(!ProviderAvailability.isAvailable(.claude))
    }

    @Test func availabilityKeepsMenuOrder() {
        let available = ProviderAvailability.available()
        let expected = UsageProviderID.allCases.filter { available.contains($0) }
        #expect(available == expected)
    }

    @Test func detectionIsCheapAndRepeatable() {
        // Cached, so the constantly re-rendering pill can ask as often as it likes. Repeated calls
        // must agree, and must not launch anything.
        let first = ProviderAvailability.available()
        let second = ProviderAvailability.available()
        #expect(first == second)
        ProviderAvailability.invalidate()
        #expect(ProviderAvailability.available() == first)
    }

    @Test func everyProviderCanExplainItself() {
        // A provider with no install shows this instead of a raw "executable not found".
        for provider in UsageProviderID.allCases {
            #expect(!provider.setupHint.isEmpty)
            #expect(!provider.displayName.isEmpty)
        }
    }

    @Test func antigravityNeedsEitherTheCLIOrLocalHistory() {
        // Either half is useful on its own: the CLI gives quota rings, local stores give the
        // chart and tiles. A bare ~/.gemini dir is neither: detection must agree with what the
        // provider actually reads, so empty installs stay out of the icon cycle like
        // Codex and DeepSeek do.
        let expected = AntigravityPaths.executable() != nil
            || !AntigravityPaths.conversationStores().isEmpty
        #expect(ProviderAvailability.isAvailable(.antigravity) == expected)
    }

    @Test func undetectedProvidersStayOutOfTheCycle() {
        let available = ProviderAvailability.available()
        for provider in UsageProviderID.allCases where !ProviderAvailability.isAvailable(provider) {
            #expect(!available.contains(provider))
        }
    }

    @Test func codexDetectionMatchesTheTransportsOwnLookup() {
        // Detection and the app-server transport must agree on what "installed" means, or the
        // cycle would offer a provider that then fails to launch.
        #expect(ProviderAvailability.isAvailable(.codex) == (CodexPaths.executable() != nil))
    }
}
