import SwiftUI

/// Mål med streaks (f.eks. trening 3 ganger i uka), lagret på telefonen.
struct Goal: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var emoji: String
    var perWeek: Int          // 7 = hver dag
    var done: [String] = []   // "yyyy-MM-dd"
}

@MainActor
final class GoalStore: ObservableObject {
    static let shared = GoalStore()
    /// Etter synk fra den andre enheten.
    func reload() {
        if let d = UserDefaults.standard.data(forKey: "goals-v1"), let g = try? JSONDecoder().decode([Goal].self, from: d), g != goals {
            goals = g
        }
    }
    @Published var goals: [Goal] {
        didSet { if let d = try? JSONEncoder().encode(goals) { UserDefaults.standard.set(d, forKey: "goals-v1") } }
    }
    init() {
        if let d = UserDefaults.standard.data(forKey: "goals-v1"), let g = try? JSONDecoder().decode([Goal].self, from: d) {
            goals = g
            // Oliver ønsket 4 treninger i uka (engangsoppdatering)
            if !UserDefaults.standard.bool(forKey: "goals-train4"),
               let i = goals.firstIndex(where: { $0.name == "Trening" && $0.perWeek == 3 }) {
                goals[i].perWeek = 4
            }
            UserDefaults.standard.set(true, forKey: "goals-train4")
        } else {
            goals = [Goal(name: "Trening", emoji: "🏋️", perWeek: 4)]
        }
    }

    static var cal: Calendar { var c = Calendar(identifier: .iso8601); c.timeZone = .current; return c }
    static let fmt: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; f.timeZone = .current; f.locale = Locale(identifier: "en_US_POSIX")
        return f
    }()
    static func key(_ d: Date) -> String { fmt.string(from: d) }

    func isDone(_ g: Goal, _ day: Date = .now) -> Bool { g.done.contains(Self.key(day)) }

    /// Returnerer true hvis den ble markert som gjort (for konfetti).
    @discardableResult func toggle(_ g: Goal, _ day: Date = .now) -> Bool {
        guard let i = goals.firstIndex(where: { $0.id == g.id }) else { return false }
        let k = Self.key(day)
        if let j = goals[i].done.firstIndex(of: k) { goals[i].done.remove(at: j); return false }
        goals[i].done.append(k); return true
    }

    func countThisWeek(_ g: Goal) -> Int {
        let week = Self.cal.dateInterval(of: .weekOfYear, for: .now)!
        return g.done.filter { k in Self.date(k).map { week.contains($0) } ?? false }.count
    }

    static func date(_ k: String) -> Date? { fmt.date(from: k).map { $0.addingTimeInterval(12 * 3600) } }

    /// Daglige mål: dager på rad. Ukentlige mål: uker på rad der målet er nådd.
    func streak(_ g: Goal) -> Int {
        let cal = Self.cal
        if g.perWeek >= 7 {
            var day = cal.startOfDay(for: .now)
            if !isDone(g, day) { day = cal.date(byAdding: .day, value: -1, to: day)! }   // i dag er ikke over ennå
            var n = 0
            while isDone(g, day) { n += 1; day = cal.date(byAdding: .day, value: -1, to: day)! }
            return n
        }
        var weekStart = cal.dateInterval(of: .weekOfYear, for: .now)!.start
        func hits(_ start: Date) -> Int {
            let end = cal.date(byAdding: .day, value: 7, to: start)!
            return g.done.compactMap(Self.date).filter { $0 >= start && $0 < end }.count
        }
        var n = 0
        if hits(weekStart) >= g.perWeek { n = 1 }
        weekStart = cal.date(byAdding: .day, value: -7, to: weekStart)!
        while hits(weekStart) >= g.perWeek { n += 1; weekStart = cal.date(byAdding: .day, value: -7, to: weekStart)! }
        return n
    }
}

struct StreaksCard: View {
    @ObservedObject private var store = GoalStore.shared
    @State private var confetti = 0
    @State private var adding = false
    @State private var editing: Goal?

    var body: some View {
        GlassCard(title: "Streaks", symbol: "flame.fill", tint: .orange) {
            ForEach(store.goals) { g in goalRow(g) }
            Button { adding = true } label: { Label("Nytt mål", systemImage: "plus") }
                .font(.subheadline.weight(.semibold)).foregroundStyle(.orange)
        }
        .overlay { ConfettiView(trigger: confetti).allowsHitTesting(false) }
        .sensoryFeedback(.success, trigger: confetti)
        .sheet(isPresented: $adding) { GoalEditor(goal: nil) }
        .sheet(item: $editing) { GoalEditor(goal: $0) }
    }

    func goalRow(_ g: Goal) -> some View {
        let streak = store.streak(g)
        let done = store.isDone(g)
        let week = store.countThisWeek(g)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Text(g.emoji).font(.title2)
                VStack(alignment: .leading, spacing: 1) {
                    Text(g.name).font(.subheadline.weight(.semibold))
                    Text(g.perWeek >= 7 ? "Hver dag" : "\(week) av \(g.perWeek) denne uka")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                HStack(spacing: 3) {
                    Image(systemName: "flame.fill")
                        .foregroundStyle(streak > 0 ? AnyShapeStyle(LinearGradient(colors: [.yellow, .orange, .red], startPoint: .top, endPoint: .bottom)) : AnyShapeStyle(.tertiary))
                        .symbolEffect(.bounce, value: streak)
                    Text("\(streak)").font(.headline.monospacedDigit()).contentTransition(.numericText(value: Double(streak)))
                    Text(g.perWeek >= 7 ? "d" : "u").font(.caption).foregroundStyle(.secondary)
                }
                Button {
                    withAnimation(.spring(duration: 0.3)) { if store.toggle(g) { confetti += 1 } }
                } label: {
                    Image(systemName: done ? "checkmark.circle.fill" : "circle")
                        .font(.title).foregroundStyle(done ? .green : .secondary)
                        .contentTransition(.symbolEffect(.replace))
                }
                .buttonStyle(.plain)
            }
            weekDots(g)
        }
        .contentShape(.rect)
        .contextMenu {
            Button("Rediger", systemImage: "pencil") { editing = g }
            Button("Slett", systemImage: "trash", role: .destructive) { store.goals.removeAll { $0.id == g.id } }
        }
    }

    func weekDots(_ g: Goal) -> some View {
        let cal = GoalStore.cal
        let start = cal.dateInterval(of: .weekOfYear, for: .now)!.start
        let letters = ["M", "T", "O", "T", "F", "L", "S"]
        return HStack(spacing: 6) {
            ForEach(0..<7, id: \.self) { i in
                let day = cal.date(byAdding: .day, value: i, to: start)!
                let on = store.isDone(g, day)
                let today = cal.isDateInToday(day)
                Button {
                    if day <= .now { withAnimation(.snappy) { if store.toggle(g, day) { confetti += 1 } } }
                } label: {
                    Text(letters[i]).font(.caption2.weight(.bold))
                        .frame(width: 28, height: 28)
                        .foregroundStyle(on ? .white : today ? .orange : .secondary)
                        .background(Circle().fill(on ? AnyShapeStyle(Color.orange.gradient) : AnyShapeStyle(Hub.tile(0.35))))
                        .overlay(Circle().stroke(today ? Color.orange : .clear, lineWidth: 1.5))
                }
                .buttonStyle(.plain)
                .disabled(day > .now)
            }
        }
    }
}

struct GoalEditor: View {
    let goal: Goal?
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var emoji = "🏋️"
    @State private var perWeek = 3
    private let emojis = ["🏋️", "🏃", "⚽", "🚴", "🧘", "🏊", "🎹", "🎧", "📚", "💧", "🥗", "😴"]

    var body: some View {
        NavigationStack {
            Form {
                TextField("Navn, f.eks. Trening", text: $name)
                Section("Ikon") {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 6)) {
                        ForEach(emojis, id: \.self) { e in
                            Text(e).font(.title2).padding(6)
                                .background(Circle().fill(e == emoji ? Color.orange.opacity(0.25) : .clear))
                                .onTapGesture { emoji = e }
                        }
                    }
                }
                Section("Hvor ofte") {
                    Stepper(perWeek >= 7 ? "Hver dag" : "\(perWeek) ganger i uka", value: $perWeek, in: 1...7)
                }
            }
            .navigationTitle(goal == nil ? "Nytt mål" : "Rediger mål")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Avbryt") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Lagre") {
                        let store = GoalStore.shared
                        if let goal, let i = store.goals.firstIndex(where: { $0.id == goal.id }) {
                            store.goals[i].name = name; store.goals[i].emoji = emoji; store.goals[i].perWeek = perWeek
                        } else {
                            store.goals.append(Goal(name: name, emoji: emoji, perWeek: perWeek))
                        }
                        dismiss()
                    }
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .onAppear { if let goal { name = goal.name; emoji = goal.emoji; perWeek = goal.perWeek } }
        }
        .presentationDetents([.medium, .large])
    }
}

/// Liten konfetti-eksplosjon.
struct ConfettiView: View {
    let trigger: Int
    @State private var start: Date?
    private let colors: [Color] = [.orange, .yellow, .red, .pink, Hub.blue, .green]

    var body: some View {
        TimelineView(.animation(paused: start == nil)) { ctx in
            Canvas { gc, size in
                guard let start else { return }
                let t = ctx.date.timeIntervalSince(start)
                guard t < 1.6 else { return }
                for i in 0..<70 {
                    var rng = SeededRandom(seed: UInt64(i) &* 2654435761 &+ UInt64(trigger))
                    let angle = Double.random(in: -Double.pi * 0.95 ... -Double.pi * 0.05, using: &rng)
                    let speed = Double.random(in: 260...620, using: &rng)
                    let x = size.width * 0.82 + cos(angle) * speed * t
                    let y = size.height * 0.25 + sin(angle) * speed * t + 700 * t * t
                    let rot = Angle.degrees(Double.random(in: 0...360, using: &rng) + t * 540)
                    var p = gc
                    p.opacity = max(0, 1 - t / 1.6)
                    p.translateBy(x: x, y: y)
                    p.rotate(by: rot)
                    p.fill(Path(CGRect(x: -4, y: -2.5, width: 8, height: 5)), with: .color(colors[i % colors.count]))
                }
            }
        }
        .onChange(of: trigger) { _, _ in
            start = .now
            Task { try? await Task.sleep(for: .seconds(1.7)); start = nil }
        }
    }
}

struct SeededRandom: RandomNumberGenerator {
    var state: UInt64
    init(seed: UInt64) { state = seed == 0 ? 0x9E3779B97F4A7C15 : seed }
    mutating func next() -> UInt64 {
        state ^= state << 13; state ^= state >> 7; state ^= state << 17; return state
    }
}
