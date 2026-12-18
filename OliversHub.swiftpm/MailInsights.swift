import SwiftUI
import UserNotifications

/// Henter en JSON-liste ut av et svar fra assistenten.
enum JSONExtract {
    static func array<T: Decodable>(_ text: String, as: T.Type) -> [T]? {
        guard let a = text.firstIndex(of: "["), let b = text.lastIndex(of: "]"), a < b else { return nil }
        return try? JSONDecoder().decode([T].self, from: Data(text[a...b].utf8))
    }
    static func mailTools() -> [ClaudeClient.Tool] {
        AssistantTools.all.filter { ["sok_epost", "les_epost"].contains($0.name) }
    }
}

// MARK: - Pakker

struct Shipment: Codable, Identifiable, Equatable {
    var carrier: String
    var number: String
    var sender: String?
    var status: String?
    var pickup: String?
    var code: String?
    var updated: String?
    var ready: Bool?
    var delivered: Bool?
    var link: String?
    /// Status kommer direkte fra Bring sitt sporings-API.
    var bring: Bool?
    /// Lagt til for hånd av Oliver.
    var manual: Bool?
    var id: String { carrier + number }

    var trackingURL: URL? {
        if let l = link, let u = URL(string: l), u.scheme == "https" { return u }
        let n = number.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? number
        let c = carrier.lowercased()
        let s: String
        if c.contains("posten") { s = "https://sporing.posten.no/sporing/\(n)" }
        else if c.contains("bring") { s = "https://sporing.bring.no/sporing/\(n)" }
        else if c.contains("postnord") { s = "https://tracking.postnord.com/no/?id=\(n)" }
        else if c.contains("dhl") { s = "https://www.dhl.com/no-no/home/tracking.html?tracking-id=\(n)" }
        else if c.contains("ups") { s = "https://www.ups.com/track?tracknum=\(n)" }
        else if c.contains("fedex") { s = "https://www.fedex.com/fedextrack/?trknbr=\(n)" }
        else { s = "https://parcelsapp.com/en/tracking/\(n)" }
        return URL(string: s)
    }
}

@MainActor
final class PackageStore: ObservableObject {
    static let shared = PackageStore()
    @Published var items: [Shipment] = {
        (UserDefaults.standard.data(forKey: "packages-v1")).flatMap { try? JSONDecoder().decode([Shipment].self, from: $0) } ?? []
    }()
    @Published var busy = false
    @Published var error: String?
    @Published var updatedAt = UserDefaults.standard.object(forKey: "packages-at") as? Date

    func autoRefresh() async {
        guard !busy, GoogleAuth.shared.signedIn, Keychain.get(ClaudeClient.keyName) != nil else { return }
        if let t = updatedAt, Date.now.timeIntervalSince(t) < 3 * 3600 {
            let b = UserDefaults.standard.object(forKey: "packages-bring-at") as? Date ?? .distantPast
            if Date.now.timeIntervalSince(b) > 20 * 60 { await refreshBring() }
            return
        }
        await refresh()
    }

    func refresh() async {
        busy = true; error = nil
        defer { busy = false }
        let today = GoalStore.key(.now)
        let prompt = """
        Finn pakkene mine som er på vei, klare til henting eller levert de siste 3 dagene. I dag er \(today).
        Bruk sok_epost med disse søkene, og les_epost på de som ser ut som forsendelser:
        1. newer_than:21d (sporing OR sendingsnummer OR sporingsnummer OR "tracking number" OR hentekode OR "klar til henting" OR "kan hentes" OR utlevering OR "på vei")
        2. newer_than:21d from:(posten.no OR bring.com OR bring.no OR postnord OR helthjem OR instabox OR budbee OR porterbuddy OR dhl OR ups OR fedex)
        Slå sammen e-poster om samme sending og bruk den nyeste statusen. Ta ikke med sendinger levert for mer enn 3 dager siden.
        Svar KUN med en JSON-liste, ingen annen tekst, med objekter som har disse feltene:
        {"carrier": "Posten/Bring/PostNord/Helthjem/…", "number": "sporingsnummer", "sender": "butikk eller avsender",
         "status": "kort status på norsk", "pickup": "hentested eller tom", "code": "hentekode eller tom",
         "updated": "yyyy-MM-dd for siste status", "ready": true hvis klar til henting, "delivered": true hvis levert/hentet,
         "link": "sporingslenke fra e-posten (https) eller tom"}
        Er det ingen pakker, svar [].
        """
        do {
            let reply = try await ClaudeClient(model: .haiku, effort: "medium").run(history: [.init(role: "user", content: prompt)], tools: JSONExtract.mailTools(),
                                                     confirm: { _ in false }, status: { _ in })
            guard let list = JSONExtract.array(reply, as: Shipment.self) else { error = "Klarte ikke å lese svaret. Prøv igjen."; return }
            let before = Set(items.filter { $0.ready == true }.map(\.id))
            let found = Set(list.map { $0.number.uppercased() })
            let manual = manualItems.filter { !found.contains($0.number.uppercased()) }
            items = (list + manual).sorted { ($0.ready == true ? 0 : $0.delivered == true ? 2 : 1, $1.updated ?? "") < ($1.ready == true ? 0 : $1.delivered == true ? 2 : 1, $0.updated ?? "") }
            updatedAt = .now
            UserDefaults.standard.set(try? JSONEncoder().encode(items), forKey: "packages-v1")
            UserDefaults.standard.set(updatedAt, forKey: "packages-at")
            for s in items where s.ready == true && !before.contains(s.id) { await notifyReady(s) }
            await refreshBring()
        } catch {
            self.error = error.localizedDescription
        }
    }

    func notifyReady(_ s: Shipment) async {
        let c = UNMutableNotificationContent()
        c.title = "📦 Pakke kan hentes"
        c.body = [s.sender, s.pickup.map { "på \($0)" }, s.code.flatMap { $0.isEmpty ? nil : "kode \($0)" }]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
        c.sound = .default
        try? await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "pkg-\(s.id)", content: c, trigger: nil))
    }
}

struct PackagesCard: View {
    @ObservedObject private var store = PackageStore.shared
    @Environment(\.openURL) private var openURL
    @State private var number = ""
    @State private var adding = false

    var body: some View {
        GlassCard(title: "Pakker", symbol: "shippingbox.fill", tint: .brown) {
            if adding {
                HStack(spacing: 8) {
                    TextField("Sporingsnummer fra Posten/Bring", text: $number)
                        .textFieldStyle(.plain).textInputAutocapitalization(.characters).autocorrectionDisabled()
                        .padding(.horizontal, 14).padding(.vertical, 10)
                        .glassEffect(.regular, in: .capsule)
                        .onSubmit(addNumber)
                    Button(action: addNumber) {
                        Image(systemName: "plus").font(.headline).foregroundStyle(.white)
                            .frame(width: 38, height: 38).background(.brown, in: .circle)
                    }.disabled(number.count < 8)
                }
                if !BringAPI.configured {
                    Text("Legg inn Mybring-bruker og API-nøkkel i ⚙︎ for å hente status fra Bring.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            if store.items.isEmpty && !store.busy {
                Text(store.updatedAt == nil ? "Trykk «Oppdater» for å finne pakker i e-posten din." : "Ingen pakker på vei.")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            ForEach(store.items) { s in
                Button { if let u = s.trackingURL { openURL(u) } } label: { row(s) }.buttonStyle(.plain)
                    .contextMenu {
                        Button { UIPasteboard.general.string = s.number } label: { Label("Kopier sporingsnummer", systemImage: "doc.on.doc") }
                        Button(role: .destructive) { withAnimation { store.removeShipment(s.id) } } label: { Label("Fjern", systemImage: "trash") }
                    }
            }
            Button { withAnimation(.snappy) { adding.toggle() } } label: {
                Label(adding ? "Lukk" : "Legg til sporingsnummer", systemImage: adding ? "xmark" : "plus")
            }
            .font(.caption.weight(.semibold)).foregroundStyle(.brown)
            footer(busy: store.busy, busyText: "Ser etter pakker i e-posten …", updated: store.updatedAt, error: store.error, tint: .brown) {
                Task { await store.refresh() }
            }
        }
        .task { await store.autoRefresh() }
    }

    func row(_ s: Shipment) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: s.ready == true ? "shippingbox.and.arrow.backward.fill" : s.delivered == true ? "checkmark.circle.fill" : "truck.box.fill")
                .font(.title3).frame(width: 28)
                .foregroundStyle(s.ready == true ? .green : s.delivered == true ? .secondary : .brown)
            VStack(alignment: .leading, spacing: 2) {
                Text(s.sender?.isEmpty == false ? s.sender! : s.carrier).font(.subheadline.weight(.semibold))
                Text(s.status ?? "").font(.caption).foregroundStyle(s.ready == true ? .green : .secondary)
                if s.ready == true, let p = s.pickup, !p.isEmpty {
                    Text(p + ((s.code ?? "").isEmpty ? "" : " · kode \(s.code!)")).font(.caption.weight(.semibold))
                }
                HStack(spacing: 4) {
                    Text("\(s.carrier) · \(s.number)")
                    if s.bring == true { Image(systemName: "dot.radiowaves.left.and.right").help("Direkte fra Bring") }
                }.font(.caption2).foregroundStyle(.tertiary)
            }
            Spacer()
            Image(systemName: "arrow.up.right").font(.caption).foregroundStyle(.tertiary)
        }
        .contentShape(.rect)
    }
}

/// Felles bunnlinje: oppdater-knapp, «oppdatert kl.» og feil.
@ViewBuilder func footer(busy: Bool, busyText: String, updated: Date?, error: String?, tint: Color, refresh: @escaping () -> Void) -> some View {
    if let error { Text(error).font(.caption).foregroundStyle(Hub.red) }
    HStack {
        if busy { ProgressView(); Text(busyText).font(.caption).foregroundStyle(.secondary) }
        else if let updated {
            Text("Oppdatert " + updated.formatted(.relative(presentation: .named).locale(Locale(identifier: "nb_NO"))))
                .font(.caption).foregroundStyle(.secondary)
        }
        Spacer()
        Button(action: refresh) { Label("Oppdater", systemImage: "arrow.clockwise") }
            .font(.subheadline.weight(.semibold)).foregroundStyle(tint).disabled(busy)
    }
}

// MARK: - Abonnementer

struct Subscription: Codable, Identifiable, Equatable {
    var name: String
    var price: Double
    var currency: String?
    var period: String?     // "måned", "år", "uke"
    var next: String?       // yyyy-MM-dd
    var last: String?       // yyyy-MM-dd
    var manage: String?
    var manual: Bool?
    var id: String { name }

    var perMonth: Double {
        switch (period ?? "måned").lowercased() {
        case let p where p.hasPrefix("år"): return price / 12
        case let p where p.hasPrefix("uke"): return price * 52 / 12
        case let p where p.hasPrefix("kvartal"): return price / 3
        default: return price
        }
    }
    var nextDate: Date? { next.flatMap { Self.fmt.date(from: $0) } }
    static let fmt: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; f.locale = Locale(identifier: "en_US_POSIX"); return f
    }()
}

@MainActor
final class SubscriptionStore: ObservableObject {
    static let shared = SubscriptionStore()
    @Published var items: [Subscription] = {
        (UserDefaults.standard.data(forKey: "subs-link-v1")).flatMap { try? JSONDecoder().decode([Subscription].self, from: $0) } ?? []
    }()
    @Published var busy = false
    @Published var error: String?
    @Published var updatedAt = UserDefaults.standard.object(forKey: "subs-link-at") as? Date

    /// Abonnementer Oliver har lagt inn selv (lagres på telefonen).
    @Published var manual: [Subscription] = {
        if let d = UserDefaults.standard.data(forKey: "subs-manual-v1"),
           let m = try? JSONDecoder().decode([Subscription].self, from: d) { return m }
        // Første gang: de Oliver ba om (App Store-kvitteringene kunne ikke leses).
        return [Subscription(name: "Dropbox", price: 129, currency: "NOK", period: "måned", manual: true),
                Subscription(name: "iCloud+", price: 39, currency: "NOK", period: "måned", manual: true),
                Subscription(name: "Snapchat", price: 44, currency: "NOK", period: "måned", manual: true)]
    }() {
        didSet { UserDefaults.standard.set(try? JSONEncoder().encode(manual), forKey: "subs-manual-v1") }
    }

    /// Etter synk fra den andre enheten.
    func reloadManual() {
        if let d = UserDefaults.standard.data(forKey: "subs-manual-v1"),
           let m = try? JSONDecoder().decode([Subscription].self, from: d), m != manual { manual = m }
    }

    /// Alt samlet: dine egne først vinner over funn med samme navn.
    var all: [Subscription] {
        let mine = Set(manual.map { $0.name.lowercased() })
        return (manual + items.filter { !mine.contains($0.name.lowercased()) })
            .sorted { ($0.nextDate ?? .distantFuture, $0.name) < ($1.nextDate ?? .distantFuture, $1.name) }
    }

    var monthly: Double { all.reduce(0) { $0 + $1.perMonth } }

    func save(_ s: Subscription, replacing old: Subscription?) {
        var s = s; s.manual = true
        if let old, let i = manual.firstIndex(where: { $0.name == old.name }) { manual[i] = s } else { manual.append(s) }
        Task { await scheduleRenewals() }
    }
    func remove(_ s: Subscription) {
        manual.removeAll { $0.name == s.name }
        items.removeAll { $0.name == s.name }
        UserDefaults.standard.set(try? JSONEncoder().encode(items), forKey: "subs-link-v1")
        Task { await scheduleRenewals() }
    }

    func autoRefresh() async {
        guard !busy, GoogleAuth.shared.signedIn, Keychain.get(ClaudeClient.keyName) != nil else { return }
        if let t = updatedAt, Date.now.timeIntervalSince(t) < 7 * 86400 { return }
        await refresh()
    }

    func refresh() async {
        busy = true; error = nil
        defer { busy = false }
        let prompt = """
        Lag en oversikt over abonnementene mine ut fra kvitteringer fra Link (link.com), Stripe og Apple (App Store-kvitteringer). I dag er \(GoalStore.key(.now)).
        Søket er allerede begrenset til e-post fra Link, Stripe og Apple. Apple-kvitteringer kan ha flere apper i samme e-post: list hvert abonnement for seg, og ta ikke med engangskjøp. Bruk sok_epost med f.eks.:
        1. newer_than:13m
        2. newer_than:13m (receipt OR kvittering OR subscription OR abonnement OR renews OR fornyes)
        og les_epost der beløp, periode eller tjeneste er uklart.
        Ta bare med faste trekk (abonnementer) som fortsatt ser aktive ut: siste trekk innenfor én periode + 15 dager,
        og ingen e-post om oppsigelse. Bruk nyeste pris. Anslå neste fornyelse fra siste trekk + periode hvis datoen ikke står.
        Svar KUN med en JSON-liste, ingen annen tekst, med objekter:
        {"name": "tjenesten/butikken det betales til", "price": tall, "currency": "NOK", "period": "måned/år/uke/kvartal",
         "next": "yyyy-MM-dd", "last": "yyyy-MM-dd", "manage": "https-lenke for å administrere fra kvitteringen, eller tom"}
        Finner du ingen, svar [].
        """
        // Bare e-post fra Link, Stripe og Apple: søket låses til disse avsenderne.
        let tools: [ClaudeClient.Tool] = [
            .init(name: "sok_epost",
                  description: "Søker i kvitteringer fra Link, Stripe og Apple/App Store (avsender er allerede filtrert). Gmail-søkesyntaks.",
                  schema: ["type": "object", "properties": ["sok": ["type": "string"]], "required": ["sok"]]) {
                try await GoogleAPI.searchMail("from:(link.com OR stripe.com OR email.apple.com) " + ($0["sok"] as? String ?? ""))
            },
            .init(name: "les_epost",
                  description: "Leser en kvittering med id fra sok_epost.",
                  schema: ["type": "object", "properties": ["id": ["type": "string"]], "required": ["id"]]) {
                try await GoogleAPI.readMail(id: $0["id"] as? String ?? "")
            },
        ]
        do {
            let reply = try await ClaudeClient(model: .haiku, effort: "medium").run(history: [.init(role: "user", content: prompt)], tools: tools,
                                                     confirm: { _ in false }, status: { _ in })
            guard let list = JSONExtract.array(reply, as: Subscription.self) else { error = "Klarte ikke å lese svaret. Prøv igjen."; return }
            items = list.sorted { ($0.nextDate ?? .distantFuture) < ($1.nextDate ?? .distantFuture) }
            updatedAt = .now
            UserDefaults.standard.set(try? JSONEncoder().encode(items), forKey: "subs-link-v1")
            UserDefaults.standard.set(updatedAt, forKey: "subs-link-at")
            await scheduleRenewals()
        } catch {
            self.error = error.localizedDescription
        }
    }

    /// Varsel kl. 10 to dager før hver fornyelse.
    func scheduleRenewals() async {
        let center = UNUserNotificationCenter.current()
        let old = await center.pendingNotificationRequests().map(\.identifier).filter { $0.hasPrefix("sub-") }
        center.removePendingNotificationRequests(withIdentifiers: old)
        let cal = Calendar.current
        for s in all {
            guard let n = s.nextDate, let day = cal.date(byAdding: .day, value: -2, to: n),
                  let fire = cal.date(bySettingHour: 10, minute: 0, second: 0, of: day), fire > .now else { continue }
            let c = UNMutableNotificationContent()
            c.title = "💳 \(s.name) fornyes i overmorgen"
            c.body = "\(Self.money(s.price, s.currency)) per \(s.period ?? "måned"). Vil du beholde den?"
            c.sound = .default
            let comps = cal.dateComponents([.year, .month, .day, .hour, .minute], from: fire)
            try? await center.add(UNNotificationRequest(identifier: "sub-\(s.name)", content: c,
                                                        trigger: UNCalendarNotificationTrigger(dateMatching: comps, repeats: false)))
        }
    }

    static func money(_ v: Double, _ cur: String?) -> String {
        let c = (cur ?? "NOK").uppercased()
        if c == "NOK" { return "\(Int(v.rounded())) kr" }
        return v.formatted(.currency(code: c).locale(Locale(identifier: "nb_NO")))
    }
}

struct SubscriptionsCard: View {
    @ObservedObject private var store = SubscriptionStore.shared
    @Environment(\.openURL) private var openURL
    @State private var editing: SubEdit?

    struct SubEdit: Identifiable { let old: Subscription?; var id: String { old?.name ?? "ny" } }

    var body: some View {
        GlassCard(title: "Abonnementer", symbol: "creditcard.fill", tint: .green) {
            if !store.all.isEmpty {
                HStack(alignment: .firstTextBaseline) {
                    Text("≈ \(Int(store.monthly.rounded())) kr").font(.title2.bold())
                    Text("per måned · \(store.all.count) aktive").font(.subheadline).foregroundStyle(.secondary)
                }
                Text("≈ \(Int((store.monthly * 12).rounded())) kr i året").font(.caption).foregroundStyle(.secondary)
            } else if !store.busy {
                Text("Trykk «Oppdater» for å hente fra kvitteringer, eller legg til selv med +.")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            ForEach(store.all) { s in
                HStack(spacing: 12) {
                    Text(String(s.name.prefix(1)).uppercased())
                        .font(.headline).foregroundStyle(.white)
                        .frame(width: 32, height: 32).background(.green.gradient, in: .rect(cornerRadius: 8))
                    VStack(alignment: .leading, spacing: 1) {
                        Text(s.name).font(.subheadline.weight(.semibold))
                        if let n = s.nextDate {
                            Text("Fornyes " + n.formatted(.dateTime.day().month(.wide).locale(Locale(identifier: "nb_NO"))))
                                .font(.caption).foregroundStyle(n.timeIntervalSinceNow < 3 * 86400 ? .orange : .secondary)
                        } else if s.manual == true {
                            Text("Lagt inn av deg").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: 1) {
                        Text(SubscriptionStore.money(s.price, s.currency)).font(.subheadline.weight(.semibold))
                        Text("per \(s.period ?? "måned")").font(.caption2).foregroundStyle(.secondary)
                    }
                }
                .contentShape(.rect)
                .onTapGesture { editing = SubEdit(old: s) }
                .contextMenu {
                    Button("Endre", systemImage: "pencil") { editing = SubEdit(old: s) }
                    if let m = s.manage, let u = URL(string: m), u.scheme == "https" {
                        Button("Administrer", systemImage: "arrow.up.right") { openURL(u) }
                    }
                    Button("Fjern", systemImage: "trash", role: .destructive) { withAnimation { store.remove(s) } }
                }
            }
            HStack {
                Button { editing = SubEdit(old: nil) } label: { Label("Legg til", systemImage: "plus") }
                    .buttonStyle(.glass)
                Button {
                    if let u = URL(string: "https://apps.apple.com/account/subscriptions") { openURL(u) }
                } label: { Label("App Store", systemImage: "apple.logo") }
                    .buttonStyle(.glass)
            }
            footer(busy: store.busy, busyText: "Leser kvitteringer fra Link, Stripe og App Store …", updated: store.updatedAt, error: store.error, tint: .green) {
                Task { await store.refresh() }
            }
        }
        .task { await store.autoRefresh() }
        .sheet(item: $editing) { e in SubscriptionEditor(old: e.old) }
    }
}

struct SubscriptionEditor: View {
    let old: Subscription?
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var price = ""
    @State private var period = "måned"
    @State private var hasNext = false
    @State private var next = Date.now

    var body: some View {
        NavigationStack {
            Form {
                TextField("Navn, f.eks. Netflix", text: $name)
                TextField("Pris i kr", text: $price).keyboardType(.decimalPad)
                Picker("Periode", selection: $period) {
                    ForEach(["uke", "måned", "kvartal", "år"], id: \.self) { Text("per \($0)").tag($0) }
                }
                Toggle("Kjent fornyelsesdato", isOn: $hasNext)
                if hasNext { DatePicker("Fornyes", selection: $next, displayedComponents: .date) }
                if old != nil {
                    Button("Fjern abonnementet", role: .destructive) {
                        if let old { SubscriptionStore.shared.remove(old) }
                        dismiss()
                    }
                }
            }
            .navigationTitle(old == nil ? "Nytt abonnement" : "Endre")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Avbryt") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Lagre") {
                        let p = Double(price.replacingOccurrences(of: ",", with: ".")) ?? 0
                        let s = Subscription(name: name.trimmingCharacters(in: .whitespaces), price: p, currency: "NOK", period: period,
                                             next: hasNext ? Subscription.fmt.string(from: next) : nil, last: old?.last,
                                             manage: old?.manage, manual: true)
                        SubscriptionStore.shared.save(s, replacing: old)
                        dismiss()
                    }
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty || Double(price.replacingOccurrences(of: ",", with: ".")) == nil)
                }
            }
            .onAppear {
                guard let o = old else { return }
                name = o.name
                price = o.price == o.price.rounded() ? String(Int(o.price)) : String(o.price)
                period = o.period ?? "måned"
                if let d = o.nextDate { hasNext = true; next = d }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

extension PackagesCard {
    func addNumber() {
        let n = number
        number = ""
        Task { await PackageStore.shared.addManual(n) }
    }
}
