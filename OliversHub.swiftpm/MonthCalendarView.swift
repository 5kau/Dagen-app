import SwiftUI

/// Månedsvisning i Apple Kalender-stil.
struct MonthCalendarView: View {
    @State private var month = Calendar.current.dateInterval(of: .month, for: .now)!.start
    @State private var selected = Calendar.current.startOfDay(for: .now)
    @State private var events: [HubEvent] = []
    @State private var failed = false
    @ObservedObject private var colors = DayColorStore.shared
    @State private var labelFor: Date?
    @State private var labelText = ""
    private let nb = Locale(identifier: "nb_NO")

    private var cal: Calendar {
        var c = Calendar(identifier: .gregorian); c.locale = nb; c.firstWeekday = 2; c.timeZone = .current
        return c
    }

    var body: some View {
        ZStack {
            HubBackground()
            ScrollView {
                VStack(spacing: 16) {
                    VStack(spacing: 12) {
                        header
                        weekdayRow
                        grid
                    }
                    .padding(16)
                    .glassEffect(.regular, in: .rect(cornerRadius: 28))

                    dayList
                }
                .padding(16)
            }
        }
        .dayLabelAlert(labelFor: $labelFor, text: $labelText)
        .navigationTitle(month.formatted(.dateTime.year().locale(nb)))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("I dag") {
                    withAnimation(.snappy) {
                        month = cal.dateInterval(of: .month, for: .now)!.start
                        selected = cal.startOfDay(for: .now)
                    }
                }
            }
        }
        .task(id: month) { await load() }
        .gesture(DragGesture(minimumDistance: 40).onEnded { v in
            if v.translation.width < -40 { shift(1) } else if v.translation.width > 40 { shift(-1) }
        })
    }

    var header: some View {
        HStack {
            Text(month.formatted(.dateTime.month(.wide).locale(nb)).capitalized)
                .font(.title2.bold()).foregroundStyle(Hub.red)
            Spacer()
            Button { shift(-1) } label: { Image(systemName: "chevron.left") }
            Button { shift(1) } label: { Image(systemName: "chevron.right") }.padding(.leading, 18)
        }
        .font(.headline)
        .tint(Hub.red)
    }

    var weekdayRow: some View {
        let symbols = cal.veryShortStandaloneWeekdaySymbols
        let ordered = Array(symbols[1...] + symbols[..<1])   // mandag først
        return HStack(spacing: 0) {
            Text("UKE").font(.system(size: 9, weight: .semibold)).foregroundStyle(.tertiary).frame(width: 26)
            ForEach(ordered.indices, id: \.self) { i in
                Text(ordered[i].uppercased()).font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary).frame(maxWidth: .infinity)
            }
        }
    }

    var cells: [Date?] {
        let first = month
        let count = cal.range(of: .day, in: .month, for: first)!.count
        let lead = (cal.component(.weekday, from: first) - cal.firstWeekday + 7) % 7
        var out: [Date?] = Array(repeating: nil, count: lead)
        for d in 0..<count { out.append(cal.date(byAdding: .day, value: d, to: first)) }
        while out.count % 7 != 0 { out.append(nil) }
        return out
    }

    var grid: some View {
        let byDay = Dictionary(grouping: events) { cal.startOfDay(for: $0.start) }
        let all = cells
        return LazyVGrid(columns: [GridItem(.fixed(26), spacing: 0)] + Array(repeating: GridItem(.flexible(), spacing: 0), count: 7), spacing: 6) {
            ForEach(Array(rowsWithWeek(all).enumerated()), id: \.offset) { _, item in
                if case .week(let n, let current) = item {
                    Text("\(n)").font(.caption2.weight(.semibold).monospacedDigit())
                        .foregroundStyle(current ? Hub.red : .secondary)
                        .frame(height: 44, alignment: .top).padding(.top, 10)
                } else if case .day(let day?) = item {
                    let isSel = cal.isDate(day, inSameDayAs: selected)
                    let isToday = cal.isDateInToday(day)
                    let tint = colors.mark(for: day).map { DayColors.color($0.color) }
                    Button { withAnimation(.snappy) { selected = day } } label: {
                        VStack(spacing: 3) {
                            Text("\(cal.component(.day, from: day))")
                                .font(.body.weight(isToday || isSel ? .semibold : .regular))
                                .foregroundStyle(isSel ? .white : isToday ? Hub.red : .primary)
                                .frame(width: 36, height: 36)
                                .background {
                                    if isSel { Circle().fill(isToday ? Hub.red : (tint ?? Color.primary)) }
                                    else if let tint { Circle().fill(tint.opacity(0.28)) }
                                }
                            Circle().fill((byDay[day]?.isEmpty == false) ? Color.secondary : .clear)
                                .frame(width: 5, height: 5)
                        }
                        .frame(maxWidth: .infinity)
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .contextMenu { DayColorMenuItems(days: [day], labelFor: $labelFor) }
                } else {
                    Color.clear.frame(height: 44)
                }
            }
        }
    }

    enum GridItemKind { case week(Int, Bool), day(Date?) }

    /// Setter inn ukenummer først i hver rad på sju dager.
    func rowsWithWeek(_ all: [Date?]) -> [GridItemKind] {
        var out: [GridItemKind] = []
        for start in stride(from: 0, to: all.count, by: 7) {
            let row = Array(all[start..<min(start + 7, all.count)])
            let ref = row.compactMap { $0 }.first ?? month
            let current = row.contains { $0.map { cal.isDateInToday($0) } ?? false }
            // ISO-uke for raden: torsdagen i uka (eller første kjente dag)
            let thursday = cal.date(byAdding: .day, value: 3 - ((cal.component(.weekday, from: ref) + 5) % 7), to: ref) ?? ref
            out.append(.week(thursday.isoWeek, current))
            out += row.map { .day($0) }
        }
        return out
    }

    var dayList: some View {
        let items = events.filter { cal.isDate($0.start, inSameDayAs: selected) }.sorted { $0.start < $1.start }
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(selected.formatted(.dateTime.weekday(.wide).day().month(.wide).locale(nb)).capitalized + " · uke \(selected.isoWeek)")
                    .font(.headline)
                Spacer()
                DayColorButton(day: selected)
            }
            if let m = colors.mark(for: selected), !m.label.isEmpty {
                Label(m.label, systemImage: "tag.fill").font(.subheadline.weight(.semibold))
                    .foregroundStyle(DayColors.color(m.color))
            }
            if failed { Text("Kunne ikke hente kalenderen.").font(.caption).foregroundStyle(Hub.red) }
            if items.isEmpty {
                Text("Ingen avtaler").font(.subheadline).foregroundStyle(.secondary)
            }
            ForEach(items) { e in
                HStack(alignment: .top, spacing: 10) {
                    Capsule().fill(Hub.red).frame(width: 3, height: 36)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(e.title).font(.subheadline.weight(.semibold))
                        Text(e.allDay ? "Hele dagen" : e.start.formatted(date: .omitted, time: .shortened))
                            .font(.caption).foregroundStyle(.secondary)
                        if let p = e.place, !p.isEmpty {
                            Text(p).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                    Spacer()
                }
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassEffect(.regular, in: .rect(cornerRadius: 28))
    }

    func shift(_ n: Int) {
        withAnimation(.snappy) {
            month = cal.date(byAdding: .month, value: n, to: month)!
            selected = cal.isDate(month, equalTo: .now, toGranularity: .month) ? cal.startOfDay(for: .now) : month
        }
    }

    func load() async {
        guard GoogleAuth.shared.signedIn else { events = []; return }
        // ta med litt ekstra i hver ende for heldagsavtaler
        let from = cal.date(byAdding: .day, value: -1, to: month)!
        let to = cal.date(byAdding: .month, value: 1, to: month)!
        do { events = try await GoogleAPI.events(from: from, to: to); failed = false } catch { failed = true }
    }
}
