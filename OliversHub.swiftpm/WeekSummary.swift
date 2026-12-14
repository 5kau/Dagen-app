import SwiftUI
import UserNotifications

/// Ukesoppsummering: vises søndag og mandag, med varsel søndag kl. 19:00.
@MainActor
final class WeekSummary: ObservableObject {
    static let shared = WeekSummary()
    static let notifyHour = 19

    @Published var text: String = UserDefaults.standard.string(forKey: "week-text") ?? ""
    @Published var busy = false
    @Published var error: String?

    /// Uka som oppsummeres: denne uka på søndag, forrige uke på mandag.
    var week: DateInterval {
        let cal = GoalStore.cal
        let ref = Calendar.current.component(.weekday, from: .now) == 2 ? Date.now.addingTimeInterval(-86400) : .now
        return cal.dateInterval(of: .weekOfYear, for: ref)!
    }
    var weekKey: String {
        let cal = GoalStore.cal
        let mid = week.start.addingTimeInterval(3 * 86400)
        return "\(cal.component(.yearForWeekOfYear, from: mid))-W\(cal.component(.weekOfYear, from: mid))"
    }
    var weekNumber: Int { GoalStore.cal.component(.weekOfYear, from: week.start.addingTimeInterval(3 * 86400)) }

    /// Kortet vises søndag fra kl. 12 og hele mandag.
    var visible: Bool {
        let wd = Calendar.current.component(.weekday, from: .now), h = Calendar.current.component(.hour, from: .now)
        return (wd == 1 && h >= 12) || wd == 2
    }
    var isCurrent: Bool { UserDefaults.standard.string(forKey: "week-key") == weekKey && !text.isEmpty }

    func autoGenerate() async {
        guard visible, !isCurrent, !busy, Keychain.get(ClaudeClient.keyName) != nil else { return }
        await generate()
    }

    func generate() async {
        busy = true; error = nil
        defer { busy = false }
        let w = week
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd'T'HH:mm"
        let nextStart = w.end, nextEnd = w.end.addingTimeInterval(7 * 86400)

        let store = GoalStore.shared
        let goals = store.goals.map { g -> String in
            let n = g.done.filter { k in GoalStore.date(k).map { w.contains($0) } ?? false }.count
            let target = g.perWeek >= 7 ? 7 : g.perWeek
            return "\(g.emoji) \(g.name): \(n) av \(target) denne uka, streak \(store.streak(g)) \(g.perWeek >= 7 ? "dager" : "uker") på rad"
        }.joined(separator: "\n")

        let allowed: Set<String> = ["les_kalender", "sok_epost", "les_paaminnelser", "spotify_lytting"]
        let tools = AssistantTools.all.filter { t in
            guard allowed.contains(t.name) else { return false }
            if t.name == "les_paaminnelser" { return true }
            if t.name == "spotify_lytting" { return SpotifyAuth.shared.signedIn }
            return GoogleAuth.shared.signedIn
        }
        let prompt = """
        Lag ukesoppsummeringen min for uke \(weekNumber) (\(f.string(from: w.start)) til \(f.string(from: w.end))).
        Treningsmål (fra appen):
        \(goals.isEmpty ? "ingen mål" : goals)

        Bruk verktøyene: les_kalender for uka som var (\(f.string(from: w.start)) til \(f.string(from: w.end))) og for neste uke \
        (\(f.string(from: nextStart)) til \(f.string(from: nextEnd))), sok_epost med «is:unread newer_than:7d» for det som ligger igjen, \
        les_paaminnelser for åpne oppgaver, og spotify_lytting hvis tilgjengelig.
        Svar på norsk, kort og personlig (maks ca. 160 ord), med Markdown-fet skrift for overskrifter:
        **Uka som var** – 2–4 punkter om hva som skjedde
        **Trening** – hvordan det gikk mot målet, med en kort heiarop eller et puff
        **Henger igjen** – uleste e-poster eller oppgaver som bør tas (maks 3)
        **Neste uke** – de viktigste avtalene med dag og klokkeslett
        **Ett fokus** – ett konkret forslag til neste uke
        Ikke lag, flytt eller send noe.
        """
        do {
            let reply = try await ClaudeClient(model: .sonnet, effort: "medium").run(history: [.init(role: "user", content: prompt)], tools: tools,
                                                     confirm: { _ in false }, status: { _ in })
            text = reply.trimmingCharacters(in: .whitespacesAndNewlines)
            UserDefaults.standard.set(text, forKey: "week-text")
            UserDefaults.standard.set(weekKey, forKey: "week-key")
        } catch {
            self.error = error.localizedDescription
        }
    }

    /// Fast varsel hver søndag kl. 19:00.
    static func scheduleNotification() async {
        let center = UNUserNotificationCenter.current()
        let content = UNMutableNotificationContent()
        content.title = "Uka di er klar 📊"
        content.body = "Se hva du rakk denne uka, hvordan treningen gikk og hva som venter neste uke."
        content.sound = .default
        content.badge = 1
        var comps = DateComponents(); comps.weekday = 1; comps.hour = notifyHour; comps.minute = 0
        let req = UNNotificationRequest(identifier: "week-summary", content: content,
                                        trigger: UNCalendarNotificationTrigger(dateMatching: comps, repeats: true))
        try? await center.add(req)
    }
}

/// Liten «Ukebrief»-knapp med rødt varselmerke på søndager til du har åpnet den.
struct WeekCard: View {
    @ObservedObject private var summary = WeekSummary.shared
    @AppStorage("week-seen") private var seen = ""
    @State private var open = false
    private var badge: Bool { summary.visible && seen != summary.weekKey }

    var body: some View {
        Button {
            open = true
            seen = summary.weekKey
            UNUserNotificationCenter.current().setBadgeCount(0)
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "chart.bar.doc.horizontal.fill").foregroundStyle(.purple)
                Text("Ukebrief").font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                if summary.busy { ProgressView().controlSize(.mini) }
            }
            .padding(.horizontal, 4).padding(.vertical, 2)
        }
        .buttonStyle(.glass)
        .overlay(alignment: .topTrailing) {
            if badge {
                Circle().fill(Hub.red).frame(width: 11, height: 11)
                    .overlay(Circle().stroke(.white, lineWidth: 1.5))
                    .offset(x: 3, y: -3)
                    .transition(.scale)
            }
        }
        .task { await summary.autoGenerate() }
        .sheet(isPresented: $open) { WeekSheet() }
    }
}

struct WeekSheet: View {
    @ObservedObject private var summary = WeekSummary.shared
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if summary.text.isEmpty && !summary.busy {
                        Text("Ukebriefen kommer søndag fra kl. 12, med et varsel kl. 19.")
                            .font(.subheadline).foregroundStyle(.secondary)
                    } else if !summary.text.isEmpty {
                        if !summary.isCurrent {
                            Text("Fra en tidligere uke").font(.caption.weight(.bold)).foregroundStyle(.purple)
                        }
                        Text(LocalizedStringKey(summary.text)).font(.body).textSelection(.enabled)
                    }
                    if summary.busy {
                        HStack { ProgressView(); Text("Oppsummerer uka …").font(.caption).foregroundStyle(.secondary) }
                    }
                    if let e = summary.error { Text(e).font(.caption).foregroundStyle(Hub.red) }
                    Button { Task { await summary.generate() } } label: {
                        Label(summary.text.isEmpty ? "Lag nå" : "Oppdater", systemImage: "arrow.clockwise").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.glass).disabled(summary.busy)
                }
                .padding(20)
            }
            .navigationTitle("Uke \(summary.weekNumber)")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Ferdig") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
    }
}
