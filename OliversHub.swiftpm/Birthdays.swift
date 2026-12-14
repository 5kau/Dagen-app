import SwiftUI
import Contacts

struct Birthday: Identifiable {
    let id: String
    let name: String
    let next: Date
    let days: Int          // 0 = i dag
    let turns: Int?        // alderen de fyller, hvis året er kjent
    let phone: String?
}

/// Bursdager fra Kontakter.
enum BirthdayStore {
    static var authorized: Bool {
        let s = CNContactStore.authorizationStatus(for: .contacts)
        return s == .authorized || s == .limited
    }

    static func requestAccess() async -> Bool {
        if authorized { return true }
        return (try? await CNContactStore().requestAccess(for: .contacts)) ?? false
    }

    /// Bursdager de neste `days` dagene, sortert.
    static func upcoming(days: Int = 30) async -> [Birthday] {
        guard authorized else { return [] }
        return await Task.detached(priority: .userInitiated) { () -> [Birthday] in
            let keys: [CNKeyDescriptor] = [CNContactGivenNameKey, CNContactFamilyNameKey, CNContactNicknameKey,
                                           CNContactBirthdayKey, CNContactPhoneNumbersKey].map { $0 as CNKeyDescriptor }
            let req = CNContactFetchRequest(keysToFetch: keys)
            let cal = Calendar.current
            let today = cal.startOfDay(for: .now)
            var out: [Birthday] = []
            try? CNContactStore().enumerateContacts(with: req) { c, _ in
                guard let b = c.birthday, let m = b.month, let d = b.day,
                      let next = cal.nextDate(after: today.addingTimeInterval(-1), matching: DateComponents(month: m, day: d),
                                              matchingPolicy: .nextTimePreservingSmallerComponents),
                      let n = cal.dateComponents([.day], from: today, to: next).day, n <= days else { return }
                let name = [c.givenName, c.familyName].filter { !$0.isEmpty }.joined(separator: " ")
                let turns = b.year.map { cal.component(.year, from: next) - $0 }
                out.append(Birthday(id: c.identifier, name: name.isEmpty ? c.nickname : name, next: next, days: n,
                                    turns: turns, phone: c.phoneNumbers.first?.value.stringValue))
            }
            return out.sorted { $0.days < $1.days }
        }.value
    }

    static func when(_ b: Birthday) -> String {
        switch b.days {
        case 0: return "i dag"
        case 1: return "i morgen"
        case 2..<7: return "på " + b.next.formatted(.dateTime.weekday(.wide).locale(Locale(identifier: "nb_NO")))
        default: return b.next.formatted(.dateTime.day().month(.wide).locale(Locale(identifier: "nb_NO")))
        }
    }

    static func line(_ b: Birthday) -> String {
        "\(b.name) \(b.turns.map { "fyller \($0) " } ?? "har bursdag ")\(when(b))"
    }

    /// Tekst for dagsbrief og assistent.
    static func text(days: Int) async -> String {
        guard authorized else { return "Bursdager: appen har ikke tilgang til Kontakter." }
        let list = await upcoming(days: days)
        return list.isEmpty ? "Bursdager: ingen de neste \(days) dagene."
            : "Bursdager: " + list.map(line).joined(separator: "; ") + "."
    }
}

/// Liten «Bursdager»-knapp med rød prikk når noen har bursdag i dag eller i morgen.
struct BirthdayCard: View {
    @State private var list: [Birthday] = []
    @AppStorage("bday-seen") private var seen = ""
    @State private var open = false
    private var soon: [Birthday] { list.filter { $0.days <= 1 } }
    private var badge: Bool { !soon.isEmpty && seen != GoalStore.key(.now) }

    var body: some View {
        Button {
            open = true
            seen = GoalStore.key(.now)
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "gift.fill").foregroundStyle(.pink)
                Text("Bursdager").font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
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
        .task { if BirthdayStore.authorized { list = await BirthdayStore.upcoming(days: 30) } }
        .sheet(isPresented: $open) { BirthdaySheet(list: $list) }
    }
}

struct BirthdaySheet: View {
    @Binding var list: [Birthday]
    @Environment(\.dismiss) private var dismiss
    @State private var access = BirthdayStore.authorized
    @State private var greet: Birthday?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if !access {
                        Text("Gi Dagen tilgang til Kontakter for å se bursdagene til folk du kjenner.")
                            .font(.subheadline).foregroundStyle(.secondary)
                        Button("Gi tilgang") { Task { access = await BirthdayStore.requestAccess(); await load() } }
                            .buttonStyle(.glass)
                    } else if list.isEmpty {
                        Text("Ingen bursdager de neste 30 dagene.").font(.subheadline).foregroundStyle(.secondary)
                    } else {
                        ForEach(list) { b in
                            HStack(spacing: 12) {
                                Text(b.days == 0 ? "🎉" : "🎂").font(.title3)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(b.name).font(.subheadline.weight(.semibold))
                                    Text((b.turns.map { "Fyller \($0) · " } ?? "") + BirthdayStore.when(b).capitalizedFirst)
                                        .font(.caption).foregroundStyle(b.days == 0 ? .pink : .secondary)
                                }
                                Spacer()
                                if b.days <= 1 {
                                    Button("Lag hilsen") { greet = b }
                                        .font(.caption.weight(.semibold)).buttonStyle(.glass)
                                }
                            }
                        }
                    }
                }
                .padding(20)
            }
            .navigationTitle("Bursdager")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Ferdig") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
        .task { await load() }
        .sheet(item: $greet) { b in GreetingSheet(birthday: b) }
    }

    func load() async {
        access = BirthdayStore.authorized
        if access { list = await BirthdayStore.upcoming(days: 30) }
    }
}

extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}

/// Lager en bursdagshilsen med assistenten. Oliver sender den selv i Meldinger.
struct GreetingSheet: View {
    let birthday: Birthday
    @Environment(\.openURL) private var openURL
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var busy = false
    @State private var error: String?
    @State private var tone = 0
    private let tones = ["Varm", "Morsom", "Kort"]

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 14) {
                Text("Hilsen til \(birthday.name)").font(.title3.bold())
                Picker("Tone", selection: $tone) { ForEach(tones.indices, id: \.self) { Text(tones[$0]).tag($0) } }
                    .pickerStyle(.segmented)
                Button { Task { await write() } } label: {
                    HStack { if busy { ProgressView() }; Text(text.isEmpty ? "Skriv hilsen" : "Skriv på nytt") }.frame(maxWidth: .infinity)
                }
                .buttonStyle(.glassProminent).disabled(busy)
                if !text.isEmpty {
                    TextEditor(text: $text).frame(minHeight: 120).scrollContentBackground(.hidden)
                        .padding(10).glassEffect(.regular, in: .rect(cornerRadius: 16))
                    HStack {
                        if let phone = birthday.phone {
                            Button {
                                let digits = phone.filter { "+0123456789".contains($0) }
                                let body = text.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
                                if let url = URL(string: "sms:\(digits)&body=\(body)") { openURL(url) }
                            } label: { Label("Åpne i Meldinger", systemImage: "message.fill").frame(maxWidth: .infinity) }
                            .buttonStyle(.glass)
                        }
                        Button { UIPasteboard.general.string = text } label: {
                            Label("Kopier", systemImage: "doc.on.doc").frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.glass)
                    }
                    Text("Ingenting sendes av appen. Du trykker send selv i Meldinger.").font(.caption).foregroundStyle(.secondary)
                }
                if let error { Text(error).font(.caption).foregroundStyle(Hub.red) }
                Spacer()
            }
            .padding(20)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Ferdig") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
    }

    func write() async {
        busy = true; error = nil
        defer { busy = false }
        let style = ["varm og personlig", "morsom og leken, gjerne med en emoji eller to", "kort, maks én setning"][tone]
        let prompt = """
        Skriv en bursdagshilsen fra Oliver til \(birthday.name)\(birthday.turns.map { ", som fyller \($0)" } ?? "") \
        \(birthday.days == 0 ? "i dag" : "i morgen"). Tonen skal være \(style). Skriv på norsk, som en SMS, uten hermetegn, \
        og bare selve hilsenen.
        """
        do {
            text = try await ClaudeClient(model: .sonnet, effort: "low").run(history: [.init(role: "user", content: prompt)], tools: [],
                                                confirm: { _ in false }, status: { _ in })
                .trimmingCharacters(in: .whitespacesAndNewlines)
        } catch { self.error = error.localizedDescription }
    }
}
