import SwiftUI
import Photos
import AVKit

// MARK: - Data

/// Albumene fra Bilder-appen: Alle bilder, smarte albumer (Favoritter, Videoer …) og dine egne.
@MainActor
final class PhotoAlbums: ObservableObject {
    struct Album: Identifiable {
        let id: String
        let title: String
        let count: Int
        let cover: PHAsset?
        let collection: PHAssetCollection?   // nil = hele biblioteket
        let smart: Bool
    }
    @Published var albums: [Album] = []
    @Published var denied = false

    func load() async {
        let status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        guard status == .authorized || status == .limited else { denied = true; return }
        albums = await Task.detached(priority: .utility) { Self.fetchAlbums() }.value
    }

    nonisolated static func fetchAlbums() -> [Album] {
        var out: [Album] = []
        let newest = PHFetchOptions()
        newest.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]

        let all = PHAsset.fetchAssets(with: newest)
        out.append(Album(id: "all", title: "Alle bilder", count: all.count, cover: all.firstObject, collection: nil, smart: true))

        let smartTypes: [PHAssetCollectionSubtype] = [.smartAlbumFavorites, .smartAlbumVideos, .smartAlbumSelfPortraits,
                                                       .smartAlbumLivePhotos, .smartAlbumScreenshots]
        for t in smartTypes {
            guard let c = PHAssetCollection.fetchAssetCollections(with: .smartAlbum, subtype: t, options: nil).firstObject else { continue }
            let r = PHAsset.fetchAssets(in: c, options: newest)
            if r.count > 0 {
                out.append(Album(id: c.localIdentifier, title: c.localizedTitle ?? "Album", count: r.count,
                                 cover: r.firstObject, collection: c, smart: true))
            }
        }
        PHAssetCollection.fetchAssetCollections(with: .album, subtype: .any, options: nil).enumerateObjects { c, _, _ in
            let r = PHAsset.fetchAssets(in: c, options: newest)
            guard r.count > 0 else { return }
            out.append(Album(id: c.localIdentifier, title: c.localizedTitle ?? "Album", count: r.count,
                             cover: r.firstObject, collection: c, smart: false))
        }
        return out
    }

    nonisolated static func userAlbums() -> [PHAssetCollection] {
        var out: [PHAssetCollection] = []
        PHAssetCollection.fetchAssetCollections(with: .album, subtype: .albumRegular, options: nil)
            .enumerateObjects { c, _, _ in if c.canPerform(.addContent) { out.append(c) } }
        return out
    }
}

/// Felles bildehenter med hurtigbuffer.
enum PhotoLoader {
    static let manager = PHCachingImageManager()

    static func image(_ asset: PHAsset, size: CGSize, mode: PHImageContentMode = .aspectFill,
                      quality: PHImageRequestOptionsDeliveryMode = .opportunistic, _ done: @escaping (UIImage) -> Void) -> PHImageRequestID {
        let o = PHImageRequestOptions()
        o.deliveryMode = quality
        o.isNetworkAccessAllowed = true
        o.resizeMode = .fast
        return manager.requestImage(for: asset, targetSize: size, contentMode: mode, options: o) { img, _ in
            if let img { done(img) }
        }
    }
}

// MARK: - Kortet i Filer-fanen

struct AssetThumb: View {
    let asset: PHAsset?
    var side: CGFloat = 110
    var corner: CGFloat = 16
    @State private var image: UIImage?
    var body: some View {
        ZStack {
            Rectangle().fill(Hub.tile(0.4))
            if let image { Image(uiImage: image).resizable().scaledToFill() }
        }
        .frame(width: side, height: side)
        .clipShape(.rect(cornerRadius: corner))
        .task(id: asset?.localIdentifier) {
            guard let asset else { return }
            _ = PhotoLoader.image(asset, size: CGSize(width: side * 3, height: side * 3)) { image = $0 }
        }
    }
}

struct PhotosCard: View {
    @StateObject private var model = PhotoAlbums()
    var body: some View {
        GlassCard(title: "Bilder", symbol: "photo.on.rectangle", tint: .orange) {
            if model.denied {
                Text("Gi Dagen tilgang til Bilder i Innstillinger-appen.")
                    .font(.subheadline).foregroundStyle(.secondary)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: .top, spacing: 12) {
                        ForEach(model.albums) { a in
                            NavigationLink {
                                AlbumGridView(title: a.title, collection: a.collection, onChange: { Task { await model.load() } })
                            } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    AssetThumb(asset: a.cover)
                                    Text(a.title).font(.caption.weight(.semibold)).lineLimit(1).foregroundStyle(.primary)
                                    Text("\(a.count)").font(.caption2).foregroundStyle(.secondary)
                                }
                                .frame(width: 110)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .clipShape(.rect(cornerRadius: 14))
            }
        }
        .task { await model.load() }
    }
}

// MARK: - Rutenett for et album

struct AlbumGridView: View {
    let title: String
    let collection: PHAssetCollection?
    var onChange: () -> Void = {}

    @State private var assets: [PHAsset] = []
    @State private var columns = 3
    @State private var filter = 0          // 0 alle, 1 bilder, 2 videoer
    @State private var gridWidth: CGFloat = 390
    @State private var viewing: Int?
    @State private var loading = true

    private var shown: [PHAsset] {
        switch filter {
        case 1: return assets.filter { $0.mediaType == .image }
        case 2: return assets.filter { $0.mediaType == .video }
        default: return assets
        }
    }

    var body: some View {
        ScrollView {
            Picker("Vis", selection: $filter) {
                Text("Alle").tag(0); Text("Bilder").tag(1); Text("Videoer").tag(2)
            }
            .pickerStyle(.segmented).padding(.horizontal, 16).padding(.vertical, 8)

            let side = max(40, (gridWidth - CGFloat(columns - 1) * 2) / CGFloat(columns))
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(side), spacing: 2), count: columns), spacing: 2) {
                ForEach(Array(shown.enumerated()), id: \.element.localIdentifier) { i, a in
                    Button { viewing = i } label: { GridCell(asset: a, side: side) }
                        .buttonStyle(.plain)
                }
            }
            if loading { ProgressView().padding() }
            else if shown.isEmpty { Text("Ingen bilder her.").foregroundStyle(.secondary).padding() }
            else {
                Text("\(shown.filter { $0.mediaType == .image }.count) bilder, \(shown.filter { $0.mediaType == .video }.count) videoer")
                    .font(.footnote).foregroundStyle(.secondary).padding(.vertical, 16)
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { gridWidth = $0 }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    withAnimation(.snappy) { columns = columns == 3 ? 5 : columns == 5 ? 1 : 3 }
                } label: { Image(systemName: columns == 1 ? "square.grid.3x3" : "square.grid.2x2") }
            }
        }
        .task { await reload() }
        .fullScreenCover(item: Binding(get: { viewing.map { ViewerStart(index: $0) } }, set: { viewing = $0?.index })) { start in
            PhotoViewer(assets: shown, index: start.index) { Task { await reload(); onChange() } }
        }
    }

    struct ViewerStart: Identifiable { let index: Int; var id: Int { index } }

    func reload() async {
        let col = collection
        let list = await Task.detached(priority: .userInitiated) { () -> [PHAsset] in
            let o = PHFetchOptions()
            o.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
            let r = col.map { PHAsset.fetchAssets(in: $0, options: o) } ?? PHAsset.fetchAssets(with: o)
            var out: [PHAsset] = []
            out.reserveCapacity(r.count)
            r.enumerateObjects { a, _, _ in out.append(a) }
            return out
        }.value
        assets = list
        loading = false
    }
}

struct GridCell: View {
    @Environment(\.displayScale) private var displayScale
    let asset: PHAsset
    let side: CGFloat
    @State private var image: UIImage?
    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            Rectangle().fill(.gray.opacity(0.15))
            if let image { Image(uiImage: image).resizable().scaledToFill() }
        }
        .frame(width: side, height: side)
        .clipped()
        .overlay(alignment: .bottomTrailing) {
            if asset.mediaType == .video {
                Text(Duration.seconds(asset.duration).formatted(.time(pattern: .minuteSecond)))
                    .font(.caption2.weight(.semibold)).foregroundStyle(.white).shadow(radius: 2).padding(4)
            }
        }
        .overlay(alignment: .bottomLeading) {
            if asset.isFavorite {
                Image(systemName: "heart.fill").font(.caption2).foregroundStyle(.white).shadow(radius: 2).padding(4)
            }
        }
        .contentShape(.rect)
        .task(id: asset.localIdentifier) {
            let scale = displayScale
            _ = PhotoLoader.image(asset, size: CGSize(width: side * scale, height: side * scale)) { image = $0 }
        }
    }
}

// MARK: - Fullskjerm

struct PhotoViewer: View {
    let assets: [PHAsset]
    @State var index: Int
    var onChange: () -> Void = {}

    @Environment(\.dismiss) private var dismiss
    @State private var current: Int?
    @State private var chrome = true
    @State private var drag: CGFloat = 0
    @State private var favorites: Set<String> = []
    @State private var showInfo = false
    @State private var shareImage: UIImage?
    @State private var albums: [PHAssetCollection] = []
    @State private var toast: String?

    private var asset: PHAsset { assets[min(max(current ?? index, 0), assets.count - 1)] }

    var body: some View {
        ZStack {
            Color.black.opacity(1 - min(abs(drag) / 400, 0.6)).ignoresSafeArea()
            ScrollView(.horizontal) {
                LazyHStack(spacing: 0) {
                    ForEach(assets.indices, id: \.self) { i in
                        PhotoPage(asset: assets[i], active: (current ?? index) == i, onTap: { withAnimation { chrome.toggle() } },
                                  onImage: { if (current ?? index) == i { shareImage = $0 } })
                            .containerRelativeFrame(.horizontal)
                            .id(i)
                    }
                }
                .scrollTargetLayout()
            }
            .scrollTargetBehavior(.paging)
            .scrollPosition(id: $current)
            .scrollIndicators(.hidden)
            .offset(y: drag)
            .gesture(DragGesture(minimumDistance: 30).onChanged { v in
                if abs(v.translation.height) > abs(v.translation.width) { drag = v.translation.height }
            }.onEnded { v in
                if abs(v.translation.height) > 140 { dismiss() } else { withAnimation(.snappy) { drag = 0 } }
            })
            .ignoresSafeArea()

            if chrome { overlay.transition(.opacity) }
            if let toast {
                Text(toast).font(.subheadline.weight(.semibold)).padding(.horizontal, 16).padding(.vertical, 10)
                    .glassEffect(.regular, in: .capsule).transition(.scale.combined(with: .opacity))
            }
        }
        .statusBarHidden(!chrome)
        .onAppear { current = index }
        .task {
            favorites = Set(assets.filter(\.isFavorite).map(\.localIdentifier))
            albums = await Task.detached { PhotoAlbums.userAlbums() }.value
        }
        .sheet(isPresented: $showInfo) { PhotoInfo(asset: asset).presentationDetents([.medium]) }
    }

    var overlay: some View {
        VStack {
            HStack {
                Button { dismiss() } label: { Image(systemName: "xmark").font(.headline).frame(width: 36, height: 36) }
                    .buttonStyle(.glass)
                Spacer()
                VStack(spacing: 0) {
                    if let d = asset.creationDate {
                        Text(d.formatted(.dateTime.day().month(.wide).year().locale(Locale(identifier: "nb_NO"))))
                            .font(.subheadline.weight(.semibold))
                        Text(d.formatted(date: .omitted, time: .shortened)).font(.caption)
                    }
                }
                .foregroundStyle(.white).shadow(radius: 3)
                Spacer()
                Text("\((current ?? index) + 1)/\(assets.count)").font(.caption.weight(.semibold)).foregroundStyle(.white)
                    .frame(width: 60)
            }
            .padding(.horizontal)
            Spacer()
            HStack(spacing: 14) {
                if let img = shareImage {
                    ShareLink(item: Image(uiImage: img), preview: SharePreview("Bilde", image: Image(uiImage: img))) {
                        Image(systemName: "square.and.arrow.up").frame(width: 44, height: 36)
                    }
                    .buttonStyle(.glass)
                }
                Button { toggleFavorite() } label: {
                    Image(systemName: favorites.contains(asset.localIdentifier) ? "heart.fill" : "heart")
                        .foregroundStyle(favorites.contains(asset.localIdentifier) ? .pink : .primary)
                        .frame(width: 44, height: 36)
                }
                .buttonStyle(.glass)
                Button { showInfo = true } label: { Image(systemName: "info.circle").frame(width: 44, height: 36) }
                    .buttonStyle(.glass)
                if !albums.isEmpty {
                    Menu {
                        ForEach(albums, id: \.localIdentifier) { c in
                            Button(c.localizedTitle ?? "Album") { add(to: c) }
                        }
                    } label: { Image(systemName: "rectangle.stack.badge.plus").frame(width: 44, height: 36) }
                    .buttonStyle(.glass)
                }
                Button(role: .destructive) { delete() } label: {
                    Image(systemName: "trash").frame(width: 44, height: 36)
                }
                .buttonStyle(.glass)
            }
            .padding(.bottom, 8)
        }
    }

    func flash(_ t: String) {
        withAnimation(.snappy) { toast = t }
        Task { try? await Task.sleep(for: .seconds(1.4)); withAnimation { toast = nil } }
    }

    func toggleFavorite() {
        let a = asset, id = a.localIdentifier, fav = !favorites.contains(id)
        PHPhotoLibrary.shared().performChanges {
            PHAssetChangeRequest(for: a).isFavorite = fav
        } completionHandler: { ok, _ in
            Task { @MainActor in
                guard ok else { return }
                if fav { favorites.insert(id) } else { favorites.remove(id) }
                onChange()
            }
        }
    }

    func add(to album: PHAssetCollection) {
        let a = asset
        PHPhotoLibrary.shared().performChanges {
            PHAssetCollectionChangeRequest(for: album)?.addAssets([a] as NSArray)
        } completionHandler: { ok, _ in
            Task { @MainActor in if ok { flash("Lagt til i «\(album.localizedTitle ?? "album")»"); onChange() } }
        }
    }

    /// iOS spør selv om du vil slette (bildet havner i Nylig slettet).
    func delete() {
        let a = asset
        PHPhotoLibrary.shared().performChanges {
            PHAssetChangeRequest.deleteAssets([a] as NSArray)
        } completionHandler: { ok, _ in
            Task { @MainActor in if ok { onChange(); dismiss() } }
        }
    }
}

/// Én side i fullskjermvisningen: bilde med zoom, eller video.
struct PhotoPage: View {
    @Environment(\.displayScale) private var displayScale
    let asset: PHAsset
    let active: Bool
    var onTap: () -> Void
    var onImage: (UIImage) -> Void = { _ in }

    @State private var image: UIImage?
    @State private var player: AVPlayer?
    @State private var scale: CGFloat = 1
    @State private var lastScale: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var lastOffset: CGSize = .zero

    var body: some View {
        GeometryReader { geo in
            ZStack {
                if asset.mediaType == .video, let player {
                    VideoPlayer(player: player)
                        .onChange(of: active) { _, on in if !on { player.pause() } }
                } else if let image {
                    Image(uiImage: image).resizable().scaledToFit()
                        .scaleEffect(scale).offset(offset)
                        .gesture(MagnifyGesture()
                            .onChanged { v in scale = max(1, min(lastScale * v.magnification, 6)) }
                            .onEnded { _ in lastScale = scale; if scale == 1 { withAnimation { offset = .zero; lastOffset = .zero } } })
                        .simultaneousGesture(DragGesture()
                            .onChanged { v in
                                guard scale > 1 else { return }
                                offset = CGSize(width: lastOffset.width + v.translation.width,
                                                height: lastOffset.height + v.translation.height)
                            }
                            .onEnded { _ in lastOffset = offset }, including: scale > 1 ? .all : .subviews)
                        .onTapGesture(count: 2) {
                            withAnimation(.snappy) {
                                if scale > 1 { scale = 1; lastScale = 1; offset = .zero; lastOffset = .zero }
                                else { scale = 2.5; lastScale = 2.5 }
                            }
                        }
                        .onTapGesture { onTap() }
                } else {
                    ProgressView().tint(.white)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .task(id: asset.localIdentifier) {
                if asset.mediaType == .video {
                    let o = PHVideoRequestOptions(); o.isNetworkAccessAllowed = true; o.deliveryMode = .automatic
                    PHImageManager.default().requestPlayerItem(forVideo: asset, options: o) { item, _ in
                        if let item { Task { @MainActor in player = AVPlayer(playerItem: item) } }
                    }
                } else {
                    let px = CGSize(width: geo.size.width * displayScale * 1.5, height: geo.size.height * displayScale * 1.5)
                    _ = PhotoLoader.image(asset, size: px, mode: .aspectFit, quality: .opportunistic) { img in
                        image = img
                        onImage(img)
                    }
                }
            }
        }
    }
}

/// Info om et bilde: dato, sted, størrelse.
struct PhotoInfo: View {
    let asset: PHAsset
    @State private var place: String?
    var body: some View {
        NavigationStack {
            List {
                if let d = asset.creationDate {
                    LabeledContent("Tatt", value: d.formatted(.dateTime.weekday(.wide).day().month(.wide).year().hour().minute()
                        .locale(Locale(identifier: "nb_NO"))))
                }
                LabeledContent("Størrelse", value: "\(asset.pixelWidth) × \(asset.pixelHeight)")
                if asset.mediaType == .video {
                    LabeledContent("Lengde", value: Duration.seconds(asset.duration).formatted(.time(pattern: .minuteSecond)))
                }
                if let loc = asset.location {
                    LabeledContent("Sted", value: place ?? "…")
                        .task { place = await WeatherAPI.placeName(loc) ?? String(format: "%.4f, %.4f", loc.coordinate.latitude, loc.coordinate.longitude) }
                }
                LabeledContent("Favoritt", value: asset.isFavorite ? "Ja" : "Nei")
            }
            .navigationTitle("Info").navigationBarTitleDisplayMode(.inline)
        }
    }
}
