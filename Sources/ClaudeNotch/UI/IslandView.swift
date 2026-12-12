import SwiftUI
import AppKit

/// Top-anchors the pill inside the fixed full-width window, horizontally centered on the notch.
struct IslandRootView: View {
    let model: AppModel

    var body: some View {
        VStack(spacing: 0) {
            IslandView(model: model, notchWidth: model.notchWidth, topInset: model.topInset)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}

/// The notch-fused black island. Closed: Clawd + session-% flanking the camera. Expanded: it
/// grows taller (never wider), dropping a tile grid below the notch. The NotchShape's radii
/// animate, so it morphs like the notch itself growing.
struct IslandView: View {
    let model: AppModel
    let notchWidth: CGFloat
    let topInset: CGFloat

    /// 5-Hour tile: false = show burn-rate ETA when available, true = always show reset.
    @State private var prefReset = false
    /// Expanded view is a two-page pager: 0 = limits, 1 = local detail. dragX tracks a live swipe.
    @State private var page = 0
    @State private var dragX: CGFloat = 0
    /// The sessions block flips between today's active sessions and all-time top projects on tap.
    @State private var showAllTime = false

    private var wing: CGFloat { model.wingWidth }
    private let iconSize: CGFloat = 18
    private let edgeInset: CGFloat = 12   // keeps content off the pill's flared edges
    private var dropHeight: CGFloat { model.expandedDropHeight }

    private var expanded: Bool { model.isExpanded }
    private var closedH: CGFloat { max(topInset, 30) }
    private var gap: CGFloat { notchWidth }
    private var closedWidth: CGFloat { wing + gap + wing + edgeInset * 2 }
    private var provider: ProviderUsageSnapshot { model.activeProviderSnapshot }
    private var used: Double { model.pillUsage ?? 0 }
    /// Loaded once each — these are read on every render of the closed row, and hitting the disk
    /// per frame during animations would be pure waste. MainActor because NSImage isn't Sendable.
    @MainActor private static let codexIcon: NSImage? = mark(named: "codex")
    @MainActor private static let antigravityIcon: NSImage? = mark(named: "antigravity")
    @MainActor private static let deepseekIcon: NSImage? = mark(named: "deepseek")
    @MainActor private static let opencodegoIcon: NSImage? = mark(named: "opencodego")

    /// Resolves a bundled provider mark, preferring the packaged .app layout over SwiftPM's.
    private static func mark(named name: String) -> NSImage? {
        if let resourcesURL = Bundle.main.resourceURL,
           let packagedBundle = Bundle(
               url: resourcesURL.appendingPathComponent("ClaudeNotch_ClaudeNotch.bundle")
           ),
           let url = packagedBundle.url(forResource: name, withExtension: "png"),
           let image = NSImage(contentsOf: url) {
            return image
        }

        guard let url = Bundle.module.url(forResource: name, withExtension: "png") else {
            return nil
        }
        return NSImage(contentsOf: url)
    }

    @MainActor private static func mark(for provider: UsageProviderID) -> NSImage? {
        switch provider {
        case .claude: nil               // Claude draws an animated avatar instead of a mark.
        case .codex, .labCodex: codexIcon
        case .labUltra, .labSecundaria, .labTemporal: nil   // SF Symbol, one per account
        case .antigravity: antigravityIcon
        case .deepseek: deepseekIcon
        case .opencodeGo: opencodegoIcon
        }
    }

    var body: some View {
        let shape = NotchShape(topRadius: 8,
                               bottomRadius: expanded ? 22 : max(10, closedH * 0.40))
        ZStack(alignment: .top) {
            shape.fill(Color.black)
            VStack(spacing: 0) {
                notchRow.frame(width: closedWidth, height: closedH)
                dropDown
                    .frame(width: closedWidth, height: dropHeight, alignment: .top)
                    .opacity(expanded ? 1 : 0)
            }
        }
        .frame(width: closedWidth,
               height: expanded ? closedH + dropHeight : closedH,
               alignment: .top)
        .clipShape(shape)
        .contentShape(shape)
        .contextMenu { menu }
        .onChange(of: model.selectedProvider) { _, _ in
            showAllTime = false
            page = 0
        }
        .animation(.spring(response: 0.6, dampingFraction: 1.0), value: expanded)
        .animation(.easeInOut(duration: 0.3), value: used)
        .animation(.easeInOut(duration: 0.35), value: model.selectedProvider)
    }

    // Right-click menu (replaces the menu-bar item).
    @ViewBuilder private var menu: some View {
        Menu("Provider") {
            ForEach(UsageProviderID.allCases) { provider in
                Button {
                    model.selectProvider(provider)
                } label: {
                    // Undetected providers stay listed and selectable: hiding them would make the
                    // feature invisible to anyone who installs the tool later.
                    let name = ProviderAvailability.isAvailable(provider)
                        || provider == .claude || provider == .codex
                        ? provider.displayName
                        : "\(provider.displayName) (not detected)"
                    if model.selectedProvider == provider {
                        Label(name, systemImage: "checkmark")
                    } else {
                        Text(name)
                    }
                }
            }
        }
        // Every style here is a Claude mark, and Codex draws its own logo, so the picker would
        // have no effect on what's on screen.
        if model.selectedProvider == .claude {
            Menu("Icon") {
                ForEach(AvatarStyle.allCases) { style in
                    Button {
                        model.setAvatar(style)
                    } label: {
                        if model.avatarStyle == style {
                            Label(style.label, systemImage: "checkmark")
                        } else {
                            Text(style.label)
                        }
                    }
                }
            }
        }
        Menu("Rotate providers") {
            ForEach(AppModel.rotationChoices, id: \.self) { seconds in
                let title = seconds == 0 ? "Off" : (seconds < 60 ? "Every \(seconds) s" : "Every \(seconds / 60) min")
                Button((model.rotationInterval == seconds ? "✓ " : "") + title) {
                    model.setRotationInterval(seconds)
                }
            }
        }
        Button(DeepSeekCredentials.isConfigured ? "DeepSeek API Key… ✓" : "DeepSeek API Key…") {
            DeepSeekKeyPrompt.run { model.deepSeekCredentialsChanged() }
        }
        Button("Refresh now") { model.refreshNow() }
        Button(model.isPaused ? "Resume tracking" : "Pause tracking") { model.togglePause() }
        Button((model.animateIcon ? "✓ " : "") + "Animate icon") { model.toggleAnimateIcon() }
        Button((model.hideInFullscreen ? "✓ " : "") + "Hide in full screen") { model.toggleHideInFullscreen() }
        Button((model.cacheCountdownInPill ? "✓ " : "") + "Cache countdown in pill") {
            model.toggleCacheCountdownInPill()
        }
        Button((LoginItem.isEnabled ? "✓ " : "") + "Launch at Login") { LoginItem.toggle() }
        Divider()
        Button("GitHub Repository…") { NSWorkspace.shared.open(AppInfo.repository) }
        Divider()
        Button("Claude Notch v\(AppInfo.version) — \(AppInfo.tagline)") {}.disabled(true)
        Divider()
        Button("Quit") { NSApp.terminate(nil) }
    }

    // MARK: closed row

    @ViewBuilder private var notchRow: some View {
        if model.labMode { labRow } else { classicRow }
    }

    private var classicRow: some View {
        HStack(spacing: 0) {
            providerIcon
                .id(model.selectedProvider)          // cross-fades on a provider switch
                .transition(.opacity)
                .frame(width: iconSize, height: iconSize)
                .modifier(WhaleSpoutTrigger(
                    observedAt: model.selectedProvider == .deepseek ? provider.spendObservedAt : nil,
                    active: model.animateIcon && !model.isPaused,
                    iconSize: iconSize))
                .frame(width: wing, height: closedH)
                .contentShape(Rectangle())
                // Tap cycles the providers this Mac has. With only one it cycles Clawd's look
                // instead, which is what the click did before there was more than one provider.
                .onTapGesture { model.cycleProvider() }
                .help((model.iconClickSwitchesProvider
                       ? "Click to switch provider"
                       : "Click to change the icon")
                      + (model.selectedProvider == .deepseek ? " · spouts when your balance drops" : ""))
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(model.iconClickSwitchesProvider ? "Switch provider" : "Change icon")
                .accessibilityValue(model.selectedProvider.displayName)
                .accessibilityHint(model.iconClickSwitchesProvider
                                   ? "Cycles the providers installed on this Mac"
                                   : "Cycles Clawd, mono and Spark")
                .accessibilityAddTraits(.isButton)
                .accessibilityInputLabels(["Switch provider", model.selectedProvider.displayName])

            Color.clear.frame(width: gap, height: closedH)

            Group {
                if let pill = provider.pill {
                    // No fraction to ring (DeepSeek): the value, and a dot in the ring's place.
                    HStack(spacing: 5) {
                        Text(pill.text)
                            .font(.system(size: 12, weight: .semibold)).monospacedDigit()
                            .foregroundStyle(pill.tint == .critical ? color(.critical) : .white)
                            .lineLimit(1).minimumScaleFactor(0.7)
                        Circle().fill(color(pill.tint)).frame(width: 7, height: 7)
                    }
                } else {
                    TimelineView(.periodic(from: .now, by: 15)) { timeline in
                        HStack(spacing: 5) {
                            if model.cacheCountdownInPill,
                               let cache = provider.sessions.first?.cache,
                               cache.isExpiringSoon(at: timeline.date) {
                                // The usage % gives way so the expiry is seen before it happens.
                                HStack(spacing: 2) {
                                    Image(systemName: "timer").font(.system(size: 9, weight: .semibold))
                                    Text(Fmt.cacheLeft(cache.expiresAt.timeIntervalSince(timeline.date)))
                                        .font(.system(size: 12, weight: .semibold)).monospacedDigit()
                                        .lineLimit(1).fixedSize()
                                }
                                .foregroundStyle(color(.warn))
                                .help(cacheHelp(cache, at: timeline.date))
                            } else {
                                Text(model.pillUsage.map(Fmt.pct) ?? "—")
                                    .font(.system(size: 12, weight: .semibold)).monospacedDigit()
                                    .foregroundStyle(.white)
                            }
                            Ring(fraction: used, state: ringState(for: used), lineWidth: 3)
                                .frame(width: 14, height: 14)
                        }
                    }
                }
            }
            .id(model.selectedProvider)
            .transition(.opacity)
            .frame(width: wing, height: closedH)
            .opacity(model.isStale ? 0.5 : 1)          // dim when data isn't fresh
            .contentShape(Rectangle())
            .onTapGesture { model.isExpanded.toggle() }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(model.selectedProvider.displayName) usage")
            .accessibilityValue(provider.pill?.text ?? model.pillUsage.map(Fmt.pct) ?? "unknown")
            .accessibilityHint(model.isExpanded ? "Collapses the usage card" : "Expands the usage card")
            .accessibilityAddTraits(.isButton)
        }
        .padding(.horizontal, edgeInset)
    }

    @ViewBuilder private var providerIcon: some View {
        if model.selectedProvider == .claude {
            AvatarView(style: model.avatarStyle,
                       active: model.animateIcon && !model.isPaused && !model.isAtLimit,
                       urgency: model.iconUrgency)
        } else if let icon = Self.mark(for: model.selectedProvider) {
            ProviderMarkView(
                image: icon,
                active: model.animateIcon && !model.isPaused && !model.isAtLimit,
                urgency: model.iconUrgency
            )
            .opacity(model.isPaused ? 0.45 : 0.9)
        } else if let symbol = NSImage(
            systemSymbolName: model.selectedProvider.systemImage,
            accessibilityDescription: model.selectedProvider.displayName
        ) {
            Image(nsImage: symbol)
                .resizable()
                .scaledToFit()
                .foregroundStyle(.white.opacity(model.isPaused ? 0.45 : 0.9))
        } else {
            Text("C")
                .font(.system(size: 13, weight: .bold, design: .rounded))
                .foregroundStyle(.white.opacity(model.isPaused ? 0.45 : 0.9))
        }
    }

    // MARK: drop-down — two swipeable pages below the notch

    private var contentWidth: CGFloat { closedWidth - edgeInset * 2 }
    private var pagerHeight: CGFloat { dropHeight - 29 }   // leaves room for the dots + padding

    @ViewBuilder private var dropDown: some View {
        if model.labMode { labDropDown } else { classicDropDown }
    }

    private var classicDropDown: some View {
        VStack(spacing: 6) {
            ZStack(alignment: .topLeading) {
                HStack(spacing: 0) {
                    pageLimits.frame(width: contentWidth, height: pagerHeight, alignment: .top)
                    pageLocal.frame(width: contentWidth, height: pagerHeight, alignment: .top)
                }
                .offset(x: -CGFloat(page) * contentWidth + dragX)
                .animation(.spring(response: 0.4, dampingFraction: 0.85), value: page)
            }
            .frame(width: contentWidth, height: pagerHeight, alignment: .topLeading)
            .clipped()
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 12)
                    .onChanged { dragX = $0.translation.width }
                    .onEnded { endSwipe($0.translation.width) }
            )
            .background(TrackpadSwipeReader(onChange: { dragX = $0 }, onEnd: endSwipe))
            pageDots
        }
        .padding(.horizontal, edgeInset).padding(.top, 6).padding(.bottom, 9)
    }

    /// Settles a click-drag or trackpad swipe: past 40pt flips the page, otherwise snaps back.
    private func endSwipe(_ translation: CGFloat) {
        if translation < -40 { page = min(1, page + 1) }
        else if translation > 40 { page = max(0, page - 1) }
        dragX = 0
    }

    private var pageDots: some View {
        HStack(spacing: 5) {
            ForEach(0..<2, id: \.self) { i in
                Circle().fill(.white.opacity(i == page ? 0.85 : 0.25))
                    .frame(width: 5, height: 5)
                    .onTapGesture { page = i }
                    .accessibilityLabel(i == 0 ? "Limits page" : "Detail page")
                    .accessibilityAddTraits(i == page ? [.isButton, .isSelected] : .isButton)
            }
        }
        .frame(height: 8)
    }

    // Page 1 — provider-defined account limits and summary metrics.
    /// Nothing to render at all: a provider that isn't set up yet, or one whose first fetch
    /// hasn't landed. Centred and calm, because this is a setup state rather than a failure.
    /// The bottom warning line is for problems with data we *do* have (stale, spend capped).
    private var providerPlaceholder: some View {
        VStack(spacing: 5) {
            Spacer(minLength: 0)
            Text(provider.provider.displayName)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white.opacity(0.8))
            Text(provider.statusMessage ?? "Waiting for the first reading")
                .font(.system(size: 11))
                .foregroundStyle(.white.opacity(0.45))
                .multilineTextAlignment(.center)
                .lineLimit(2).minimumScaleFactor(0.85)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, 14)
    }

    /// True when the page would otherwise be an empty grid with a lone warning line at the floor.
    private var providerHasNothingToShow: Bool {
        let s = provider
        return s.limits.isEmpty && s.stats.isEmpty && s.dailySeries.isEmpty && s.sessions.isEmpty
    }

    private var pageLimits: some View {
        let snapshot = provider
        // With a daily feed, the page is limits + the week chart as centerpiece; the plain
        // six-tile grid remains for providers/accounts without one (API-key Codex) and for
        // providers that keep the chart on the detail page (Claude, whose limit tiles fill this
        // one). More than two limit windows also falls back — the windows outrank the chart.
        let chartLayout = chartOnLimitsPage
        let gridSlots = chartLayout ? 2 : 6
        let remainingSlots = max(0, gridSlots - snapshot.limits.count)
        return VStack(spacing: 8) {
            if providerHasNothingToShow {
                providerPlaceholder
            } else {
                LazyVGrid(columns: [.init(.flexible(), spacing: 8), .init(.flexible(), spacing: 8)], spacing: 8) {
                    ForEach(Array(snapshot.limits.prefix(gridSlots))) { metric in
                        providerLimitTile(metric)
                    }
                    ForEach(Array(snapshot.stats.prefix(remainingSlots))) { metric in
                        tile(metric.label, metric.value, height: .compact, sub: metric.subtitle,
                             tint: metric.tint)
                    }
                }
                .opacity(model.isStale ? 0.55 : 1)         // dim live limits when not fresh
                if chartLayout {
                    WeekActivityChart(series: snapshot.dailySeries, title: snapshot.chartTitle,
                                      currency: snapshot.currency)
                        .opacity(model.isStale ? 0.55 : 1)
                }
                if let message = snapshot.statusMessage {
                    Spacer(minLength: 0)
                    Text(message).font(.system(size: 10))
                        .foregroundStyle(Color(red: 0.96, green: 0.70, blue: 0.20))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .lineLimit(1).truncationMode(.tail)
                } else if model.isStale {                   // only surface a problem, never chrome
                    Spacer(minLength: 0)
                    Text("reconnecting…").font(.system(size: 10))
                        .foregroundStyle(Color(red: 0.96, green: 0.70, blue: 0.20))
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    /// True when the limits page hosts the week chart (Codex-style); the detail page then keeps
    /// its stat tiles. When false and a series exists (Claude), the chart lives on the detail page.
    private var chartOnLimitsPage: Bool {
        let s = provider
        return !s.dailySeries.isEmpty && !s.chartOnDetailPage && s.limits.count <= 2
    }

    // Page 2 — provider detail: the week chart (when page 1 is full of limit tiles) or the
    // today/all-time totals, above recent sessions/tasks.
    private var pageLocal: some View {
        let snapshot = provider
        let chartHere = !snapshot.dailySeries.isEmpty && !chartOnLimitsPage
        // A bare "today: —" tile is dead weight. When the provider has no today figure but does
        // have a daily feed, show the week total instead — always a real number.
        let showWeek = snapshot.todayCost == nil && snapshot.todayTokens == nil
            && snapshot.weekTokens != nil
        // "peak 501.5M" beats the word "tokens" under the all-time figure, when known.
        let peakDetail = snapshot.stats.first(where: { $0.id == "peak-day" })
            .map { "peak \($0.value)" }
        return VStack(spacing: 8) {
            if providerHasNothingToShow {
                providerPlaceholder
            } else if chartHere {
                WeekActivityChart(series: snapshot.dailySeries, title: snapshot.chartTitle,
                                  currency: snapshot.currency)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                HStack(spacing: 8) {
                    if showWeek {
                        statTile("this week · account", cost: nil, tokens: snapshot.weekTokens)
                    } else {
                        statTile("today", cost: snapshot.todayCost, tokens: snapshot.todayTokens)
                    }
                    statTile("all-time", cost: snapshot.lifetimeCost, tokens: snapshot.lifetimeTokens,
                             detail: peakDetail)
                }
            }
            sessionsBlock
            Spacer(minLength: 0)
        }
    }

    private func statTile(_ label: String, cost: Double?, tokens: Int?,
                          detail: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.system(size: 10)).foregroundStyle(.white.opacity(0.5))
                .lineLimit(1).minimumScaleFactor(0.8)
            Text(summaryPrimary(cost: cost, tokens: tokens))
                .font(.system(size: 15, weight: .semibold)).monospacedDigit()
                .foregroundStyle(.white).lineLimit(1).minimumScaleFactor(0.6)
            Text(detail ?? summarySecondary(cost: cost, tokens: tokens))
                .font(.system(size: 9.5)).monospacedDigit()
                .foregroundStyle(.white.opacity(0.45)).lineLimit(1).minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity, minHeight: 54, alignment: .topLeading)
        .padding(.horizontal, 8).padding(.vertical, 8)
        .background(Color.white.opacity(0.06)).clipShape(RoundedRectangle(cornerRadius: 10))
    }

    private func summaryPrimary(cost: Double?, tokens: Int?) -> String {
        if let cost { return Fmt.money(cost, currency: provider.currency) }
        if let tokens { return Fmt.tokens(tokens) }
        return "—"
    }

    private func summarySecondary(cost: Double?, tokens: Int?) -> String {
        if cost != nil, let tokens { return Fmt.tokens(tokens) }
        if tokens != nil { return "tokens" }
        return " "
    }

    // Tap to flip between the provider's primary and alternate session lists when both exist.
    private var sessionsBlock: some View {
        let snapshot = provider
        let hasAlternate = snapshot.alternateSessionsTitle != nil
        let showingAlternate = showAllTime && hasAlternate
        let title = showingAlternate ? snapshot.alternateSessionsTitle! : snapshot.sessionsTitle
        let sessions = showingAlternate ? snapshot.alternateSessions : snapshot.sessions
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text(title)
                    .font(.system(size: 10)).foregroundStyle(.white.opacity(0.5))
                Spacer()
                if hasAlternate {
                    HStack(spacing: 3) {
                        Image(systemName: "arrow.left.arrow.right").font(.system(size: 8, weight: .semibold))
                        Text(showingAlternate ? snapshot.sessionsTitle : snapshot.alternateSessionsTitle!)
                            .font(.system(size: 9, weight: .medium)).lineLimit(1)
                    }
                    .foregroundStyle(.white.opacity(0.5))
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(Color.white.opacity(0.09))
                    .clipShape(Capsule())
                }
            }
            if sessions.isEmpty {
                sessionRow("No recent activity", cost: nil, tokens: nil, last: nil,
                           cache: nil, muted: true)
            } else {
                ForEach(Array(sessions.prefix(3))) { session in
                    sessionRow(session.name, cost: session.cost, tokens: session.tokens,
                               last: session.last, cache: session.cache, muted: false)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12).padding(.vertical, 10)
        .background(Color.white.opacity(0.06)).clipShape(RoundedRectangle(cornerRadius: 10))
        .contentShape(Rectangle())
        .onTapGesture { if hasAlternate { showAllTime.toggle() } }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(title)
        .accessibilityHint(hasAlternate
            ? "Switches to \(showingAlternate ? snapshot.sessionsTitle : (snapshot.alternateSessionsTitle ?? ""))"
            : "")
        .accessibilityAddTraits(hasAlternate ? .isButton : [])
        .help(hasAlternate ? "Click to switch session views" : "Recent provider activity")
    }

    private func cacheHelp(_ cache: PromptCacheStatus, at now: Date) -> String {
        let cost = Fmt.usd(cache.rebuildCost)
        return cache.isExpired(at: now)
            ? "Prompt cache likely expired: the next turn costs about \(cost) more to rebuild it"
            : "Prompt cache expires in about \(Fmt.cacheLeft(cache.expiresAt.timeIntervalSince(now))). "
                + "After that, the next turn costs about \(cost) more"
    }

    /// Ticks on its own because a countdown changes while the snapshot, and so the row, does not.
    private func cacheCountdown(_ cache: PromptCacheStatus) -> some View {
        TimelineView(.periodic(from: .now, by: 15)) { timeline in
            let now = timeline.date
            let expired = cache.isExpired(at: now)
            Text(expired ? "cold" : Fmt.cacheLeft(cache.expiresAt.timeIntervalSince(now)))
                .font(.system(size: 11, weight: .medium)).monospacedDigit().lineLimit(1)
                .foregroundStyle(cache.isExpiringSoon(at: now)
                                 ? color(.warn) : .white.opacity(expired ? 0.35 : 0.6))
                .help(cacheHelp(cache, at: now))
                .accessibilityLabel(cacheHelp(cache, at: now))
        }
        .fixedSize()
    }

    private func sessionRow(_ project: String, cost: Double?, tokens: Int?, last: Date?,
                            cache: PromptCacheStatus?, muted: Bool) -> some View {
        HStack(spacing: 6) {
            Text(project).font(.system(size: 12, weight: .medium))
                .foregroundStyle(.white.opacity(muted ? 0.5 : 0.85)).lineLimit(1).truncationMode(.tail)
            Spacer(minLength: 8)
            if let cache { cacheCountdown(cache) }
            if let cost, let tokens {
                (Text(Fmt.money(cost, currency: provider.currency)).foregroundStyle(.white)
                    + Text("  ·  \(Fmt.tokens(tokens))").foregroundStyle(.white.opacity(0.45)))
                    .font(.system(size: 12, weight: .semibold)).monospacedDigit()
                    .lineLimit(1).minimumScaleFactor(0.7)
            } else if let tokens {
                Text(Fmt.tokens(tokens)).foregroundStyle(.white)
                    .font(.system(size: 12, weight: .semibold)).monospacedDigit()
            } else if let cost {
                Text(Fmt.money(cost, currency: provider.currency)).foregroundStyle(.white)
                    .font(.system(size: 12, weight: .semibold)).monospacedDigit()
            } else if let last {
                Text(Fmt.ago(last)).font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.white.opacity(0.45)).monospacedDigit()
            } else {
                Text("—").font(.system(size: 12, weight: .medium)).foregroundStyle(.white.opacity(0.4))
            }
        }
        .frame(minHeight: 20)
    }

    @ViewBuilder private func providerLimitTile(_ metric: UsageLimitMetric) -> some View {
        let isClaudeSession = metric.id == "claude-session"
        limitTile(metric.label, metric.usedFraction, resets: metric.resetsAt,
                  eta: isClaudeSession && !prefReset ? model.etaToLimit : nil)
            .contentShape(Rectangle())
            .onTapGesture {
                if isClaudeSession, model.etaToLimit != nil { prefReset.toggle() }
            }
    }

    // A limit tile: label, big colour-coded %, and a "resets in …" subline.
    private func limitTile(_ label: String, _ value: Double?, resets: Date?,
                           eta: TimeInterval? = nil) -> some View {
        tileBox {
            Text(label).font(.system(size: 10)).foregroundStyle(.white.opacity(0.5))
            Text(value.map(Fmt.pct) ?? "—")
                .font(.system(size: 15, weight: .semibold)).monospacedDigit()
                .foregroundStyle(barColor(value ?? 0))
            if let eta {
                Text("~\(Fmt.dur(eta)) to limit")
                    .font(.system(size: 9.5, weight: .medium)).lineLimit(1)
                    .foregroundStyle(Color(red: 0.96, green: 0.70, blue: 0.20))
            } else {
                Text(resets.map { "resets in \(Fmt.until($0))" } ?? "resets —")
                    .font(.system(size: 9.5)).foregroundStyle(.white.opacity(0.45)).lineLimit(1)
            }
        }
    }

    enum TileHeight { case compact, tall
        var minHeight: CGFloat { self == .compact ? 54 : 54 }   // page-1 tiles are uniform, compact
        var valueSize: CGFloat { self == .compact ? 15 : 17 }
    }

    // A plain value tile, with an optional muted subline (e.g. a projection).
    private func tile(_ label: String, _ value: String, height: TileHeight, sub: String? = nil,
                      tint: UsageTint? = nil) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(label).font(.system(size: 10)).foregroundStyle(.white.opacity(0.5))
            Text(value).font(.system(size: height.valueSize, weight: .medium)).monospacedDigit()
                .foregroundStyle(tint.map(color) ?? .white).lineLimit(1).minimumScaleFactor(0.7)
            if let sub {
                Text(sub).font(.system(size: 9.5)).monospacedDigit()
                    .foregroundStyle(.white.opacity(0.4)).lineLimit(1).minimumScaleFactor(0.7)
            }
        }
        .frame(maxWidth: .infinity, minHeight: height.minHeight, alignment: .topLeading)
        .padding(.horizontal, 10).padding(.vertical, 5)
        .background(Color.white.opacity(0.06))
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }

    private func tileBox<C: View>(@ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 1, content: content)
            .frame(maxWidth: .infinity, minHeight: 54, alignment: .topLeading)
            .padding(.horizontal, 10).padding(.vertical, 5)
            .background(Color.white.opacity(0.06))
            .clipShape(RoundedRectangle(cornerRadius: 10))
    }

    private func barColor(_ used: Double) -> Color {
        switch ringState(for: used) {
        case .ok: return .white
        case .warn: return Color(red: 0.96, green: 0.70, blue: 0.20)
        case .critical: return Color(red: 0.92, green: 0.34, blue: 0.34)
        }
    }

    // MARK: Maxios Lab — four accounts at a glance, one card at a time

    /// Closed: Ultra and Secundaria left of the camera, Temporal and Codex right of it.
    private var labRow: some View {
        HStack(spacing: 0) {
            HStack(spacing: 4) { labChip(.labUltra); labChip(.labSecundaria) }
                .frame(width: wing, height: closedH)
            Color.clear.frame(width: gap, height: closedH)
            HStack(spacing: 4) { labChip(.labTemporal); labChip(.labCodex) }
                .frame(width: wing, height: closedH)
        }
        .padding(.horizontal, edgeInset)
    }

    /// The pill's number for an account: its tightest limit, the one that would stop it first.
    private func labHeadline(_ s: ProviderUsageSnapshot) -> Double? {
        s.limits.compactMap(\.usedFraction).max()
    }

    /// Outer ring: the short window (5 hours), or for an account without one (Ultra) its other
    /// weekly cap (Fable). Inner ring: the account-wide week.
    private func labRings(_ s: ProviderUsageSnapshot) -> (outer: UsageLimitMetric?, inner: UsageLimitMetric?) {
        let isWeekAll: (UsageLimitMetric) -> Bool = {
            $0.id.hasPrefix("weekly_all") || $0.id == "secondary_window"
        }
        let short = s.limits.first { $0.id.hasPrefix("session") || $0.id == "primary_window" }
        return (short ?? s.limits.first { !isWeekAll($0) }, s.limits.first(where: isWeekAll))
    }

    /// From 85 % a limit is close enough that when it frees up matters more than the percent.
    private func labUrgent(_ s: ProviderUsageSnapshot) -> UsageLimitMetric? {
        s.limits.filter { ($0.usedFraction ?? 0) >= 0.85 && $0.resetsAt != nil }
            .max { ($0.usedFraction ?? 0) < ($1.usedFraction ?? 0) }
    }

    /// "2h10" / "45m" / "3d" — short enough for a chip.
    private func labCountdown(_ date: Date, now: Date) -> String {
        let s = max(0, Int(date.timeIntervalSince(now)))
        let d = s / 86_400, h = (s % 86_400) / 3600, m = (s % 3600) / 60
        if d > 0 { return "\(d)d\(h > 0 ? "\(h)h" : "")" }
        if h > 0 { return "\(h)h\(String(format: "%02d", m))" }
        return "\(m)m"
    }

    /// Hover text: every limit with its percent and when it resets.
    private func labTooltip(_ p: UsageProviderID, _ s: ProviderUsageSnapshot) -> String {
        var lines = [p.labShortName + (s.planName.map { " · \($0)" } ?? "")]
        for m in s.limits {
            let pct = m.usedFraction.map(Fmt.pct) ?? "—"
            lines.append("\(m.label): \(pct)" + (m.resetsAt.map { " · reinicia en \(Fmt.until($0))" } ?? ""))
        }
        if let message = s.statusMessage { lines.append(message) }
        return lines.joined(separator: "\n")
    }

    private func labChip(_ p: UsageProviderID) -> some View {
        let s = model.labSnapshot(p)
        let used = labHeadline(s)
        let rings = labRings(s)
        let open = expanded && model.selectedProvider == p
        return TimelineView(.periodic(from: .now, by: 30)) { timeline in
            HStack(spacing: 4) {
                ZStack {
                    LabDualRing(outer: rings.outer?.usedFraction, inner: rings.inner?.usedFraction,
                                color: labColor)
                    labIcon(p, size: 6)
                }
                .frame(width: 17, height: 17)
                if let urgent = labUrgent(s), let reset = urgent.resetsAt {
                    HStack(spacing: 1) {
                        Image(systemName: "timer").font(.system(size: 8, weight: .bold))
                        Text(labCountdown(reset, now: timeline.date))
                            .font(.system(size: 11, weight: .semibold)).monospacedDigit()
                    }
                    .foregroundStyle(color(.critical)).lineLimit(1).fixedSize()
                } else {
                    Text(used.map(Fmt.pct) ?? "—")
                        .font(.system(size: 11, weight: .semibold)).monospacedDigit()
                        .foregroundStyle(used.map(labColor) ?? .white.opacity(0.4))
                        .lineLimit(1).fixedSize()
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(RoundedRectangle(cornerRadius: 7)
            .fill(Color.white.opacity(open ? 0.16 : 0))
            .padding(.vertical, 4))
        .opacity(s.limits.isEmpty || model.isPaused ? 0.5 : 1)
        .contentShape(Rectangle())
        .onTapGesture { model.openLab(p) }
        .help(labTooltip(p, s))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(p.labShortName)
        .accessibilityValue(labTooltip(p, s))
        .accessibilityAddTraits(.isButton)
    }

    /// Green until 60 %, amber to 85 %, red past it: a chip has no ring, so the colour carries it.
    private func labColor(_ used: Double) -> Color {
        used >= 0.85 ? color(.critical) : used >= 0.6 ? color(.warn) : color(.ok)
    }

    @ViewBuilder private func labIcon(_ p: UsageProviderID, size: CGFloat) -> some View {
        if p == .labCodex, let icon = Self.codexIcon {
            Image(nsImage: icon).resizable().scaledToFit()
                .frame(width: size + 1, height: size + 1).opacity(0.85)
        } else {
            Image(systemName: p.systemImage)
                .font(.system(size: size, weight: .semibold))
                .foregroundStyle(.white.opacity(0.75))
        }
    }

    /// Open: a tab per account on top, the selected account's card below. Swipe or tap a tab
    /// to go through them one by one.
    private var labDropDown: some View {
        VStack(spacing: 8) {
            HStack(spacing: 4) {
                ForEach(UsageProviderID.maxiosLab) { p in labTab(p) }
            }
            .frame(height: 22)
            labCard
                .id(model.selectedProvider)
                .transition(.opacity)
                .frame(width: contentWidth, height: dropHeight - 47, alignment: .top)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 12).onEnded { labSwipe($0.translation.width) })
                .background(TrackpadSwipeReader(onChange: { _ in }, onEnd: labSwipe))
        }
        .padding(.horizontal, edgeInset).padding(.top, 6).padding(.bottom, 9)
        .animation(.easeInOut(duration: 0.2), value: model.selectedProvider)
    }

    private func labSwipe(_ translation: CGFloat) {
        if translation < -40 { model.stepLab(1) } else if translation > 40 { model.stepLab(-1) }
    }

    private func labTab(_ p: UsageProviderID) -> some View {
        let selected = model.selectedProvider == p
        let used = labHeadline(model.labSnapshot(p))
        return HStack(spacing: 4) {
            labIcon(p, size: 9)
            Text(p.labShortName).font(.system(size: 10.5, weight: selected ? .semibold : .regular))
                .lineLimit(1).minimumScaleFactor(0.8)
            if let used {
                Circle().fill(labColor(used)).frame(width: 5, height: 5)
            }
        }
        .foregroundStyle(.white.opacity(selected ? 0.95 : 0.5))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Capsule().fill(Color.white.opacity(selected ? 0.14 : 0.04)))
        .contentShape(Capsule())
        .onTapGesture { model.selectProvider(p) }
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }

    private var labCard: some View {
        let s = provider
        return VStack(spacing: 8) {
            if s.limits.isEmpty {
                Spacer(minLength: 0)
                Text(s.provider.labShortName)
                    .font(.system(size: 13, weight: .semibold)).foregroundStyle(.white.opacity(0.8))
                Text(s.statusMessage ?? "Esperando la primera lectura")
                    .font(.system(size: 11)).foregroundStyle(.white.opacity(0.45))
                    .multilineTextAlignment(.center).lineLimit(2)
                Spacer(minLength: 0)
            } else {
                LazyVGrid(columns: [.init(.flexible(), spacing: 8), .init(.flexible(), spacing: 8)],
                          spacing: 8) {
                    ForEach(Array(s.limits.prefix(4))) { m in
                        labLimitTile(m)
                    }
                    ForEach(Array(s.stats.prefix(max(0, 4 - s.limits.count)))) { m in
                        tile(m.label, m.value, height: .compact, sub: m.subtitle, tint: m.tint)
                    }
                }
                .opacity(model.isStale ? 0.55 : 1)
                Spacer(minLength: 0)
                HStack(spacing: 6) {
                    Text([s.planName, s.readAt.map { "leído hace \(Fmt.ago($0))" }]
                        .compactMap { $0 }.joined(separator: " · "))
                        .foregroundStyle(.white.opacity(0.4))
                    Spacer(minLength: 4)
                    if let message = model.isStale ? "Sin conexión con Maxios Lab" : s.statusMessage {
                        Text(message).foregroundStyle(color(.warn))
                            .lineLimit(1).truncationMode(.tail)
                    }
                }
                .font(.system(size: 10))
            }
        }
    }

    /// A limit tile with a thin bar under the number, coloured like the chips.
    private func labLimitTile(_ m: UsageLimitMetric) -> some View {
        tileBox {
            Text(m.label).font(.system(size: 10)).foregroundStyle(.white.opacity(0.5)).lineLimit(1)
            Text(m.usedFraction.map(Fmt.pct) ?? "—")
                .font(.system(size: 15, weight: .semibold)).monospacedDigit()
                .foregroundStyle(.white)
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.12))
                    Capsule().fill(labColor(m.usedFraction ?? 0))
                        .frame(width: max(3, g.size.width * (m.usedFraction ?? 0)))
                }
            }
            .frame(height: 3)
            Text(m.resetsAt.map { "reinicia en \(Fmt.until($0))" } ?? "sin reinicio pendiente")
                .font(.system(size: 9.5)).foregroundStyle(.white.opacity(0.45)).lineLimit(1)
        }
    }

    /// A state colour: the warn/critical of the limit tiles, and green for a good state, since
    /// white — "fine" for a percent — says nothing next to a status dot.
    private func color(_ tint: UsageTint) -> Color {
        switch tint {
        case .ok: return Color(red: 0.36, green: 0.80, blue: 0.48)
        case .warn: return Color(red: 0.96, green: 0.70, blue: 0.20)
        case .critical: return Color(red: 0.92, green: 0.34, blue: 0.34)
        }
    }
}

/// Two concentric progress rings, Apple Watch style: outer = short window, inner = the week.
private struct LabDualRing: View {
    let outer: Double?
    let inner: Double?
    let color: (Double) -> Color

    var body: some View {
        ZStack {
            ring(outer, inset: 0)
            ring(inner, inset: 3.5)
        }
    }

    @ViewBuilder private func ring(_ value: Double?, inset: CGFloat) -> some View {
        ZStack {
            Circle().stroke(Color.white.opacity(0.16), lineWidth: 2)
            if let value {
                Circle()
                    .trim(from: 0, to: max(0.001, min(1, value)))
                    .stroke(color(value), style: .init(lineWidth: 2, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(.easeInOut(duration: 0.5), value: value)
            }
        }
        .padding(inset)
    }
}
