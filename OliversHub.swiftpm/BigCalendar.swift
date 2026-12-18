import SwiftUI

/// Full månedskalender på forsiden (Mac): avtalene står i rutene, som i Kalender-appen på Mac.
struct BigCalendarCard: View {
    /// Endres når avtalene i appen endres (f.eks. etter at assistenten har laget en), så kalenderen henter på nytt.
    var version: String = ""
    /// Kalles etter at en ny avtale er lagret, så resten av appen oppdateres.
    var onChange: () async -> Void = {}
    @State private var adding: Date? = nil
    @ObservedObject private var colors = DayColorStore.shared
    @State private var labelFor: Date?
    @State private var labelText = ""
    @State private var month = Calendar.current.dateInterval(of: .month, for: .now)!.start
    @State private var selected = Calendar.current.startOfDay(for: .now)
    @State private var events: [HubEvent] = []
    @State private var failed = false
    private let nb = Locale(identifier: "nb_NO")

    private var cal: Calendar {
        var c = Calendar(identifier: .gregorian); c.locale = nb; c.firstWeekday = 2; c.timeZone = .current
        return c
    }

    var body: some View {
        let byDay = Dictionary(grouping: events) { cal.startOfDay(for: $0.start) }
        VStack(spacing: 10) {
            header
            weekdayRow
            Grid(horizontalSpacing: 0, verticalSpacing: 0) {
                ForEach(weeks.indices, id: \.self) { w in
                    GridRow {
                        let wk = weeks[w][3].isoWeek   // torsdag avgjør uka
                        Text("\(wk)")
                            .font(.caption2.weight(.semibold).monospacedDigit())
                            .foregroundStyle(weeks[w].contains { cal.isDateInToday($0) } ? Hub.red : .secondary)
                            .frame(width: 30)
                            .frame(maxHeight: .infinity, alignment: .top)
                            .padding(.top, 10)
                        ForEach(0..<7, id: \.self) { d in
                            cell(weeks[w][d], byDay)
                        }
                    }
                    if w < weeks.count - 1 { Divider().gridCellUnsizedAxes(.horizontal) }
                }
            }
            .clipShape(.rect(cornerRadius: 14))
            if failed { Text("Kunne ikke hente kalenderen.").font(.caption).foregroundStyle(Hub.red) }
            dayDetail(byDay[selected] ?? [])
        }
        .padding(18)
        .glassEffect(.regular, in: .rect(cornerRadius: 28))
        .task(id: "\(month.timeIntervalSince1970)-\(version)") { await load() }
        .dayLabelAlert(labelFor: $labelFor, text: $labelText)
        .sheet(item: Binding(get: { adding.map(NewDay.init) }, set: { adding = $0?.day })) { d in
            NewEventSheet(day: d.day) { await load(); await onChange() }
        }
        .simultaneousGesture(DragGesture(minimumDistance: 50).onEnded { v in
            guard abs(v.translation.width) > abs(v.translation.height) else { return }
            shift(v.translation.width < 0 ? 1 : -1)
        })
    }

    var header: some View {
        HStack(spacing: 14) {
            Image(systemName: "calendar").foregroundStyle(Hub.red)
            Text(month.formatted(.dateTime.month(.wide).year().locale(nb)).capitalized)
                .font(.title2.bold())
            Spacer()
            Button { adding = selected } label: {
                Label("Ny avtale", systemImage: "plus")
            }
            .buttonStyle(.glassProminent)
            .keyboardShortcut("n", modifiers: .command)
            Button("I dag") {
                withAnimation(.snappy) {
                    month = cal.dateInterval(of: .month, for: .now)!.start
                    selected = cal.startOfDay(for: .now)
                }
            }
            .buttonStyle(.glass)
            .keyboardShortcut("t", modifiers: .command)
            Button { shift(-1) } label: {
                Image(systemName: "chevron.left").frame(width: 30, height: 30).contentShape(.rect)
            }
            .buttonStyle(.glass)
            .keyboardShortcut(.leftArrow, modifiers: .command)
            Button { shift(1) } label: {
                Image(systemName: "chevron.right").frame(width: 30, height: 30).contentShape(.rect)
            }
            .buttonStyle(.glass)
            .keyboardShortcut(.rightArrow, modifiers: .command)
        }
        .font(.headline)
        .tint(Hub.red)
    }

    var weekdayRow: some View {
        let symbols = cal.shortStandaloneWeekdaySymbols
        let ordered = Array(symbols[1...] + symbols[..<1])
        return HStack(spacing: 0) {
            Text("Uke").font(.caption2.weight(.semibold)).foregroundStyle(.tertiary).frame(width: 30)
            ForEach(ordered.indices, id: \.self) { i in
                Text(ordered[i].capitalized).font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary).frame(maxWidth: .infinity)
            }
        }
    }

    /// Uker à 7 dager, med dager fra måneden før/etter i grått.
    var weeks: [[Date]] {
        let lead = (cal.component(.weekday, from: month) - cal.firstWeekday + 7) % 7
        let start = cal.date(byAdding: .day, value: -lead, to: month)!
        let count = cal.range(of: .day, in: .month, for: month)!.count
        let total = Int(ceil(Double(lead + count) / 7)) * 7
        let days = (0..<total).map { cal.date(byAdding: .day, value: $0, to: start)! }
        return stride(from: 0, to: days.count, by: 7).map { Array(days[$0..<$0 + 7]) }
    }

    func cell(_ day: Date, _ byDay: [Date: [HubEvent]]) -> some View {
        let inMonth = cal.isDate(day, equalTo: month, toGranularity: .month)
        let isToday = cal.isDateInToday(day)
        let isSel = cal.isDate(day, inSameDayAs: selected)
        let items = (byDay[day] ?? []).sorted { ($0.allDay ? 0 : 1, $0.start) < ($1.allDay ? 0 : 1, $1.start) }
        let mark = colors.mark(for: day)
        let tint = mark.map { DayColors.color($0.color) }
        return Button {
            if isSel { adding = day } else { withAnimation(.snappy) { selected = day } }
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    if let mark, !mark.label.isEmpty {
                        Text(mark.label).font(.caption2.weight(.bold)).foregroundStyle(tint ?? .secondary).lineLimit(1)
                    }
                    Spacer()
                    Text("\(cal.component(.day, from: day))")
                        .font(.callout.weight(isToday ? .bold : .regular))
                        .foregroundStyle(isToday ? .white : inMonth ? .primary : .secondary)
                        .frame(minWidth: 26, minHeight: 26)
                        .background { if isToday { Circle().fill(Hub.red) } }
                }
                ForEach(items.prefix(3)) { e in
                    HStack(spacing: 4) {
                        if e.allDay {
                            Text(e.title).lineLimit(1)
                                .padding(.horizontal, 5).padding(.vertical, 1)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(Hub.red.opacity(0.18), in: .rect(cornerRadius: 4))
                        } else {
                            Circle().fill(Hub.red).frame(width: 6, height: 6)
                            Text(e.title).lineLimit(1)
                            Spacer(minLength: 0)
                            Text(e.start.formatted(date: .omitted, time: .shortened)).foregroundStyle(.secondary)
                        }
                    }
                    .font(.caption2)
                }
                if items.count > 3 {
                    Text("\(items.count - 3) til").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            .padding(6)
            .frame(maxWidth: .infinity, minHeight: 104, alignment: .topLeading)
            .background(isSel ? Hub.red.opacity(0.10) : inMonth ? Hub.tile(0.18) : Color.clear)
            .background { if let tint { tint.opacity(isSel ? 0.30 : 0.20) } }
            .overlay(alignment: .top) { if let tint { tint.frame(height: 3) } }
            .opacity(inMonth ? 1 : 0.55)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .contextMenu { DayColorMenuItems(days: [day], labelFor: $labelFor) }
        .overlay(alignment: .trailing) { Rectangle().fill(.separator).frame(width: 0.5) }
    }

    func dayDetail(_ items: [HubEvent]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(selected.formatted(.dateTime.weekday(.wide).day().month(.wide).locale(nb)).capitalized + " · uke \(selected.isoWeek)")
                    .font(.headline)
                Spacer()
                DayColorButton(day: selected)
            }
            if items.isEmpty {
                Text("Ingen avtaler. Trykk + eller klikk på dagen igjen for å legge inn noe. Høyreklikk på en dag for å gi den en farge.")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            ForEach(items.sorted { $0.start < $1.start }) { e in
                HStack(alignment: .top, spacing: 10) {
                    Capsule().fill(Hub.red).frame(width: 3, height: 32)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(e.title).font(.subheadline.weight(.semibold))
                        Text((e.allDay ? "Hele dagen" : e.start.formatted(date: .omitted, time: .shortened))
                             + (e.place.map { " · \($0)" } ?? ""))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, 4)
    }

    func shift(_ n: Int) {
        withAnimation(.snappy) {
            month = cal.date(byAdding: .month, value: n, to: month)!
            selected = cal.isDate(month, equalTo: .now, toGranularity: .month) ? cal.startOfDay(for: .now) : month
        }
    }

    func load() async {
        guard GoogleAuth.shared.signedIn else { events = []; return }
        let from = cal.date(byAdding: .day, value: -7, to: month)!
        let to = cal.date(byAdding: .day, value: 14, to: cal.date(byAdding: .month, value: 1, to: month)!)!
        do { events = try await GoogleAPI.events(from: from, to: to); failed = false } catch { failed = true }
    }
}

/// Innpakning så valgt dag kan brukes med .sheet(item:)
struct NewDay: Identifiable { let day: Date; var id: Double { day.timeIntervalSince1970 } }
