import SwiftUI
import UserNotifications

/// Dagsbrief: et kort i appen laget av assistenten, og et varsel hver morgen kl. 06:30.
@MainActor
final class DailyBrief: ObservableObject {
    static let shared = DailyBrief()
    static let hour = 6, minute = 30

    @Published var text: String = UserDefaults.standard.string(forKey: "brief-text") ?? ""
    @Published var busy = false
    @Published var error: String?
    private var day: String { UserDefaults.standard.string(forKey: "brief-day") ?? "" }

    static func key(_ d: Date) -> String { GoalStore.key(d) }
    var isToday: Bool { day == Self.key(.now) && !text.isEmpty }

    /// Lager dagens brief automatisk første gang appen åpnes etter kl. 05.
    func autoGenerate() async {
        guard !isToday, !busy, Calendar.current.component(.hour, from: .now) >= 5,
              Keychain.get(ClaudeClient.keyName) != nil else { return }
        await generate()
    }

    func generate() async {
        busy = true; error = nil
        defer { busy = false }
        let allowed: Set<String> = ["les_kalender", "sok_epost", "les_epost", "les_paaminnelser", "spotify_lytting"]
        let tools = AssistantTools.all.filter { t in
            guard allowed.contains(t.name) else { return false }
            if t.name.contains("paaminnelser") { return true }
            if t.name == "spotify_lytting" { return SpotifyAuth.shared.signedIn }
            return GoogleAuth.shared.signedIn
        }
        await DayContext.shared.ensure()
        let facts = DayContext.shared.text + "\n" + (await BirthdayStore.text(days: 7)) + "\n" + (await OnThisDayStore.briefText())
        let prompt = """
        Fakta hentet av appen akkurat nå (vær fra yr/MET og reisetid fra Apple Kart):
        \(facts)

        Lag dagsbriefen min for i dag. Bruk verktøyene: se på dagens og morgendagens avtaler, uleste og viktige \
        e-poster fra siste døgn (sok_epost med «is:unread newer_than:1d» og «is:important newer_than:2d»), og \
        påminnelser som forfaller i dag eller er forfalt.
        Svar på norsk i dette formatet, kort og konkret (maks ca. 140 ord), med Markdown-fet skrift for overskrifter:
        **Vær** – én linje: temperatur, nedbør og om jeg trenger paraply eller varme klær
        **I dag** – avtalene med klokkeslett; står det når jeg bør dra til en avtale, ta det med («dra kl. …»)
        **Bursdager** – bare hvis noen har bursdag i dag eller de neste dagene (ellers dropp linjen)
        **E-post** – de 1–3 viktigste, og hva jeg bør gjøre med dem
        **Gjør først** – 1–3 konkrete ting
        Ikke lag, flytt eller send noe.
        """
        do {
            let reply = try await ClaudeClient(model: .sonnet, effort: "medium").run(history: [.init(role: "user", content: prompt)], tools: tools,
                                                     confirm: { _ in false }, status: { _ in })
            text = reply.trimmingCharacters(in: .whitespacesAndNewlines)
            UserDefaults.standard.set(text, forKey: "brief-text")
            UserDefaults.standard.set(Self.key(.now), forKey: "brief-day")
        } catch {
            self.error = error.localizedDescription
        }
    }

    /// Planlegger varsler kl. 06:30 for de neste 7 morgenene, med dagens avtaler i teksten.
    static func scheduleNotifications(events: [HubEvent]) async {
        let center = UNUserNotificationCenter.current()
        guard (try? await center.requestAuthorization(options: [.alert, .sound, .badge])) == true else { return }
        let cal = Calendar.current
        await WeekSummary.scheduleNotification()
        let bdays = await BirthdayStore.upcoming(days: 8)
        let pending = await center.pendingNotificationRequests().map(\.identifier).filter { $0.hasPrefix("brief-") }
        center.removePendingNotificationRequests(withIdentifiers: pending)

        for offset in 0..<7 {
            guard let day = cal.date(byAdding: .day, value: offset, to: cal.startOfDay(for: .now)),
                  let fire = cal.date(bySettingHour: hour, minute: minute, second: 0, of: day),
                  fire > .now else { continue }
            let todays = events.filter { cal.isDate($0.start, inSameDayAs: day) }.sorted { $0.start < $1.start }
            let content = UNMutableNotificationContent()
            content.title = "God morgen, Oliver ☀️"
            if todays.isEmpty {
                content.body = "Ingen avtaler i dag. Trykk for dagsbriefen din."
            } else {
                let list = todays.prefix(3).map { e in
                    (e.allDay ? "" : e.start.formatted(date: .omitted, time: .shortened) + " ") + e.title
                }.joined(separator: ", ")
                let more = todays.count > 3 ? " og \(todays.count - 3) til" : ""
                content.body = "\(todays.count) \(todays.count == 1 ? "avtale" : "avtaler") i dag: \(list)\(more). Trykk for dagsbriefen."
            }
            let born = bdays.filter { cal.isDate($0.next, inSameDayAs: day) }
            if !born.isEmpty {
                content.body = "🎂 " + born.map { $0.name + ($0.turns.map { " (\($0))" } ?? "") }.joined(separator: " og ")
                    + " har bursdag! " + content.body
            }
            content.sound = .default
            let comps = cal.dateComponents([.year, .month, .day, .hour, .minute], from: fire)
            let req = UNNotificationRequest(identifier: "brief-\(key(day))", content: content,
                                            trigger: UNCalendarNotificationTrigger(dateMatching: comps, repeats: false))
            try? await center.add(req)
        }
    }
}

/// Liten «Dagsbrief»-knapp med rød prikk når dagens brief er klar og ikke lest.
struct BriefCard: View {
    @ObservedObject private var brief = DailyBrief.shared
    @AppStorage("brief-seen") private var seen = ""
    @State private var open = false
    private var badge: Bool { brief.isToday && seen != DailyBrief.key(.now) }

    var body: some View {
        Button {
            open = true
            seen = DailyBrief.key(.now)
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "sun.max.fill").foregroundStyle(.orange)
                Text("Dagsbrief").font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                if brief.busy { ProgressView().controlSize(.mini) }
            }
            .padding(.horizontal, 4).padding(.vertical, 2)
        }
        .buttonStyle(.glass)
        .overlay(alignment: .topTrailing) {
            if badge {
                Circle().fill(Hub.red).frame(width: 11, height: 11)
                    .overlay(Circle().stroke(.white, lineWidth: 1.5))
                    .offset(x: 3, y: -3)
            }
        }
        .task {
            await DayContext.shared.ensure()
            await brief.autoGenerate()
        }
        .sheet(isPresented: $open) { BriefSheet() }
    }
}

struct BriefSheet: View {
    @ObservedObject private var brief = DailyBrief.shared
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    WeatherStrip()
                    if brief.text.isEmpty && !brief.busy {
                        Text("Hver morgen kl. 06:30 får du et varsel, og her kommer en oppsummering av dagen din.")
                            .font(.subheadline).foregroundStyle(.secondary)
                    } else if !brief.text.isEmpty {
                        if !brief.isToday {
                            Text("Fra en tidligere dag").font(.caption.weight(.bold)).foregroundStyle(.orange)
                        }
                        Text(LocalizedStringKey(brief.text)).font(.body).textSelection(.enabled)
                    }
                    OnThisDayShortcut()
                    if brief.busy {
                        HStack { ProgressView(); Text("Lager dagsbrief …").font(.caption).foregroundStyle(.secondary) }
                    }
                    if let e = brief.error { Text(e).font(.caption).foregroundStyle(Hub.red) }
                    Button { Task { await brief.generate() } } label: {
                        Label(brief.text.isEmpty ? "Lag nå" : "Oppdater", systemImage: "arrow.clockwise").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.glass).disabled(brief.busy)
                }
                .padding(20)
            }
            .navigationTitle("Dagsbrief")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Ferdig") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
    }
}
