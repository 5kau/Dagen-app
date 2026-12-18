import SwiftUI
import CryptoKit
import UserNotifications

/// Holder iPhone og Mac i takt via én fil i Olivers Dropbox: /Dagen/sync.json.
/// Hver nøkkel synkes for seg: den som er endret lokalt siden sist sendes opp, ellers hentes den nyeste fra Dropbox.
@MainActor
final class SyncEngine: ObservableObject {
    static let shared = SyncEngine()
    static let path = "/Dagen/sync.json"
    /// UserDefaults-nøkler som deles mellom enhetene.
    static let keys = ["wishlist-v1", "goals-v1", "assistant-memory-v1", "subs-manual-v1",
                       "packages-manual-v1", "hub-chat-v1", "shelf-v1", "daycolors-v1"]

    @Published private(set) var lastSync = UserDefaults.standard.object(forKey: "sync-at") as? Date
    @Published private(set) var error: String?
    @Published private(set) var busy = false
    private var lastHashes: [String: String] = UserDefaults.standard.dictionary(forKey: "sync-hashes") as? [String: String] ?? [:]
    private var timer: Task<Void, Never>?

    static var deviceName: String {
        if ProcessInfo.processInfo.isiOSAppOnMac { return "Mac" }
        return UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone"
    }

    /// Synker hvert 20. sekund mens appen er åpen, så endringer dukker opp på den andre enheten nesten med en gang.
    func start() {
        guard timer == nil else { return }
        timer = Task { [weak self] in
            while !Task.isCancelled {
                await self?.sync()
                try? await Task.sleep(for: .seconds(20))
            }
        }
    }
    func stop() { timer?.cancel(); timer = nil }

    func sync() async {
        guard DropboxAuth.shared.signedIn, !busy else { return }
        busy = true
        defer { busy = false }
        do {
            var remote = try await download()
            var applied: [String] = []
            var dirty = false
            let ud = UserDefaults.standard
            for key in Self.keys {
                let local = ud.data(forKey: key)
                let localHash = local.map(Self.hash) ?? ""
                let last = lastHashes[key]
                let localChanged = last == nil ? local != nil : localHash != last
                let r = remote[key]
                if localChanged, let local {
                    // Endret her siden sist: send opp.
                    remote[key] = .init(data: local.base64EncodedString(), at: .now, by: Self.deviceName)
                    dirty = true
                    lastHashes[key] = localHash
                } else if let r, let d = Data(base64Encoded: r.data), Self.hash(d) != localHash {
                    // Endret på den andre enheten: hent ned.
                    ud.set(d, forKey: key)
                    lastHashes[key] = Self.hash(d)
                    applied.append(key)
                } else {
                    lastHashes[key] = localHash
                }
            }
            if dirty { try await upload(remote) }
            ud.set(lastHashes, forKey: "sync-hashes")
            lastSync = .now
            ud.set(lastSync, forKey: "sync-at")
            error = nil
            if !applied.isEmpty { reloadStores(applied) }
        } catch SyncError.scope {
            error = "Dropbox-appen mangler skrivetilgang. Huk av files.content.write under Permissions og logg inn på nytt i ⚙︎."
        } catch {
            self.error = "Synk feilet: \(error.localizedDescription)"
        }
    }

    private func reloadStores(_ keys: [String]) {
        for k in keys {
            switch k {
            case "wishlist-v1": WishStore.shared.reload()
            case "daycolors-v1": DayColorStore.shared.reload()
            case "goals-v1": GoalStore.shared.reload()
            case "subs-manual-v1": SubscriptionStore.shared.reloadManual()
            case "packages-manual-v1": PackageStore.shared.mergeManual()
            case "shelf-v1": ShelfStore.shared.reload(notify: true)
            default: break   // hukommelse leses direkte; chatten følger @AppStorage
            }
        }
    }

    // MARK: Dropbox

    struct Entry: Codable { var data: String; var at: Date; var by: String? }
    enum SyncError: Error { case scope }

    static func hash(_ d: Data) -> String { SHA256.hash(data: d).map { String(format: "%02x", $0) }.joined() }

    private func download() async throws -> [String: Entry] {
        let token = try await DropboxAuth.shared.validToken()
        var req = URLRequest(url: URL(string: "https://content.dropboxapi.com/2/files/download")!)
        req.httpMethod = "POST"
        req.setValue("Bearer \(token)", forHTTPHeaderField: "authorization")
        req.setValue("{\"path\":\"\(Self.path)\"}", forHTTPHeaderField: "Dropbox-API-Arg")
        let (data, resp) = try await URLSession.shared.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        if code == 409 { return [:] }   // finnes ikke ennå
        if code == 401 || code == 403 { throw SyncError.scope }
        guard code == 200 else { throw URLError(.badServerResponse) }
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        return (try? dec.decode([String: Entry].self, from: data)) ?? [:]
    }

    private func upload(_ all: [String: Entry]) async throws {
        let token = try await DropboxAuth.shared.validToken()
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601
        var req = URLRequest(url: URL(string: "https://content.dropboxapi.com/2/files/upload")!)
        req.httpMethod = "POST"
        req.setValue("Bearer \(token)", forHTTPHeaderField: "authorization")
        req.setValue("application/octet-stream", forHTTPHeaderField: "content-type")
        req.setValue("{\"path\":\"\(Self.path)\",\"mode\":\"overwrite\",\"mute\":true}", forHTTPHeaderField: "Dropbox-API-Arg")
        req.httpBody = try enc.encode(all)
        let (data, resp) = try await URLSession.shared.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        if code == 401 || code == 403 { throw SyncError.scope }
        if code == 400, String(decoding: data, as: UTF8.self).contains("scope") { throw SyncError.scope }
        guard code == 200 else { throw URLError(.badServerResponse) }
    }
}

// MARK: - Hylle: send ting mellom iPhone og Mac

struct ShelfItem: Codable, Identifiable, Equatable {
    var id = UUID()
    var text: String
    var from: String
    var at = Date.now
    var url: URL? {
        guard let u = URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines)), u.scheme?.hasPrefix("http") == true else { return nil }
        return u
    }
}

@MainActor
final class ShelfStore: ObservableObject {
    static let shared = ShelfStore()
    @Published private(set) var items: [ShelfItem] = []
    private let key = "shelf-v1"

    init() { reload(notify: false) }

    func reload(notify: Bool) {
        let old = Set(items.map(\.id))
        items = UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode([ShelfItem].self, from: $0) } ?? []
        guard notify else { return }
        for i in items where !old.contains(i.id) && i.from != SyncEngine.deviceName {
            let c = UNMutableNotificationContent()
            c.title = "Fra \(i.from)"
            c.body = String(i.text.prefix(180))
            c.sound = .default
            UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "shelf-\(i.id)", content: c, trigger: nil))
        }
    }

    func add(_ text: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        items.insert(ShelfItem(text: t, from: SyncEngine.deviceName), at: 0)
        items = Array(items.prefix(30))
        save()
    }

    func remove(_ id: UUID) { items.removeAll { $0.id == id }; save() }

    private func save() {
        UserDefaults.standard.set(try? JSONEncoder().encode(items), forKey: key)
        Task { await SyncEngine.shared.sync() }
    }
}

struct ShelfCard: View {
    @ObservedObject private var store = ShelfStore.shared
    @ObservedObject private var sync = SyncEngine.shared
    @ObservedObject private var dropbox = DropboxAuth.shared
    @Environment(\.openURL) private var openURL
    @State private var text = ""
    @State private var copied: UUID?

    var other: String { SyncEngine.deviceName == "Mac" ? "iPhonen" : "Macen" }

    var body: some View {
        GlassCard(title: "Mellom enhetene", symbol: "arrow.left.arrow.right", tint: .indigo) {
            VStack(alignment: .leading, spacing: 10) {
                if !dropbox.signedIn {
                    Text("Logg inn på Dropbox i ⚙︎ for å dele mellom iPhone og Mac.")
                        .font(.subheadline).foregroundStyle(.secondary)
                } else {
                    HStack(spacing: 8) {
                        TextField("Send tekst eller lenke til \(other)", text: $text, axis: .vertical)
                            .lineLimit(1...4).textFieldStyle(.plain)
                            .padding(.horizontal, 14).padding(.vertical, 10)
                            .glassEffect(.regular, in: .capsule)
                            .onSubmit(send)
                        if text.isEmpty {
                            PasteButton(payloadType: String.self) { s in
                                if let first = s.first { Task { @MainActor in store.add(first) } }
                            }
                            .labelStyle(.iconOnly).buttonBorderShape(.circle).tint(.indigo)
                        } else {
                            Button(action: send) {
                                Image(systemName: "paperplane.fill").font(.headline).foregroundStyle(.white)
                                    .frame(width: 38, height: 38).background(.indigo, in: .circle)
                            }
                            .keyboardShortcut(.return, modifiers: .command)
                        }
                    }
                    ForEach(store.items.prefix(6)) { item in row(item) }
                    HStack {
                        if sync.busy { ProgressView().controlSize(.small) }
                        if let e = sync.error {
                            Text(e).font(.caption).foregroundStyle(Hub.red)
                        } else if let t = sync.lastSync {
                            Text("Synket " + t.formatted(.relative(presentation: .named).locale(Locale(identifier: "nb_NO"))))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button { Task { await sync.sync() } } label: { Label("Synk nå", systemImage: "arrow.triangle.2.circlepath") }
                            .font(.caption.weight(.semibold)).foregroundStyle(.indigo).disabled(sync.busy)
                    }
                }
            }
        }
    }

    func send() { store.add(text); text = "" }

    func row(_ item: ShelfItem) -> some View {
        Button {
            if let u = item.url { openURL(u) } else {
                UIPasteboard.general.string = item.text
                withAnimation { copied = item.id }
            }
        } label: {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: item.from == "Mac" ? "laptopcomputer" : "iphone")
                    .foregroundStyle(.indigo).frame(width: 22)
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.text).font(.subheadline).lineLimit(3).foregroundStyle(item.url != nil ? .indigo : .primary)
                    Text(copied == item.id ? "Kopiert ✓" :
                            "Fra \(item.from) · " + item.at.formatted(.relative(presentation: .named).locale(Locale(identifier: "nb_NO"))))
                        .font(.caption2).foregroundStyle(.secondary)
                }
                Spacer()
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button { UIPasteboard.general.string = item.text } label: { Label("Kopier", systemImage: "doc.on.doc") }
            if let u = item.url { ShareLink(item: u) { Label("Del", systemImage: "square.and.arrow.up") } }
            Button(role: .destructive) { withAnimation { store.remove(item.id) } } label: { Label("Fjern", systemImage: "trash") }
        }
    }
}
