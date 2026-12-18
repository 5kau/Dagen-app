import SwiftUI
import Photos

/// «På denne dagen»: bilder og videoer fra samme dato i tidligere år.
struct MemoryYear: Identifiable {
    let year: Int
    let yearsAgo: Int
    let assets: [PHAsset]
    var id: Int { year }
}

@MainActor
final class OnThisDayStore: ObservableObject {
    static let shared = OnThisDayStore()
    @Published private(set) var years: [MemoryYear] = []
    @Published private(set) var loadedFor: String?

    func load(force: Bool = false) async {
        let today = GoalStore.key(.now)
        if loadedFor == today && !force { return }
        let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        guard status == .authorized || status == .limited else { years = []; return }
        let found = await Task.detached(priority: .utility) { Self.fetch(on: .now) }.value
        years = found
        loadedFor = today
    }

    nonisolated static func fetch(on date: Date) -> [MemoryYear] {
        let cal = Calendar.current
        let now = cal.dateComponents([.year, .month, .day], from: date)
        guard let thisYear = now.year else { return [] }
        var out: [MemoryYear] = []
        for ago in 1...20 {
            var c = now
            c.year = thisYear - ago
            // 29. februar i et år uten skuddår: hopp over.
            guard let start = cal.date(from: c), cal.component(.day, from: start) == now.day,
                  let end = cal.date(byAdding: .day, value: 1, to: start) else { continue }
            let opts = PHFetchOptions()
            opts.predicate = NSPredicate(format: "creationDate >= %@ AND creationDate < %@ AND (mediaType == %d OR mediaType == %d)",
                                         start as NSDate, end as NSDate,
                                         PHAssetMediaType.image.rawValue, PHAssetMediaType.video.rawValue)
            opts.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: true)]
            var list: [PHAsset] = []
            PHAsset.fetchAssets(with: opts).enumerateObjects { a, _, stop in
                // Skjermbilder er sjelden gode minner.
                if a.mediaSubtypes.contains(.photoScreenshot) { return }
                list.append(a)
                if list.count >= 40 { stop.pointee = true }
            }
            if !list.isEmpty { out.append(MemoryYear(year: thisYear - ago, yearsAgo: ago, assets: list)) }
        }
        return out
    }

    /// Kort tekst til dagsbriefen.
    static func briefText() async -> String {
        let years = await Task.detached(priority: .utility) { fetch(on: .now) }.value
        guard !years.isEmpty else { return "" }
        let parts = years.prefix(4).map { "\($0.assets.count) fra \($0.year) (for \($0.yearsAgo) år siden)" }
        return "På denne dagen i Bilder: " + parts.joined(separator: ", ") + ". Nevn det kort og hyggelig."
    }
}

struct OnThisDayCard: View {
    @ObservedObject private var store = OnThisDayStore.shared
    @State private var viewing: Viewing?

    struct Viewing: Identifiable {
        let assets: [PHAsset]
        let index: Int
        var id: String { (assets.first?.localIdentifier ?? "") + "\(index)" }
    }

    var body: some View {
        Group {
            if !store.years.isEmpty {
                GlassCard(title: "På denne dagen", symbol: "clock.arrow.circlepath", tint: .orange) {
                    VStack(alignment: .leading, spacing: 14) {
                        ForEach(store.years) { y in
                            VStack(alignment: .leading, spacing: 6) {
                                HStack(alignment: .firstTextBaseline) {
                                    Text(y.yearsAgo == 1 ? "For 1 år siden" : "For \(y.yearsAgo) år siden")
                                        .font(.subheadline.weight(.semibold))
                                    Text(String(y.year)).font(.caption).foregroundStyle(.secondary)
                                    Spacer()
                                    Text("\(y.assets.count)").font(.caption).foregroundStyle(.secondary)
                                }
                                ScrollView(.horizontal, showsIndicators: false) {
                                    LazyHStack(spacing: 6) {
                                        ForEach(Array(y.assets.enumerated()), id: \.element.localIdentifier) { i, a in
                                            Button { viewing = .init(assets: y.assets, index: i) } label: {
                                                AssetThumb(asset: a, side: i == 0 ? 132 : 96, corner: 14)
                                                    .overlay(alignment: .bottomTrailing) {
                                                        if a.mediaType == .video {
                                                            Image(systemName: "play.fill").font(.caption2)
                                                                .foregroundStyle(.white).padding(5).shadow(radius: 2)
                                                        }
                                                    }
                                            }
                                            .buttonStyle(.plain)
                                        }
                                    }
                                }
                                .clipShape(.rect(cornerRadius: 14))
                            }
                        }
                    }
                }
                .transition(.opacity.combined(with: .scale(scale: 0.97)))
            }
        }
        .task { await store.load() }
        .fullScreenCover(item: $viewing) { v in
            PhotoViewer(assets: v.assets, index: v.index)
        }
    }
}

/// Snarvei i dagsbriefen: viser antall minner og et par små bilder, åpner hele samlingen.
struct OnThisDayShortcut: View {
    @ObservedObject private var store = OnThisDayStore.shared

    var body: some View {
        Group {
            if !store.years.isEmpty {
                NavigationLink { OnThisDayView() } label: {
                    HStack(spacing: 12) {
                        HStack(spacing: -14) {
                            ForEach(Array(store.years.prefix(3).compactMap(\.assets.first).enumerated()),
                                    id: \.element.localIdentifier) { i, a in
                                AssetThumb(asset: a, side: 40, corner: 10)
                                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(.background, lineWidth: 2))
                                    .zIndex(Double(3 - i))
                            }
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Minner fra denne dagen").font(.subheadline.weight(.semibold))
                            Text(summary).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                    }
                    .padding(12)
                    .contentShape(.rect)
                    .glassEffect(.regular.tint(.orange.opacity(0.12)).interactive(), in: .rect(cornerRadius: 18))
                }
                .buttonStyle(.plain)
            }
        }
        .task { await store.load() }
    }

    var summary: String {
        let total = store.years.reduce(0) { $0 + $1.assets.count }
        let yrs = store.years.count
        return "\(total) bilder og videoer fra \(yrs) år"
    }
}

/// Alle bilder fra samme dato tidligere år, gruppert per år, som et rutenett.
struct OnThisDayView: View {
    @ObservedObject private var store = OnThisDayStore.shared
    @State private var viewing: OnThisDayCard.Viewing?
    @State private var width: CGFloat = 390

    var body: some View {
        let cols = max(3, Int(width / 130))
        let side = max(60, (width - CGFloat(cols - 1) * 2) / CGFloat(cols))
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 18, pinnedViews: [.sectionHeaders]) {
                ForEach(store.years) { y in
                    Section {
                        LazyVGrid(columns: Array(repeating: GridItem(.fixed(side), spacing: 2), count: cols), spacing: 2) {
                            ForEach(Array(y.assets.enumerated()), id: \.element.localIdentifier) { i, a in
                                Button { viewing = .init(assets: y.assets, index: i) } label: {
                                    AssetThumb(asset: a, side: side, corner: 0)
                                        .overlay(alignment: .bottomTrailing) {
                                            if a.mediaType == .video {
                                                Image(systemName: "play.fill").font(.caption2)
                                                    .foregroundStyle(.white).padding(5).shadow(radius: 2)
                                            }
                                        }
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    } header: {
                        HStack(alignment: .firstTextBaseline) {
                            Text(y.yearsAgo == 1 ? "For 1 år siden" : "For \(y.yearsAgo) år siden").font(.headline)
                            Text(String(y.year)).font(.subheadline).foregroundStyle(.secondary)
                            Spacer()
                            Text("\(y.assets.count)").font(.caption).foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 12).padding(.vertical, 8)
                        .background(.bar)
                    }
                }
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .navigationTitle(Date.now.formatted(.dateTime.day().month(.wide).locale(Locale(identifier: "nb_NO"))))
        .navigationBarTitleDisplayMode(.inline)
        .overlay {
            if store.years.isEmpty {
                ContentUnavailableView("Ingen minner i dag", systemImage: "photo.on.rectangle",
                                       description: Text("Ingen bilder er tatt på denne datoen tidligere år."))
            }
        }
        .task { await store.load() }
        .fullScreenCover(item: $viewing) { v in
            PhotoViewer(assets: v.assets, index: v.index)
        }
    }
}
