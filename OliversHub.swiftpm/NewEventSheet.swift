import SwiftUI

extension GoogleAPI {
    /// Lager en avtale i hovedkalenderen. Heldag bruker «date», ellers «dateTime».
    static func createEvent(title: String, start: Date, end: Date, allDay: Bool,
                            place: String, note: String) async throws {
        var body: [String: Any] = ["summary": title]
        if allDay {
            let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; f.timeZone = .current
            let c = Calendar.current
            let s = c.startOfDay(for: start)
            let e = c.date(byAdding: .day, value: 1, to: c.startOfDay(for: max(end, start)))!
            body["start"] = ["date": f.string(from: s)]
            body["end"] = ["date": f.string(from: e)]
        } else {
            let iso = ISO8601DateFormatter()
            let tz = TimeZone.current.identifier
            body["start"] = ["dateTime": iso.string(from: start), "timeZone": tz]
            body["end"] = ["dateTime": iso.string(from: max(end, start.addingTimeInterval(300))), "timeZone": tz]
        }
        if !place.isEmpty { body["location"] = place }
        if !note.isEmpty { body["description"] = note }
        _ = try await send("POST", calBase, body)
    }
}

/// Skjema for ny avtale (brukes av den store kalenderen på Mac).
struct NewEventSheet: View {
    let day: Date
    var onSaved: () async -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var allDay = false
    @State private var start = Date.now
    @State private var end = Date.now
    @State private var place = ""
    @State private var note = ""
    @State private var saving = false
    @State private var error: String?
    @FocusState private var titleFocused: Bool

    init(day: Date, onSaved: @escaping () async -> Void) {
        self.day = day; self.onSaved = onSaved
        let c = Calendar.current
        // Neste hele time på valgt dag (eller kl. 09 hvis dagen ikke er i dag)
        var s: Date
        if c.isDateInToday(day) {
            let nextHour = c.date(byAdding: .hour, value: 1, to: .now)!
            s = c.date(bySetting: .minute, value: 0, of: nextHour) ?? nextHour
            if s < .now { s = c.date(byAdding: .hour, value: 1, to: s)! }
        } else {
            s = c.date(bySettingHour: 9, minute: 0, second: 0, of: day) ?? day
        }
        _start = State(initialValue: s)
        _end = State(initialValue: s.addingTimeInterval(3600))
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Tittel", text: $title).focused($titleFocused)
                    TextField("Sted (valgfritt)", text: $place)
                }
                Section {
                    Toggle("Hele dagen", isOn: $allDay)
                    DatePicker("Starter", selection: $start,
                               displayedComponents: allDay ? [.date] : [.date, .hourAndMinute])
                    DatePicker("Slutter", selection: $end, in: start...,
                               displayedComponents: allDay ? [.date] : [.date, .hourAndMinute])
                }
                Section("Notat") {
                    TextField("Notat (valgfritt)", text: $note, axis: .vertical).lineLimit(3...6)
                }
                if let error {
                    Text(error).font(.caption).foregroundStyle(Hub.red)
                }
            }
            .environment(\.locale, Locale(identifier: "nb_NO"))
            .navigationTitle("Ny avtale")
            .navigationBarTitleDisplayMode(.inline)
            .onChange(of: start) { old, new in
                // Flytt slutt sammen med start, så lengden beholdes
                end = new.addingTimeInterval(max(end.timeIntervalSince(old), allDay ? 0 : 300))
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Avbryt") { dismiss() }.keyboardShortcut(.cancelAction)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(saving ? "Lagrer …" : "Legg til") { Task { await save() } }
                        .disabled(title.trimmingCharacters(in: .whitespaces).isEmpty || saving)
                        .keyboardShortcut(.defaultAction)
                }
            }
            .onAppear { titleFocused = true }
        }
        .frame(minWidth: 380, minHeight: 440)
    }

    func save() async {
        saving = true; error = nil
        do {
            try await GoogleAPI.createEvent(title: title.trimmingCharacters(in: .whitespaces),
                                            start: start, end: end, allDay: allDay,
                                            place: place.trimmingCharacters(in: .whitespaces),
                                            note: note.trimmingCharacters(in: .whitespacesAndNewlines))
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            await onSaved()
            dismiss()
        } catch {
            self.error = "Kunne ikke lagre avtalen. Er du logget inn på Google?"
            saving = false
        }
    }
}
