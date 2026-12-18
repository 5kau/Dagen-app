import SwiftUI
import LinkPresentation
import UniformTypeIdentifiers

/// Ønskeliste: lim inn en produktlenke, så hentes navn, bilde og pris.
struct WishItem: Codable, Identifiable, Equatable {
    var id = UUID()
    var url: String
    var title: String
    var price: Double?
    var currency: String?
    var site: String
    var imageFile: String?
    var added = Date.now
    var bought = false
    var loading = false

    var priceText: String? {
        guard let price else { return nil }
        return price.formatted(.currency(code: currency ?? "NOK").locale(Locale(identifier: "nb_NO")).precision(.fractionLength(0...2)))
    }
}

@MainActor
final class WishStore: ObservableObject {
    static let shared = WishStore()
    @Published private(set) var items: [WishItem] = []
    private let key = "wishlist-v1"

    init() { reload() }

    /// Leser listen på nytt (også etter synk fra den andre enheten). Bilder som mangler her hentes på nytt.
    func reload() {
        if let d = UserDefaults.standard.data(forKey: key),
           let list = try? JSONDecoder().decode([WishItem].self, from: d) {
            items = list.map { var i = $0; i.loading = false; return i }
        }
        for i in items where i.imageFile == nil || image(for: i) == nil {
            Task { await refreshImageOnly(i.id) }
        }
    }

    private func refreshImageOnly(_ id: UUID) async {
        guard let i = items.firstIndex(where: { $0.id == id }), let url = URL(string: items[i].url) else { return }
        let info = await ProductInfo.fetch(url)
        guard let j = items.firstIndex(where: { $0.id == id }),
              let img = info.image, let data = img.downscaled(maxSide: 800).jpegData(compressionQuality: 0.85) else { return }
        let name = "\(id.uuidString).jpg"
        try? data.write(to: Self.folder.appending(path: name))
        if items[j].imageFile != name { items[j].imageFile = name; save() } else { objectWillChange.send() }
    }

    private func save() {
        UserDefaults.standard.set(try? JSONEncoder().encode(items), forKey: key)
    }

    static var folder: URL {
        let u = URL.documentsDirectory.appending(path: "wishlist", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }

    func image(for item: WishItem) -> UIImage? {
        guard let f = item.imageFile else { return nil }
        return UIImage(contentsOfFile: Self.folder.appending(path: f).path)
    }

    /// Legger til en lenke og henter detaljene. Returnerer feilmelding hvis lenken ikke er gyldig.
    @discardableResult
    func add(_ raw: String) -> String? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        // Delt tekst kan inneholde mer enn lenken – plukk ut første URL.
        if let found = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
            .firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
           let r = Range(found.range, in: text) { text = String(text[r]) }
        if !text.lowercased().hasPrefix("http") { text = "https://" + text }
        guard let url = URL(string: text), let host = url.host() else { return "Det ser ikke ut som en lenke." }
        if items.contains(where: { $0.url == url.absoluteString }) { return "Den står allerede på ønskelisten." }
        let item = WishItem(url: url.absoluteString, title: host, site: Self.siteName(host), loading: true)
        items.insert(item, at: 0)
        save()
        Task { await refresh(item.id) }
        return nil
    }

    func remove(_ id: UUID) {
        if let i = items.firstIndex(where: { $0.id == id }) {
            if let f = items[i].imageFile { try? FileManager.default.removeItem(at: Self.folder.appending(path: f)) }
            items.remove(at: i); save()
        }
    }

    func toggleBought(_ id: UUID) {
        if let i = items.firstIndex(where: { $0.id == id }) { items[i].bought.toggle(); save() }
    }

    func refresh(_ id: UUID) async {
        guard let i = items.firstIndex(where: { $0.id == id }), let url = URL(string: items[i].url) else { return }
        items[i].loading = true
        let info = await ProductInfo.fetch(url)
        guard let j = items.firstIndex(where: { $0.id == id }) else { return }
        if let t = info.title, !t.isEmpty { items[j].title = t }
        if let p = info.price { items[j].price = p; items[j].currency = info.currency }
        if let img = info.image, let data = img.downscaled(maxSide: 800).jpegData(compressionQuality: 0.85) {
            let name = "\(id.uuidString).jpg"
            try? data.write(to: Self.folder.appending(path: name))
            items[j].imageFile = name
        }
        items[j].loading = false
        save()
    }

    var total: (Double, String)? {
        let open = items.filter { !$0.bought && $0.price != nil }
        guard !open.isEmpty else { return nil }
        let cur = open.first?.currency ?? "NOK"
        return (open.filter { ($0.currency ?? "NOK") == cur }.compactMap(\.price).reduce(0, +), cur)
    }

    /// Tekst til assistenten.
    var summary: String {
        if items.isEmpty { return "Ønskelisten er tom." }
        return items.map { "- \($0.title)\($0.priceText.map { ", \($0)" } ?? "") (\($0.site))\($0.bought ? " – kjøpt" : "") \($0.url)" }
            .joined(separator: "\n")
    }

    static func siteName(_ host: String) -> String {
        var h = host.lowercased()
        for p in ["www.", "m.", "shop."] where h.hasPrefix(p) { h = String(h.dropFirst(p.count)) }
        return h
    }
}

/// Henter navn og bilde (LinkPresentation) og pris (fra sidens metadata eller JSON-LD).
enum ProductInfo {
    struct Result { var title: String?; var image: UIImage?; var price: Double?; var currency: String? }

    static func fetch(_ url: URL) async -> Result {
        var r = Result()
        // 1) Navn og bilde, slik Meldinger viser lenker.
        if let meta = try? await LPMetadataProvider().startFetchingMetadata(for: url) {
            r.title = meta.title
            if let provider = meta.imageProvider { r.image = await loadImage(provider) }
        }
        // 2) Selve siden: pris, og navn/bilde hvis det manglet.
        var req = URLRequest(url: url)
        req.timeoutInterval = 20
        req.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 26_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Mobile/15E148 Safari/604.1",
                     forHTTPHeaderField: "user-agent")
        req.setValue("nb-NO,nb;q=0.9,en;q=0.8", forHTTPHeaderField: "accept-language")
        guard let data = try? await URLSession.shared.data(for: req).0 else { return r }
        let html = String(decoding: data.prefix(3_000_000), as: UTF8.self)

        if r.title == nil || r.title?.isEmpty == true { r.title = meta(html, ["og:title", "twitter:title"]) }
        if let pc = price(html) { r.price = pc.0; r.currency = pc.1 }
        if r.image == nil, let src = meta(html, ["og:image", "og:image:secure_url", "twitter:image"]),
           let imgURL = URL(string: src, relativeTo: url),
           let d = try? await URLSession.shared.data(from: imgURL).0 { r.image = UIImage(data: d) }
        r.title = r.title.map(clean)
        return r
    }

    private static func loadImage(_ p: NSItemProvider) async -> UIImage? {
        await withCheckedContinuation { c in
            p.loadObject(ofClass: UIImage.self) { obj, _ in c.resume(returning: obj as? UIImage) }
        }
    }

    /// <meta property="og:…" content="…"> i begge rekkefølger.
    static func meta(_ html: String, _ names: [String]) -> String? {
        for n in names {
            let e = NSRegularExpression.escapedPattern(for: n)
            for pat in ["<meta[^>]+(?:property|name|itemprop)=[\"']\(e)[\"'][^>]*content=[\"']([^\"']+)[\"']",
                        "<meta[^>]+content=[\"']([^\"']+)[\"'][^>]*(?:property|name|itemprop)=[\"']\(e)[\"']"] {
                if let v = first(pat, in: html) { return decode(v) }
            }
        }
        return nil
    }

    static func price(_ html: String) -> (Double, String?)? {
        let cur = meta(html, ["product:price:currency", "og:price:currency", "priceCurrency"])
            ?? first("\"priceCurrency\"\\s*:\\s*\"([A-Z]{3})\"", in: html)
        let candidates = [
            meta(html, ["product:price:amount", "og:price:amount", "price"]),
            first("\"price\"\\s*:\\s*\"?([0-9][0-9 .,]*)", in: html),
            first("\"lowPrice\"\\s*:\\s*\"?([0-9][0-9 .,]*)", in: html),
        ]
        for c in candidates.compactMap({ $0 }) {
            if let v = number(c), v > 0 { return (v, cur) }
        }
        return nil
    }

    /// «1 299,00», «1299.00», «1.299,-» → 1299.
    static func number(_ s: String) -> Double? {
        var t = s.replacingOccurrences(of: " ", with: "").replacingOccurrences(of: "\u{00a0}", with: "")
            .replacingOccurrences(of: ",-", with: "")
        t = t.trimmingCharacters(in: CharacterSet(charactersIn: ".,"))
        if let comma = t.lastIndex(of: ","), let dot = t.lastIndex(of: ".") {
            t = comma > dot ? t.replacingOccurrences(of: ".", with: "").replacingOccurrences(of: ",", with: ".")
                            : t.replacingOccurrences(of: ",", with: "")
        } else if let comma = t.lastIndex(of: ",") {
            let decimals = t.distance(from: comma, to: t.endIndex) - 1
            t = decimals == 3 ? t.replacingOccurrences(of: ",", with: "") : t.replacingOccurrences(of: ",", with: ".")
        } else if t.filter({ $0 == "." }).count > 1 {
            t = t.replacingOccurrences(of: ".", with: "")
        }
        return Double(t)
    }

    private static func first(_ pattern: String, in s: String) -> String? {
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let m = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)), m.numberOfRanges > 1,
              let r = Range(m.range(at: 1), in: s) else { return nil }
        return String(s[r])
    }

    private static func decode(_ s: String) -> String {
        s.replacingOccurrences(of: "&amp;", with: "&").replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'").replacingOccurrences(of: "&#x27;", with: "'")
            .replacingOccurrences(of: "&lt;", with: "<").replacingOccurrences(of: "&gt;", with: ">")
    }

    /// Fjerner « | Butikknavn» og lignende hale fra tittelen.
    private static func clean(_ t: String) -> String {
        var s = t.trimmingCharacters(in: .whitespacesAndNewlines)
        for sep in [" | ", " – ", " - "] {
            if let r = s.range(of: sep, options: .backwards), s.distance(from: r.upperBound, to: s.endIndex) < 30 {
                s = String(s[..<r.lowerBound])
            }
        }
        return s
    }
}

// MARK: - Visning

struct WishListCard: View {
    @ObservedObject private var store = WishStore.shared
    @Environment(\.openURL) private var openURL
    @State private var link = ""
    @State private var problem: String?
    @State private var showAll = false
    @State private var showBought = false

    private var visible: [WishItem] {
        let list = store.items.filter { showBought || !$0.bought }
        return showAll ? list : Array(list.prefix(6))
    }

    var body: some View {
        GlassCard(title: "Ønskeliste", symbol: "gift.fill", tint: Hub.pink) {
            Color.clear.frame(height: 0)
                .sensoryFeedback(.success, trigger: store.items.count)
                .sensoryFeedback(.selection, trigger: store.items.filter(\.bought).count)
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    TextField("Lim inn lenke til et produkt", text: $link)
                        .textFieldStyle(.plain)
                        .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                        .padding(.horizontal, 14).padding(.vertical, 10)
                        .glassEffect(.regular, in: .capsule)
                        .onSubmit(addLink)
                    if link.isEmpty {
                        PasteButton(payloadType: String.self) { strings in
                            if let s = strings.first { Task { @MainActor in add(s) } }
                        }
                        .labelStyle(.iconOnly).buttonBorderShape(.circle).tint(Hub.pink)
                    } else {
                        Button(action: addLink) {
                            Image(systemName: "plus").font(.headline).foregroundStyle(.white)
                                .frame(width: 38, height: 38).background(Hub.pink, in: .circle)
                        }
                    }
                }
                if let problem { Text(problem).font(.caption).foregroundStyle(Hub.red) }

                if store.items.isEmpty {
                    Text("Kopier lenken til noe du ønsker deg (fra Safari eller en nettbutikk-app) og lim den inn her. Navn, bilde og pris hentes automatisk.")
                        .font(.subheadline).foregroundStyle(.secondary)
                } else {
                    if let t = store.total {
                        Text("Til sammen \(t.0.formatted(.currency(code: t.1).locale(Locale(identifier: "nb_NO")).precision(.fractionLength(0))))")
                            .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    }
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                        ForEach(visible) { item in tile(item) }
                    }
                    HStack {
                        if store.items.filter({ showBought || !$0.bought }).count > 6 {
                            Button(showAll ? "Vis færre" : "Vis alle") { withAnimation(.snappy) { showAll.toggle() } }
                        }
                        Spacer()
                        if store.items.contains(where: \.bought) {
                            Button(showBought ? "Skjul kjøpte" : "Vis kjøpte") { withAnimation(.snappy) { showBought.toggle() } }
                        }
                    }
                    .font(.subheadline.weight(.semibold)).foregroundStyle(Hub.pink)
                }
            }
        }
    }

    func addLink() { add(link) }

    func add(_ s: String) {
        problem = store.add(s)
        if problem == nil { link = "" }
    }

    func tile(_ item: WishItem) -> some View {
        Button {
            if let u = URL(string: item.url) { openURL(u) }
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                ZStack {
                    Rectangle().fill(Hub.tile(0.7))
                    if let img = store.image(for: item) {
                        Image(uiImage: img).resizable().scaledToFit().padding(6)
                    } else if item.loading {
                        ProgressView()
                    } else {
                        Image(systemName: "gift").font(.largeTitle).foregroundStyle(Hub.pink.opacity(0.5))
                    }
                }
                .frame(height: 130)
                .clipShape(.rect(cornerRadius: 14))
                .overlay(alignment: .topTrailing) {
                    if item.bought {
                        Image(systemName: "checkmark.circle.fill").font(.title3)
                            .symbolRenderingMode(.palette).foregroundStyle(.white, .green).padding(6)
                    }
                }
                Text(item.loading && item.title == item.site ? "Henter …" : item.title)
                    .font(.subheadline.weight(.semibold)).lineLimit(2)
                    .multilineTextAlignment(.leading).foregroundStyle(.primary)
                HStack(spacing: 4) {
                    if let p = item.priceText { Text(p).font(.subheadline.weight(.bold)).foregroundStyle(Hub.pink) }
                    Spacer(minLength: 0)
                    Text(item.site).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            .opacity(item.bought ? 0.55 : 1)
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button { store.toggleBought(item.id) } label: {
                Label(item.bought ? "Ikke kjøpt likevel" : "Merk som kjøpt", systemImage: "checkmark.circle")
            }
            Button { Task { await store.refresh(item.id) } } label: { Label("Hent på nytt", systemImage: "arrow.clockwise") }
            if let u = URL(string: item.url) { ShareLink(item: u) { Label("Del", systemImage: "square.and.arrow.up") } }
            Button(role: .destructive) { withAnimation { store.remove(item.id) } } label: { Label("Fjern", systemImage: "trash") }
        }
    }
}
