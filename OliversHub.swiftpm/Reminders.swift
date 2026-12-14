import EventKit

/// Påminnelser-appen via EventKit.
enum Reminders {
    static let store = EKEventStore()

    static func access() async throws {
        guard try await store.requestFullAccessToReminders() else {
            throw NSError(domain: "hub", code: 1, userInfo: [NSLocalizedDescriptionKey: "Ingen tilgang til Påminnelser"])
        }
    }

    static func open() async throws -> String {
        try await access()
        let pred = store.predicateForIncompleteReminders(withDueDateStarting: nil, ending: nil, calendars: nil)
        let items: [EKReminder] = await withCheckedContinuation { c in
            store.fetchReminders(matching: pred) { c.resume(returning: $0 ?? []) }
        }
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH:mm"
        let lines = items.prefix(40).map { r -> String in
            let due = r.dueDateComponents.flatMap { Calendar.current.date(from: $0) }.map { " (frist \(f.string(from: $0)))" } ?? ""
            return "- \(r.title ?? "")\(due)"
        }
        return lines.isEmpty ? "Ingen åpne påminnelser." : lines.joined(separator: "\n")
    }

    static func add(title: String, due: String?, note: String?) async throws -> String {
        try await access()
        let r = EKReminder(eventStore: store)
        r.title = title
        r.notes = note
        r.calendar = store.defaultCalendarForNewReminders()
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd'T'HH:mm"
        if let due, let d = f.date(from: due) {
            r.dueDateComponents = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: d)
            r.addAlarm(EKAlarm(absoluteDate: d))
        }
        try store.save(r, commit: true)
        return "Påminnelse lagt til."
    }
}
