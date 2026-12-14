import SwiftUI
import QuickLook
import UniformTypeIdentifiers

/// Filer fra iPhonen (Filer-appen: «På min iPhone», iCloud Drive m.m.).
/// iOS lar ikke apper se alle filer fritt, så Oliver velger mapper én gang; appen husker dem med bokmerker.
struct LocalBookmark: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var bookmark: Data
    var added = Date.now
}

@MainActor
final class LocalFilesStore: ObservableObject {
    static let shared = LocalFilesStore()
    @Published private(set) var folders: [LocalBookmark] = []
    @Published private(set) var recent: [LocalBookmark] = []
    private var opened: [UUID: URL] = [:]

    init() {
        folders = load("local-folders-v1")
        recent = load("local-recent-v1")
    }

    private func load(_ key: String) -> [LocalBookmark] {
        guard let d = UserDefaults.standard.data(forKey: key) else { return [] }
        return (try? JSONDecoder().decode([LocalBookmark].self, from: d)) ?? []
    }
    private func save() {
        UserDefaults.standard.set(try? JSONEncoder().encode(folders), forKey: "local-folders-v1")
        UserDefaults.standard.set(try? JSONEncoder().encode(recent), forKey: "local-recent-v1")
    }

    private func bookmark(_ url: URL) -> LocalBookmark? {
        let ok = url.startAccessingSecurityScopedResource()
        defer { if ok { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil) else { return nil }
        return LocalBookmark(name: FileManager.default.displayName(atPath: url.path), bookmark: data)
    }

    func addFolder(_ url: URL) {
        guard let b = bookmark(url) else { return }
        if let old = folders.first(where: { $0.name == b.name }) { remove(old) }
        folders.append(b); save()
    }

    func addRecent(_ url: URL) {
        guard let b = bookmark(url) else { return }
        recent.removeAll { $0.name == b.name }
        recent.insert(b, at: 0)
        recent = Array(recent.prefix(8)); save()
    }

    func remove(_ b: LocalBookmark) {
        if let u = opened[b.id] { u.stopAccessingSecurityScopedResource(); opened[b.id] = nil }
        folders.removeAll { $0.id == b.id }
        recent.removeAll { $0.id == b.id }
        save()
    }

    /// Gir en URL appen har tilgang til så lenge appen kjører.
    func resolve(_ b: LocalBookmark) -> URL? {
        if let u = opened[b.id] { return u }
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: b.bookmark, options: [], relativeTo: nil, bookmarkDataIsStale: &stale)
        else { return nil }
        _ = url.startAccessingSecurityScopedResource()
        opened[b.id] = url
        if stale, let fresh = try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil) {
            if let i = folders.firstIndex(where: { $0.id == b.id }) { folders[i].bookmark = fresh }
            if let i = recent.firstIndex(where: { $0.id == b.id }) { recent[i].bookmark = fresh }
            save()
        }
        return url
    }
}

struct LocalItem: Identifiable, Hashable {
    let url: URL
    let isFolder: Bool
    let size: Int?
    let modified: Date?
    let inCloud: Bool
    var id: URL { url }
    var name: String {
        // iCloud-filer som ikke er lastet ned heter «.navn.pdf.icloud».
        var n = url.lastPathComponent
        if n.hasPrefix("."), n.hasSuffix(".icloud") { n = String(n.dropFirst().dropLast(7)) }
        return n
    }

    static func list(_ folder: URL) -> [LocalItem] {
        let keys: [URLResourceKey] = [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey, .ubiquitousItemDownloadingStatusKey]
        let urls = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys, options: [])) ?? []
        return urls.compactMap { u in
            let v = try? u.resourceValues(forKeys: Set(keys))
            let placeholder = u.lastPathComponent.hasPrefix(".") && u.lastPathComponent.hasSuffix(".icloud")
            if u.lastPathComponent.hasPrefix(".") && !placeholder { return nil }
            let status = v?.ubiquitousItemDownloadingStatus
            return LocalItem(url: u, isFolder: v?.isDirectory ?? false, size: v?.fileSize, modified: v?.contentModificationDate,
                             inCloud: placeholder || (status != nil && status != .current && status != .downloaded))
        }
        .sorted { a, b in
            a.isFolder != b.isFolder ? a.isFolder : a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
    }

    var symbol: String {
        if isFolder { return "folder.fill" }
        let t = UTType(filenameExtension: (name as NSString).pathExtension)
        if t?.conforms(to: .pdf) == true { return "doc.richtext.fill" }
        if t?.conforms(to: .image) == true { return "photo.fill" }
        if t?.conforms(to: .movie) == true { return "film.fill" }
        if t?.conforms(to: .audio) == true { return "waveform" }
        if t?.conforms(to: .spreadsheet) == true { return "tablecells.fill" }
        if t?.conforms(to: .presentation) == true { return "rectangle.on.rectangle.angled.fill" }
        if t?.conforms(to: .archive) == true { return "doc.zipper" }
        if t?.conforms(to: .text) == true { return "doc.text.fill" }
        return "doc.fill"
    }

    var detail: String {
        var parts: [String] = []
        if let modified { parts.append(modified.formatted(.relative(presentation: .named).locale(Locale(identifier: "nb_NO")))) }
        if !isFolder, let size { parts.append(ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file)) }
        if inCloud { parts.append("i iCloud") }
        return parts.joined(separator: " · ")
    }
}

// MARK: - Kort på Filer-fanen

struct LocalFilesCard: View {
    @ObservedObject private var store = LocalFilesStore.shared
    @State private var picking = false
    @State private var pickFolder = true
    @State private var preview: URL?

    var body: some View {
        GlassCard(title: "På iPhonen", symbol: "iphone", tint: Hub.blue) {
            VStack(alignment: .leading, spacing: 10) {
                if store.folders.isEmpty && store.recent.isEmpty {
                    Text("Legg til mapper fra Filer-appen (På min iPhone, iCloud Drive, nedlastinger …). Du velger dem én gang, så husker Dagen dem.")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                ForEach(store.folders) { f in
                    NavigationLink {
                        if let url = store.resolve(f) {
                            LocalFolderView(url: url, title: f.name)
                        } else {
                            ContentUnavailableView("Fant ikke mappen", systemImage: "folder.badge.questionmark",
                                                   description: Text("Den kan være flyttet eller slettet. Fjern den og legg den til på nytt."))
                        }
                    } label: {
                        row(symbol: "folder.fill", color: Hub.blue, title: f.name, detail: nil)
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        Button(role: .destructive) { withAnimation { store.remove(f) } } label: {
                            Label("Fjern fra Dagen", systemImage: "minus.circle")
                        }
                    }
                }
                if !store.recent.isEmpty {
                    Text("NYLIG ÅPNET").font(.caption2.weight(.semibold)).foregroundStyle(.secondary).padding(.top, 4)
                    ForEach(store.recent) { f in
                        Button {
                            preview = store.resolve(f)
                        } label: {
                            row(symbol: LocalItem(url: URL(filePath: f.name), isFolder: false, size: nil, modified: nil, inCloud: false).symbol,
                                color: .secondary, title: f.name, detail: nil)
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            Button(role: .destructive) { withAnimation { store.remove(f) } } label: { Label("Fjern fra listen", systemImage: "minus.circle") }
                        }
                    }
                }
                HStack {
                    Button { pickFolder = true; picking = true } label: { Label("Legg til mappe", systemImage: "folder.badge.plus") }
                    Spacer()
                    Button { pickFolder = false; picking = true } label: { Label("Åpne fil", systemImage: "doc") }
                }
                .font(.subheadline.weight(.semibold))
                .buttonStyle(.glass)
            }
        }
        // Én fileImporter (to på samme visning virker ikke i SwiftUI).
        .fileImporter(isPresented: $picking, allowedContentTypes: pickFolder ? [.folder] : [.item]) { result in
            guard case .success(let url) = result else { return }
            if pickFolder {
                store.addFolder(url)
            } else {
                store.addRecent(url)
                if let b = store.recent.first { preview = store.resolve(b) }
            }
        }
        .quickLookPreview($preview)
    }

    func row(symbol: String, color: Color, title: String, detail: String?) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol).font(.title3).foregroundStyle(color).frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.subheadline.weight(.medium)).lineLimit(1)
                if let detail, !detail.isEmpty { Text(detail).font(.caption).foregroundStyle(.secondary) }
            }
            Spacer()
            Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
        }
        .contentShape(.rect)
        .padding(.vertical, 4)
    }
}

// MARK: - Mappevisning

struct LocalFolderView: View {
    let url: URL
    let title: String
    @State private var items: [LocalItem] = []
    @State private var search = ""
    @State private var preview: URL?
    @State private var problem: String?

    private var shown: [LocalItem] {
        search.isEmpty ? items : items.filter { $0.name.localizedCaseInsensitiveContains(search) }
    }
    private var previewable: [URL] { shown.filter { !$0.isFolder && !$0.inCloud }.map(\.url) }

    var body: some View {
        List {
            if let problem { Text(problem).font(.caption).foregroundStyle(Hub.red) }
            ForEach(shown) { item in
                if item.isFolder {
                    NavigationLink { LocalFolderView(url: item.url, title: item.name) } label: { label(item) }
                } else {
                    Button { open(item) } label: { label(item) }
                        .buttonStyle(.plain)
                        .contextMenu {
                            ShareLink(item: item.url) { Label("Del", systemImage: "square.and.arrow.up") }
                            Button { LocalFilesStore.shared.addRecent(item.url) } label: { Label("Legg i Nylig åpnet", systemImage: "clock") }
                        }
                }
            }
        }
        .overlay {
            if items.isEmpty && problem == nil {
                ContentUnavailableView("Tom mappe", systemImage: "folder")
            }
        }
        .searchable(text: $search, prompt: "Søk i \(title)")
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { reload() }
        .onAppear { reload() }
        .quickLookPreview($preview, in: previewable)
    }

    func label(_ item: LocalItem) -> some View {
        HStack(spacing: 12) {
            Image(systemName: item.symbol).font(.title3)
                .foregroundStyle(item.isFolder ? Hub.blue : .secondary).frame(width: 30)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.name).lineLimit(2)
                Text(item.detail).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if item.inCloud { Image(systemName: "icloud.and.arrow.down").foregroundStyle(Hub.blue) }
        }
        .contentShape(.rect)
    }

    func reload() {
        items = LocalItem.list(url)
    }

    func open(_ item: LocalItem) {
        if item.inCloud {
            do {
                try FileManager.default.startDownloadingUbiquitousItem(at: item.url)
                problem = "Laster ned \(item.name) fra iCloud … Trekk ned for å oppdatere."
            } catch { problem = "Kunne ikke laste ned: \(error.localizedDescription)" }
            return
        }
        LocalFilesStore.shared.addRecent(item.url)
        preview = item.url
    }
}
