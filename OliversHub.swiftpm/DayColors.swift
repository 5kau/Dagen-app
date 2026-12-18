import SwiftUI

/// Fargekoding av dager i kalenderen. Lagres lokalt og synkes mellom iPhone og Mac.
struct DayMark: Codable, Equatable {
    var color: String          // nøkkel i DayColors.palette
    var label: String = ""     // valgfri etikett, f.eks. «Ferie»
}

enum DayColors {
    /// Fargene du kan velge mellom (nøkkel, norsk navn, farge).
    static let palette: [(key: String, name: String, color: Color)] = [
        ("rod", "Rød", .red), ("oransje", "Oransje", .orange), ("gul", "Gul", .yellow),
        ("gronn", "Grønn", .green), ("mint", "Mint", .mint), ("bla", "Blå", .blue),
        ("lilla", "Lilla", .purple), ("rosa", "Rosa", .pink), ("gra", "Grå", .gray),
    ]
    static func color(_ key: String) -> Color { palette.first { $0.key == key }?.color ?? .gray }
    static func name(_ key: String) -> String { palette.first { $0.key == key }?.name ?? key }

    /// Godtar både nøkkel («gronn») og navn («grønn», «Grønn», «green»).
    static func resolve(_ input: String) -> String? {
        let s = input.lowercased().trimmingCharacters(in: .whitespaces)
        let aliases = ["rød": "rod", "red": "rod", "orange": "oransje", "yellow": "gul", "grønn": "gronn",
                       "green": "gronn", "blå": "bla", "blue": "bla", "purple": "lilla", "pink": "rosa",
                       "grå": "gra", "grey": "gra", "gray": "gra"]
        if palette.contains(where: { $0.key == s }) { return s }
        if let a = aliases[s] { return a }
        return palette.first { $0.name.lowercased() == s }?.key
    }
}

@MainActor
final class DayColorStore: ObservableObject {
    static let shared = DayColorStore()
    static let key = "daycolors-v1"
    @Published private(set) var marks: [String: DayMark] = [:]

    init() { reload() }

    func reload() {
        guard let d = UserDefaults.standard.data(forKey: Self.key),
              let m = try? JSONDecoder().decode([String: DayMark].self, from: d) else { return }
        marks = m
    }

    private func save() {
        UserDefaults.standard.set(try? JSONEncoder().encode(marks), forKey: Self.key)
    }

    nonisolated static func dayKey(_ d: Date) -> String {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; f.timeZone = .current
        return f.string(from: d)
    }

    func mark(for day: Date) -> DayMark? { marks[Self.dayKey(day)] }

    func set(_ color: String?, label: String? = nil, for days: [Date]) {
        for d in days {
            let k = Self.dayKey(d)
            if let color {
                marks[k] = DayMark(color: color, label: label ?? marks[k]?.label ?? "")
            } else {
                marks[k] = nil
            }
        }
        save()
    }

    func setLabel(_ label: String, for day: Date) {
        let k = Self.dayKey(day)
        marks[k] = DayMark(color: marks[k]?.color ?? "bla", label: label)
        save()
    }

    /// Alle dager fra og med `from` til og med `to`.
    nonisolated static func days(from: Date, to: Date) -> [Date] {
        let c = Calendar.current
        var out: [Date] = []
        var d = c.startOfDay(for: from)
        let end = c.startOfDay(for: max(from, to))
        while d <= end && out.count < 400 {
            out.append(d)
            d = c.date(byAdding: .day, value: 1, to: d)!
        }
        return out
    }

    /// Tekst til assistenten: fargede dager i en periode.
    func text(from: Date, to: Date) -> String {
        let lines = Self.days(from: from, to: to).compactMap { d -> String? in
            guard let m = mark(for: d) else { return nil }
            return "\(Self.dayKey(d)): \(DayColors.name(m.color))" + (m.label.isEmpty ? "" : " – \(m.label)")
        }
        return lines.isEmpty ? "Ingen fargede dager i perioden." : lines.joined(separator: "\n")
    }
}

/// Menyinnhold for å velge farge på én dag (eller flere). Brukes i høyreklikk-/hold-inne-meny og knapp.
struct DayColorMenuItems: View {
    let days: [Date]
    @ObservedObject private var store = DayColorStore.shared
    @Binding var labelFor: Date?

    var body: some View {
        let current = days.count == 1 ? store.mark(for: days[0]) : nil
        ForEach(DayColors.palette, id: \.key) { p in
            Button {
                store.set(p.key, for: days)
            } label: {
                Label {
                    Text(p.name)
                } icon: {
                    Image(systemName: current?.color == p.key ? "checkmark.circle.fill" : "circle.fill")
                        .foregroundStyle(p.color)
                }
            }
        }
        Divider()
        if days.count == 1 {
            Button { labelFor = days[0] } label: {
                Label(current?.label.isEmpty == false ? "Endre etikett …" : "Legg til etikett …", systemImage: "tag")
            }
        }
        if days.contains(where: { store.mark(for: $0) != nil }) {
            Button(role: .destructive) { store.set(nil, for: days) } label: {
                Label("Fjern farge", systemImage: "xmark.circle")
            }
        }
    }
}

/// Knapp «Farge» med meny, til dagsdetaljene.
struct DayColorButton: View {
    let day: Date
    @ObservedObject private var store = DayColorStore.shared
    @State private var labelFor: Date?
    @State private var labelText = ""

    var body: some View {
        let m = store.mark(for: day)
        Menu {
            Section("Farge for denne dagen") {
                DayColorMenuItems(days: [day], labelFor: $labelFor)
            }
            Section("Hele uka") {
                Menu("Farge for hele uka") {
                    DayColorMenuItems(days: weekDays, labelFor: .constant(nil))
                }
            }
        } label: {
            HStack(spacing: 6) {
                Circle().fill(m.map { DayColors.color($0.color) } ?? Color.secondary.opacity(0.3))
                    .frame(width: 12, height: 12)
                Text(m.map { $0.label.isEmpty ? DayColors.name($0.color) : $0.label } ?? "Farge")
                    .font(.subheadline.weight(.semibold))
            }
            .padding(.horizontal, 10).padding(.vertical, 6)
            .glassEffect(.regular.interactive(), in: .capsule)
        }
        .buttonStyle(.plain)
        .dayLabelAlert(labelFor: $labelFor, text: $labelText)
    }

    var weekDays: [Date] {
        let c = Calendar(identifier: .iso8601)
        guard let w = c.dateInterval(of: .weekOfYear, for: day) else { return [day] }
        return DayColorStore.days(from: w.start, to: w.start.addingTimeInterval(6 * 86400 + 3600))
    }
}

extension View {
    /// Dialog for å skrive etikett på en dag.
    func dayLabelAlert(labelFor: Binding<Date?>, text: Binding<String>) -> some View {
        alert("Etikett for dagen", isPresented: Binding(get: { labelFor.wrappedValue != nil },
                                                        set: { if !$0 { labelFor.wrappedValue = nil } })) {
            TextField("F.eks. Ferie, Eksamen, Hjemme", text: text)
            Button("Lagre") {
                if let d = labelFor.wrappedValue {
                    DayColorStore.shared.setLabel(text.wrappedValue.trimmingCharacters(in: .whitespaces), for: d)
                }
                labelFor.wrappedValue = nil
            }
            Button("Avbryt", role: .cancel) { labelFor.wrappedValue = nil }
        }
        .onChange(of: labelFor.wrappedValue) { _, d in
            text.wrappedValue = d.flatMap { DayColorStore.shared.mark(for: $0)?.label } ?? ""
        }
    }
}
