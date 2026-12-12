import Foundation

/// The accounts that live on the Maxios Lab server (three Claude profiles and Codex), read from
/// the small JSON service it publishes on the tailnet (`maxioslab/usos.py` in this repo). The
/// server does all the talking to Anthropic and OpenAI and keeps the tokens; this side only
/// decodes percentages, reset dates and labels.
enum MaxiosLab {
    /// Kept out of the (public) repo: set once on the Mac with
    /// `defaults write com.claudenotch.app maxiosLabURL "https://<server>/usos"`.
    static var endpoint: URL? {
        UserDefaults.standard.string(forKey: "maxiosLabURL").flatMap(URL.init(string:))
    }
}

private struct LabResponse: Decodable {
    let generado: String?
    let cuentas: [LabAccount]
}

private struct LabAccount: Decodable {
    let id: String
    let nombre: String
    let tipo: String
    let plan: String?
    let limites: [LabLimit]
    let datos: [LabStat]
    let error: String?
    let aviso: String?
    let leido_en: String?
}

private struct LabLimit: Decodable {
    let id: String
    let etiqueta: String
    let usado: Double?
    let reinicia: String?
}

private struct LabStat: Decodable {
    let id: String
    let etiqueta: String
    let valor: String
    let sub: String?
}

actor MaxiosLabUsageProvider {
    private var last: [UsageProviderID: ProviderUsageSnapshot] = [:]

    /// One request fills every Maxios Lab account. On failure the previous readings are kept
    /// (they dim once stale) with a status line saying the server can't be reached.
    func fetch() async -> [UsageProviderID: ProviderUsageSnapshot] {
        guard let endpoint = MaxiosLab.endpoint else {
            return failed("Falta la URL de Maxios Lab (defaults maxiosLabURL)")
        }
        var request = URLRequest(url: endpoint, timeoutInterval: 20)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else {
                return failed("Maxios Lab respondió con error")
            }
            let decoded = try JSONDecoder().decode(LabResponse.self, from: data)
            last = Self.map(decoded, now: Date())
            return last
        } catch {
            return failed("Sin conexión con Maxios Lab (¿Tailscale?)")
        }
    }

    private func failed(_ message: String) -> [UsageProviderID: ProviderUsageSnapshot] {
        var out: [UsageProviderID: ProviderUsageSnapshot] = [:]
        for provider in UsageProviderID.maxiosLab {
            var snapshot = last[provider] ?? .unavailable(provider)
            snapshot.statusMessage = message
            out[provider] = snapshot
        }
        return out
    }

    private static func map(_ response: LabResponse, now: Date) -> [UsageProviderID: ProviderUsageSnapshot] {
        var out: [UsageProviderID: ProviderUsageSnapshot] = [:]
        for account in response.cuentas {
            guard let provider = UsageProviderID.maxiosLab.first(where: { $0.labAccountID == account.id })
            else { continue }
            var snapshot = ProviderUsageSnapshot(provider: provider)
            snapshot.limits = account.limites.map {
                UsageLimitMetric(id: $0.id, label: $0.etiqueta, usedFraction: $0.usado,
                                 resetsAt: $0.reinicia.flatMap(parseDate))
            }
            snapshot.stats = account.datos.map {
                UsageStatMetric(id: $0.id, label: $0.etiqueta, value: $0.valor, subtitle: $0.sub)
            }
            snapshot.planName = account.plan
            snapshot.source = "Maxios Lab"
            snapshot.fetchedAt = now
            snapshot.readAt = account.leido_en.flatMap(parseDate)
            snapshot.statusMessage = account.error ?? account.aviso
            out[provider] = snapshot
        }
        return out
    }

    private static func parseDate(_ text: String) -> Date? {
        let withFraction = ISO8601DateFormatter()
        withFraction.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = withFraction.date(from: text) { return date }
        return ISO8601DateFormatter().date(from: text)
    }
}
