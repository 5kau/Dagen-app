import SwiftUI

/// Fotball fra football-data.org (gratis: Premier League, Champions League m.fl.).
enum Football {
    static let keyName = "football-data-key"

    struct Team: Identifiable {
        let id: String           // vårt navn
        let name: String
        var fdID: Int?           // football-data.org-id
        let search: String       // for å finne id-en automatisk
        let fotmob: URL
        let color: Color
    }

    static let teams: [Team] = [
        Team(id: "spurs", name: "Tottenham", fdID: 73, search: "Tottenham",
             fotmob: URL(string: "https://www.fotmob.com/teams/8586/overview/tottenham-hotspur")!,
             color: Color(red: 0.07, green: 0.1, blue: 0.27)),
        Team(id: "glimt", name: "Bodø/Glimt", fdID: nil, search: "Glimt",
             fotmob: URL(string: "https://www.fotmob.com/teams/8402/overview/bodglimt")!,
             color: Color(red: 0.98, green: 0.82, blue: 0.0)),
    ]

    struct Match: Identifiable {
        let id: Int
        let date: Date
        let status: String
        let competition: String
        let home: String, away: String
        let homeGoals: Int?, awayGoals: Int?
        var isLive: Bool { ["IN_PLAY", "PAUSED", "LIVE"].contains(status) }
        var isFinished: Bool { status == "FINISHED" }
    }

    static func get(_ path: String) async throws -> [String: Any] {
        guard let key = Keychain.get(keyName), !key.isEmpty else { throw URLError(.userAuthenticationRequired) }
        var req = URLRequest(url: URL(string: "https://api.football-data.org/v4/\(path)")!)
        req.setValue(key, forHTTPHeaderField: "X-Auth-Token")
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard (resp as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return (try JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
    }

    /// Finner lag-id via Champions League-lagene første gang, og husker den.
    static func resolveID(_ t: Team) async throws -> Int? {
        if let id = t.fdID { return id }
        let saved = UserDefaults.standard.integer(forKey: "fd-id-\(t.id)")
        if saved > 0 { return saved }
        for comp in ["CL", "EL", "ECL"] {
            guard let j = try? await get("competitions/\(comp)/teams") else { continue }
            if let hit = (j["teams"] as? [[String: Any]] ?? []).first(where: {
                ($0["name"] as? String ?? "").localizedCaseInsensitiveContains(t.search)
                || ($0["shortName"] as? String ?? "").localizedCaseInsensitiveContains(t.search)
            }), let id = hit["id"] as? Int {
                UserDefaults.standard.set(id, forKey: "fd-id-\(t.id)")
                return id
            }
        }
        return nil
    }

    static func matches(for t: Team) async throws -> [Match] {
        guard let id = try await resolveID(t) else { return [] }
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"
        let from = f.string(from: .now.addingTimeInterval(-30 * 86400))
        let to = f.string(from: .now.addingTimeInterval(60 * 86400))
        let j = try await get("teams/\(id)/matches?dateFrom=\(from)&dateTo=\(to)")
        let iso = ISO8601DateFormatter()
        return (j["matches"] as? [[String: Any]] ?? []).compactMap { m in
            guard let mid = m["id"] as? Int, let d = (m["utcDate"] as? String).flatMap(iso.date) else { return nil }
            func name(_ k: String) -> String {
                let t = m[k] as? [String: Any] ?? [:]
                return t["shortName"] as? String ?? t["name"] as? String ?? "?"
            }
            let full = (m["score"] as? [String: Any])?["fullTime"] as? [String: Any] ?? [:]
            return Match(id: mid, date: d, status: m["status"] as? String ?? "",
                         competition: (m["competition"] as? [String: Any])?["name"] as? String ?? "",
                         home: name("homeTeam"), away: name("awayTeam"),
                         homeGoals: full["home"] as? Int, awayGoals: full["away"] as? Int)
        }.sorted { $0.date < $1.date }
    }
}

struct SportsCard: View {
    @State private var data: [String: [Football.Match]] = [:]
    @State private var failed = false
    @State private var hasKey = Keychain.get(Football.keyName) != nil
    @Environment(\.openURL) private var openURL
    @AppStorage("football-key-version") private var keyVersion = 0

    var body: some View {
        GlassCard(title: "Fotball", symbol: "soccerball", tint: .green) {
            if !hasKey {
                Text("Legg inn fotball-nøkkelen fra football-data.org under ⚙︎.")
                    .font(.subheadline).foregroundStyle(.secondary)
            } else {
                ForEach(Football.teams) { t in teamBlock(t) }
                if failed { Text("Kunne ikke hente kamper akkurat nå.").font(.caption).foregroundStyle(Hub.red) }
            }
        }
        .task(id: keyVersion) {
            while !Task.isCancelled {
                hasKey = Keychain.get(Football.keyName) != nil
                if hasKey { await load() }
                // oftere når et av lagene spiller
                let live = data.values.joined().contains { $0.isLive }
                try? await Task.sleep(for: .seconds(live ? 60 : 900))
            }
        }
    }

    @ViewBuilder func teamBlock(_ t: Football.Team) -> some View {
        let ms = data[t.id] ?? []
        let live = ms.first { $0.isLive }
        let last = ms.last { $0.isFinished }
        let next = ms.first { !$0.isFinished && !$0.isLive && $0.date > .now }
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Circle().fill(t.color).frame(width: 12, height: 12)
                Text(t.name).font(.subheadline.weight(.bold))
                Spacer()
                Button { openURL(t.fotmob) } label: {
                    Label("FotMob", systemImage: "arrow.up.forward").font(.caption.weight(.semibold))
                }
                .buttonStyle(.glass)
            }
            if let live { row("LIVE", live, highlight: true) }
            if let last { row("Siste", last) }
            if let next { row("Neste", next) }
            if live == nil && last == nil && next == nil {
                Text("Ingen kamper funnet i perioden.").font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
    }

    func row(_ label: String, _ m: Football.Match, highlight: Bool = false) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(label.uppercased()).font(.caption2.weight(.bold))
                .foregroundStyle(highlight ? Hub.red : .secondary).frame(width: 42, alignment: .leading)
            VStack(alignment: .leading, spacing: 1) {
                if let h = m.homeGoals, let a = m.awayGoals, m.isFinished || m.isLive {
                    Text("\(m.home) \(h)–\(a) \(m.away)").font(.subheadline.weight(.semibold))
                } else {
                    Text("\(m.home) – \(m.away)").font(.subheadline.weight(.semibold))
                }
                Text("\(m.competition) · \(m.date.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).hour().minute().locale(Locale(identifier: "nb_NO"))))")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    func load() async {
        var out: [String: [Football.Match]] = [:]
        var anyFail = false
        for t in Football.teams {
            do { out[t.id] = try await Football.matches(for: t) } catch { anyFail = true }
        }
        data = out; failed = anyFail
    }
}
