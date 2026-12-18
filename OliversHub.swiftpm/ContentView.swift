import SwiftUI

struct ContentView: View {
    @State private var showSettings = false
    @State private var ready = false
    @StateObject private var store = HubStore()
    @ObservedObject private var google = GoogleAuth.shared
    @ObservedObject private var dropbox = DropboxAuth.shared
    @Environment(\.scenePhase) private var phase
    /// Mac-versjonen får full månedskalender på forsiden.
    private let isMac = ProcessInfo.processInfo.isiOSAppOnMac

    var body: some View {
        ZStack {
            main
            if !ready { SplashView().transition(.opacity).zIndex(1) }
        }
        .task {
            // Innlastingsskjermen vises til første henting er ferdig, men aldri mer enn 6 sekunder.
            try? await Task.sleep(for: .seconds(6))
            withAnimation(.easeOut(duration: 0.35)) { ready = true }
        }
    }

    var main: some View {
        TabView {
            Tab("I dag", systemImage: "sun.max.fill") {
                page(header: {
                    HeaderView()
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            BriefCard()
                            WeekCard()
                            BirthdayCard()
                        }
                        .padding(.vertical, 4)
                    }
                    .scrollClipDisabled()
                    if isMac {
                        BigCalendarCard(version: store.events.map { "\($0.title)\($0.start.timeIntervalSince1970)" }.joined(),
                                        onChange: { await store.refreshGoogle() })
                    }
                }) {
                    AssistantCard(onDone: { await store.refreshGoogle() })
                        .shadow(color: Hub.blue.opacity(0.18), radius: 18, y: 8)
                        .padding(.vertical, 6)
                    if !isMac { CalendarCard(events: store.events) }
                    StreaksCard()
                    OnThisDayCard()
                }
            }
            Tab("Post", systemImage: "envelope.fill") {
                page(title: "Post") {
                    TriageCard()
                    MailCard(mail: store.mail)
                    if let err = store.googleError {
                        Text(err).font(.caption).foregroundStyle(Hub.red)
                    }
                    PackagesCard()
                    SubscriptionsCard()
                }
            }
            Tab("Fritid", systemImage: "music.note") {
                page(title: "Fritid") {
                    MusicCard()
                    SportsCard()
                    WishListCard()
                }
            }
            Tab("Filer", systemImage: "folder.fill") {
                page(title: "Filer") {
                    ShelfCard()
                    PhotosCard()
                    LocalFilesCard()
                    DropboxCard(folders: store.folders)
                }
            }
        }
        .tabViewStyle(.sidebarAdaptable)   // sidepanel på Mac og iPad, fanelinje på iPhone
        .tabBarMinimizeBehavior(.onScrollDown)
        .task(id: "\(google.signedIn)\(dropbox.signedIn)") {
            await store.refresh()
            withAnimation(.easeOut(duration: 0.35)) { ready = true }
        }
        .onChange(of: phase) { _, p in
            if p == .active { Task { await store.refresh(); await SyncEngine.shared.sync() }; SyncEngine.shared.start() }
            if p == .background { SyncEngine.shared.stop() }
        }
        .task { SyncEngine.shared.start() }
        .sheet(isPresented: $showSettings) { SettingsView() }
    }

    func page<C: View>(title: String? = nil, @ViewBuilder content: () -> C) -> some View {
        page(title: title, header: { EmptyView() }, content: content)
    }

    /// Én fane: bakgrunn, glasskort i en rullbar kolonne (flere kolonner på brede skjermer som Mac), tannhjul øverst til høyre.
    func page<H: View, C: View>(title: String? = nil, @ViewBuilder header: () -> H, @ViewBuilder content: () -> C) -> some View {
        NavigationStack {
            ZStack {
                HubBackground().onTapGesture { hideKeyboard() }.allowsHitTesting(!isMac)
                ScrollView {
                    GlassEffectContainer(spacing: 16) {
                        VStack(spacing: 16) {
                            if let title {
                                Text(title).font(.largeTitle.bold())
                                    .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 8)
                            }
                            header()
                            CardColumns { content() }
                        }
                        .frame(maxWidth: 1500)
                        .frame(maxWidth: .infinity)
                        .padding(.horizontal, 16)
                        .padding(.bottom, 32)
                        .background {
                            // Trykk utenfor lukker tastaturet på iPhone. På Mac stjal dette klikkene fra knappene.
                            if !isMac { Color.clear.contentShape(.rect).onTapGesture { hideKeyboard() } }
                        }
                    }
                }
                .refreshable { await store.refresh() }
                .scrollDismissesKeyboard(.immediately)
            }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showSettings = true } label: { Image(systemName: "gearshape") }
                        .keyboardShortcut(",", modifiers: .command)
                }
            }
            .navigationDestination(for: DropboxEntry.self) { DropboxFolderView(folder: $0) }
        }
    }
}

@MainActor func hideKeyboard() {
    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
}

struct HeaderView: View {
    var body: some View {
        TimelineView(.everyMinute) { ctx in
            VStack(alignment: .leading, spacing: 2) {
                Text(ctx.date.formatted(.dateTime.weekday(.wide).day().month(.wide)).uppercased())
                    .font(.footnote.weight(.semibold)).foregroundStyle(Hub.red)
                Text("\(greeting(ctx.date)), Oliver")
                    .font(.largeTitle.bold())
                Text(ctx.date.formatted(date: .omitted, time: .shortened))
                    .font(.system(size: 56, weight: .thin)).monospacedDigit()
                    .contentTransition(.numericText())
                    .animation(.snappy, value: ctx.date)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 8)
        }
    }
    func greeting(_ d: Date) -> String {
        switch Calendar.current.component(.hour, from: d) {
        case 5..<11: "God morgen"
        case 11..<18: "Hei"
        case 18..<23: "God kveld"
        default: "God natt"
        }
    }
}

struct CalendarCard: View {
    let events: [HubEvent]
    @State private var showAll = false
    @ObservedObject private var colors = DayColorStore.shared

    var days: [(Date, [HubEvent])] {
        let cal = Calendar.current
        let groups = Dictionary(grouping: events) { cal.startOfDay(for: $0.start) }
        return groups.keys.sorted().map { ($0, groups[$0]!.sorted { $0.start < $1.start }) }
    }

    var body: some View {
        let all = days
        let shown = showAll ? all : Array(all.prefix(4))
        GlassCard(title: "Neste 30 dager", symbol: "calendar", tint: Hub.red) {
            if all.isEmpty {
                Text("Ingen avtaler de neste 30 dagene.").font(.subheadline).foregroundStyle(.secondary)
            }
            ForEach(shown.indices, id: \.self) { i in
                let day = shown[i].0, items = shown[i].1
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(dayTitle(day).uppercased())
                            .foregroundStyle(Calendar.current.isDateInToday(day) ? Hub.red : .secondary)
                        if let m = colors.mark(for: day) {
                            Text(m.label.isEmpty ? DayColors.name(m.color).uppercased() : m.label.uppercased())
                                .padding(.horizontal, 6).padding(.vertical, 1)
                                .foregroundStyle(DayColors.color(m.color))
                                .background(DayColors.color(m.color).opacity(0.18), in: .capsule)
                        }
                        Spacer()
                        Text("UKE \(day.isoWeek)").foregroundStyle(.tertiary)
                    }
                    .font(.caption.weight(.bold))
                    ForEach(items) { e in
                        HStack(alignment: .top, spacing: 10) {
                            Capsule().fill(Hub.red).frame(width: 3, height: 32)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(e.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                                Text("\(e.allDay ? "Hele dagen" : e.start.formatted(date: .omitted, time: .shortened))\(e.place.map { " · \($0)" } ?? "")")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                        }
                    }
                }
                .padding(.top, 4)
            }
            HStack {
                if all.count > 4 {
                    Button(showAll ? "Vis færre" : "Vis alle \(all.count) dager") {
                        withAnimation(.snappy) { showAll.toggle() }
                    }
                }
                Spacer()
                NavigationLink { MonthCalendarView() } label: {
                    Label("Utvid", systemImage: "calendar")
                }
            }
            .font(.subheadline.weight(.semibold)).foregroundStyle(Hub.red)
        }
    }

    func dayTitle(_ d: Date) -> String {
        let cal = Calendar.current
        if cal.isDateInToday(d) { return "I dag" }
        if cal.isDateInTomorrow(d) { return "I morgen" }
        return d.formatted(.dateTime.weekday(.wide).day().month(.wide).locale(Locale(identifier: "nb_NO")))
    }
}

struct MailCard: View {
    let mail: [HubMail]
    var body: some View {
        GlassCard(title: "Innboks", symbol: "envelope.fill", tint: Hub.blue) {
            ForEach(mail.prefix(5)) { m in MailRow(m: m, compact: true) }
            HStack {
                Spacer()
                NavigationLink { InboxView() } label: { Label("Utvid", systemImage: "tray.full") }
                    .font(.subheadline.weight(.semibold)).foregroundStyle(Hub.blue)
            }
        }
    }
}

struct MailRow: View {
    let m: HubMail
    var compact = false
    var body: some View {
        NavigationLink { MailDetailView(gid: m.gid) } label: {
            HStack(alignment: .top, spacing: 8) {
                Circle().fill(m.unread ? Hub.blue : .clear).frame(width: 8, height: 8).padding(.top, 6)
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Text(m.from).font(.subheadline.weight(m.unread ? .bold : .semibold)).lineLimit(1)
                        Spacer()
                        if let d = m.date {
                            Text(Calendar.current.isDateInToday(d) ? d.formatted(date: .omitted, time: .shortened)
                                 : d.formatted(.dateTime.day().month(.abbreviated)))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Text(m.subject).font(.caption).lineLimit(1)
                    if !compact && !m.snippet.isEmpty {
                        Text(m.snippet).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    }
                }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(m.gid.isEmpty)
    }
}

struct InboxView: View {
    @State private var mails: [HubMail] = []
    @State private var replyTo: HubMail?
    @State private var archived: (HubMail, Int)?
    @State private var actionError: String?
    @State private var next: String?
    @State private var loading = false
    @State private var failed = false
    @State private var started = false

    var body: some View {
        ZStack {
            HubBackground()
            List {
                ForEach(mails) { m in
                    MailRow(m: m)
                        .listRowBackground(Hub.tile(0.35))
                        .swipeActions(edge: .leading, allowsFullSwipe: true) {
                            Button { replyTo = m } label: { Label("Svar", systemImage: "sparkles") }
                                .tint(Hub.blue)
                        }
                        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                            Button { Task { await archive(m) } } label: { Label("Arkiver", systemImage: "archivebox") }
                                .tint(.purple)
                            Button { Task { await toggleRead(m) } } label: {
                                Label(m.unread ? "Lest" : "Ulest", systemImage: m.unread ? "envelope.open" : "envelope.badge")
                            }
                            .tint(.gray)
                        }
                        .contextMenu {
                            Button { replyTo = m } label: { Label("Svar med assistenten", systemImage: "sparkles") }
                            Button { Task { await toggleRead(m) } } label: {
                                Label(m.unread ? "Merk som lest" : "Merk som ulest", systemImage: m.unread ? "envelope.open" : "envelope.badge")
                            }
                            Button { Task { await archive(m) } } label: { Label("Arkiver", systemImage: "archivebox") }
                        }
                        .disabled(m.gid.isEmpty)
                        .onAppear { if m.id == mails.last?.id { Task { await more() } } }
                }
                if loading { HStack { Spacer(); ProgressView(); Spacer() }.listRowBackground(Color.clear) }
                if failed { Text("Kunne ikke hente e-post.").foregroundStyle(.secondary) }
            }
            .scrollContentBackground(.hidden)
            .refreshable { await reload() }
        }
        .navigationTitle("Innboks")
        .navigationDestination(item: $replyTo) { m in MailDetailView(gid: m.gid, startReply: true) }
        .safeAreaInset(edge: .bottom) {
            if let a = archived {
                HStack {
                    Text("Arkiverte «\(a.0.subject)»").font(.subheadline).lineLimit(1)
                    Spacer()
                    Button("Angre") { Task { await undoArchive() } }.font(.subheadline.weight(.semibold))
                }
                .padding(14)
                .glassEffect(.regular, in: .capsule)
                .padding()
                .transition(.move(edge: .bottom).combined(with: .opacity))
            } else if let actionError {
                Text(actionError).font(.caption).padding(12)
                    .glassEffect(.regular, in: .capsule).padding()
            }
        }
        .sensoryFeedback(.success, trigger: archived?.0.id)
        .task { if !started { started = true; await reload() } }
    }

    func toggleRead(_ m: HubMail) async {
        guard let i = mails.firstIndex(where: { $0.id == m.id }) else { return }
        let read = mails[i].unread
        mails[i].unread.toggle()
        do { try await GoogleAPI.setRead(m.gid, read); actionError = nil }
        catch { if let j = mails.firstIndex(where: { $0.id == m.id }) { mails[j].unread = !read }; showError() }
    }

    func archive(_ m: HubMail) async {
        guard let i = mails.firstIndex(where: { $0.id == m.id }) else { return }
        withAnimation { _ = mails.remove(at: i); archived = (m, i) }
        do {
            try await GoogleAPI.archive(m.gid); actionError = nil
            try? await Task.sleep(for: .seconds(5))
            if archived?.0.id == m.id { withAnimation { archived = nil } }
        } catch {
            withAnimation { mails.insert(m, at: min(i, mails.count)); archived = nil }
            showError()
        }
    }

    func undoArchive() async {
        guard let a = archived else { return }
        let m = a.0, i = a.1
        withAnimation { mails.insert(m, at: min(i, mails.count)); archived = nil }
        try? await GoogleAPI.unarchive(m.gid)
    }

    func showError() {
        actionError = "Fikk ikke endret e-posten. Logg ut og inn av Google i ⚙︎ for å gi appen den nye tilgangen."
        Task { try? await Task.sleep(for: .seconds(6)); actionError = nil }
    }

    func reload() async {
        next = nil; mails = []
        await more(force: true)
    }

    func more(force: Bool = false) async {
        guard !loading, force || next != nil else { return }
        loading = true; defer { loading = false }
        do {
            let (page, token) = try await GoogleAPI.inboxPage(count: 25, pageToken: next)
            mails += page; next = token; failed = false
        } catch { failed = true }
    }
}

struct MusicCard: View {
    @ObservedObject private var spotify = SpotifyAuth.shared
    @State private var tab = 0
    @State private var tracks: [HubTrack] = []
    @State private var now: (HubTrack, Bool)?
    @State private var failed = false
    @Environment(\.openURL) private var openURL

    var body: some View {
        GlassCard(title: "Musikk", symbol: "music.note", tint: Hub.pink) {
            if !spotify.signedIn {
                Text("Logg inn med Spotify under ⚙︎ for å se hva du hører på.")
                    .font(.subheadline).foregroundStyle(.secondary)
            } else {
                if let np = now, case let (t, playing) = np {
                    Button { if let u = t.url { openURL(u) } } label: {
                        HStack(spacing: 12) {
                            cover(t.image, size: 56)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(playing ? "SPILLES NÅ" : "SIST PÅ")
                                    .font(.caption2.weight(.bold)).foregroundStyle(Hub.pink)
                                Text(t.name).font(.subheadline.weight(.semibold)).lineLimit(1)
                                Text(t.artist).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                            Spacer()
                            if playing {
                                Image(systemName: "waveform").foregroundStyle(Hub.pink)
                                    .symbolEffect(.variableColor.iterative)
                            }
                        }
                    }.buttonStyle(.plain)
                }
                Picker("", selection: $tab) {
                    Text("Sist spilt").tag(0); Text("Mest spilt").tag(1); Text("Artister").tag(2)
                }.pickerStyle(.segmented)
                if failed { Text("Kunne ikke hente fra Spotify.").font(.caption).foregroundStyle(Hub.red) }
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: .top, spacing: 12) {
                        ForEach(tracks) { t in
                            Button { if let u = t.url { openURL(u) } } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    cover(t.image, size: 110, round: tab == 2)
                                    Text(t.name).font(.caption.weight(.semibold)).lineLimit(1)
                                    Text(t.artist).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                                }.frame(width: 110)
                            }.buttonStyle(.plain)
                        }
                    }
                }
            }
        }
        .task(id: "\(tab)-\(spotify.signedIn)") { await load() }
        .task(id: spotify.signedIn) {
            while !Task.isCancelled && spotify.signedIn {
                if let n = try? await SpotifyAPI.nowPlaying() { now = n }
                try? await Task.sleep(for: .seconds(30))
            }
        }
    }

    func load() async {
        guard spotify.signedIn else { tracks = []; return }
        do { tracks = try await SpotifyAPI.load(SpotifyAPI.Tab(rawValue: tab) ?? .recent); failed = false }
        catch { failed = true }
    }

    func cover(_ url: URL?, size: CGFloat, round: Bool = false) -> some View {
        AsyncImage(url: url) { img in img.resizable().scaledToFill() } placeholder: {
            Rectangle().fill(Hub.pink.gradient.opacity(0.5))
                .overlay(Image(systemName: "music.note").foregroundStyle(.white))
        }
        .frame(width: size, height: size)
        .clipShape(round ? AnyShape(Circle()) : AnyShape(RoundedRectangle(cornerRadius: size > 80 ? 14 : 8)))
    }
}

struct DropboxCard: View {
    let folders: [HubFolder]
    @ObservedObject private var dbx = DropboxAuth.shared
    var body: some View {
        GlassCard(title: "Dropbox", symbol: "shippingbox.fill", tint: Color(red: 0, green: 0.38, blue: 1)) {
            if !dbx.signedIn {
                Text("Logg inn med Dropbox under ⚙︎ for å se mappene dine.")
                    .font(.subheadline).foregroundStyle(.secondary)
            } else {
                ForEach(folders) { f in
                    NavigationLink(value: DropboxEntry(name: f.name, path: f.path, isFolder: true, modified: f.modified)) {
                        folderRow(f.name, f.modified)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }
}

func folderRow(_ name: String, _ modified: Date?) -> some View {
    HStack(spacing: 10) {
        Image(systemName: "folder.fill").font(.title3).foregroundStyle(Color(red: 0.36, green: 0.66, blue: 0.98))
        VStack(alignment: .leading) {
            Text(name).font(.subheadline.weight(.semibold)).lineLimit(1)
            if let modified {
                Text("Endret " + modified.formatted(.relative(presentation: .named)))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        Spacer()
        Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
    }
    .contentShape(.rect)
}

struct DropboxFolderView: View {
    let folder: DropboxEntry
    @State private var items: [DropboxEntry] = []
    @State private var failed = false
    @Environment(\.openURL) private var openURL

    var body: some View {
        ZStack {
            HubBackground()
            List {
                if failed { Text("Kunne ikke hente mappen.").foregroundStyle(.secondary) }
                ForEach(items) { e in
                    if e.isFolder {
                        NavigationLink(value: e) { folderRow(e.name, e.modified) }
                    } else {
                        Button { openURL(DropboxAPI.webURL(e)) } label: {
                            Label {
                                VStack(alignment: .leading) {
                                    Text(e.name).lineLimit(1)
                                    if let m = e.modified {
                                        Text(m.formatted(date: .abbreviated, time: .shortened))
                                            .font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                            } icon: { Image(systemName: "doc") }
                        }
                        .foregroundStyle(.primary)
                    }
                }
            }
            .scrollContentBackground(.hidden)
        }
        .navigationTitle(folder.name)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { openURL(DropboxAPI.webURL(folder)) } label: { Image(systemName: "arrow.up.forward.app") }
            }
        }
        .task {
            do { items = try await DropboxAPI.list(folder.path); failed = false } catch { failed = true }
        }
    }
}

/// Kortene i én kolonne på iPhone, og i 2–3 kolonner (murverk) når skjermen er bred, som på Mac.
struct CardColumns<Content: View>: View {
    @ViewBuilder var content: Content
    @State private var width: CGFloat = 0
    var columns: Int { width > 1250 ? 3 : width > 760 ? 2 : 1 }
    var body: some View {
        MasonryLayout(columns: columns, spacing: 16) { content }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            .animation(.snappy, value: columns)
    }
}

struct MasonryLayout: Layout {
    var columns: Int
    var spacing: CGFloat

    private func arrange(_ width: CGFloat, _ subviews: Subviews) -> (frames: [CGRect], height: CGFloat) {
        let n = max(1, columns)
        let colW = (width - spacing * CGFloat(n - 1)) / CGFloat(n)
        var heights = Array(repeating: CGFloat(0), count: n)
        var frames: [CGRect] = []
        for v in subviews {
            let h = v.sizeThatFits(ProposedViewSize(width: colW, height: nil)).height
            if h < 0.5 { frames.append(.zero); continue }   // tomme kort (f.eks. skjult «På denne dagen»)
            let c = heights.indices.min { heights[$0] < heights[$1] } ?? 0
            let y = heights[c] == 0 ? 0 : heights[c] + spacing
            frames.append(CGRect(x: CGFloat(c) * (colW + spacing), y: y, width: colW, height: h))
            heights[c] = y + h
        }
        return (frames, heights.max() ?? 0)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let w = proposal.width ?? 390
        return CGSize(width: w, height: arrange(w, subviews).height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let (frames, _) = arrange(bounds.width, subviews)
        for (v, f) in zip(subviews, frames) {
            v.place(at: CGPoint(x: bounds.minX + f.minX, y: bounds.minY + f.minY), anchor: .topLeading,
                    proposal: ProposedViewSize(width: f.width == 0 ? bounds.width : f.width, height: f.height == 0 ? nil : f.height))
        }
    }
}
