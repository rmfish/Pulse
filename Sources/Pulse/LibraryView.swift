import SwiftUI

private enum Section: String {
    case library = "音乐库"
    case search = "搜索"
    case nowPlaying = "正在播放"
    case artists = "艺人"
    case albums = "专辑"
    case recentlyAdded = "最近添加"
    case recentlyPlayed = "最近播放"
    case songs = "歌曲"
    case genres = "类型"
    case downloads = "已下载"
    case playlists = "所有播放列表"
    case favorites = "喜爱歌曲"
    case discovery = "新发现"
    case radio = "广播"

    var icon: String {
        switch self {
        case .library: "house"
        case .search: "magnifyingglass"
        case .nowPlaying: "music.note"
        case .artists: "music.mic"
        case .albums: "square.stack"
        case .recentlyAdded, .recentlyPlayed: "clock"
        case .songs: "music.note"
        case .genres: "guitars"
        case .downloads: "arrow.down.circle"
        case .playlists: "square.grid.3x3"
        case .favorites: "star.fill"
        case .discovery: "square.grid.2x2"
        case .radio: "dot.radiowaves.left.and.right"
        }
    }
}

private struct PlaybackPanelLayout<Content: View>: View, Animatable {
    nonisolated var width: CGFloat
    @ViewBuilder var content: (CGFloat) -> Content

    nonisolated var animatableData: CGFloat {
        get { width }
        set { width = newValue }
    }

    var body: some View {
        // A subpixel spring remainder should not keep the outgoing panel mounted.
        content(width >= 0.25 ? width : 0)
    }
}

struct LibraryView: View {
    let library: Library
    let playback: Playback
    @Environment(\.openWindow) private var openWindow
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Binding var pendingSongReveal: SongRevealRequest?
    @Binding var externalSongLocation: SongLocationRequest?
    @Binding var playbackPresentation: PlaybackPresentation?
    @Environment(\.dismissWindow) private var dismissPlaybackWindow
    @LocalState private var requestsFullScreenPlayback = false
    @LocalState private var activeSongReveal: SongRevealRequest?
    @LocalState private var section = Section.library
    @LocalState private var returnsToHome = false
    @LocalState private var selected: Album?
    @LocalState private var selectsFirstAlbumTrack = false
    @LocalState private var albumSongReveal: SongRevealRequest?
    @LocalState private var selectedArtist: Artist?
    @LocalState private var songLocation: SongLocationRequest?
    @LocalState private var songLocationTask: Task<Void, Never>?
    @LocalState private var songLocationIssue: String?
    @LocalState private var playlistLookupSong: SongRevealRequest?
    @LocalState private var selectedPlaylist: MusicPlaylist?
    @LocalState private var sidebarPlayback: SidebarPlaylistPlayback?
    @LocalState private var sidebarPlaybackIssue: String?
    @LocalState private var copyingPlaylist = false
    @LocalState private var playlistToDelete: MusicPlaylist?
    @LocalState private var confirmsSidebarPlaylistDeletion = false
    @LocalState private var deletingSidebarPlaylist = false
    @LocalState private var sidebarPlaylists: [MusicPlaylist] = []
    @LocalState private var playlistDropTarget: String?
    @LocalState private var newPlaylistDropTarget = false
    @LocalState private var addingSidebarTracks = false
    @LocalState private var homeFeaturedLimit = 9
    @LocalState private var showsDiscoverySongs = false
    @LocalState private var homeFrequent: (session: UUID, albums: [Album])?
    @LocalState private var homeDownloadedAlbums: [Album] = []
    @LocalState private var homeDownloadedRecent: [Album] = []
    @LocalState private var homeDownloadSession: UUID?
    @LocalState private var homeAlbumRequest: HomeAlbumRequest?
    @LocalState private var homeAlbumInfo: Album?
    @LocalState private var homeAlbumIssue: String?
    @LocalState private var homeEditablePlaylists: (session: UUID, result: Result<[MusicPlaylist], Error>)?
    @LocalState private var homePlaylistRetry = 0
    @AppStorage("sidebarPlaylistPins") private var sidebarPlaylistPins = Data()
    @LocalState private var pinnedPlaylistDropTarget: String?
    @LocalState private var playlistReveal: PlaylistReveal?
    @LocalState private var newPlaylistRequest: NewPlaylistRequest?

    private struct HomeAlbumRequest: Identifiable {
        enum Mode {
            case play, shuffle, next, createPlaylist, addToPlaylist(String)

            var editsPlaylists: Bool {
                switch self {
                case .createPlaylist, .addToPlaylist: true
                case .play, .shuffle, .next: false
                }
            }
        }

        let id = UUID()
        let album: Album
        let mode: Mode
        let playbackItemID: UUID
        let sessionID: UUID
    }

    private var createPlaylistAction: (() -> Void)? {
        guard let client = library.client, !library.restoredOffline else { return nil }
        return {
            guard library.client?.sessionID == client.sessionID, !library.restoredOffline else { return }
            newPlaylistRequest = NewPlaylistRequest(client: client)
        }
    }
    @LocalState private var connecting = false
    @LocalState private var immersivePanel: PlaybackPanelKind?
    @LocalState private var hasOpenedImmersiveWithSong = false
    @LocalState private var playerPanel: PlaybackPanelKind?
    @LocalState private var lastPlayerPanel: PlaybackPanelKind?
    @LocalState private var queueExpansionRequest = 0
    @LocalState private var immersivePresented = false
    private static let defaultSidebarWidth: CGFloat = 200
    @AppStorage("sidebarWidth") private var sidebarWidth = Double(defaultSidebarWidth)
    @AppStorage("hiddenSidebarLibraryItems") private var hiddenSidebarLibraryItems = 0
    @AppStorage("sidebarPlaylistsExpanded") private var sidebarPlaylistsExpanded = true
    @LocalState private var editingSidebarLibrary = false
    @LocalState private var hoveringSidebarLibrary = false
    @FocusState private var sidebarEditFocused: Bool
    @FocusState private var playlistGroupFocused: Bool
    @LocalState private var hoveringPlaylistGroup = false
    @GestureState private var sidebarDragTranslation: CGFloat = 0
    @LocalState private var query = ""
    @LocalState private var searchFocusRequested = false
    @LocalState private var submittedSearch = ""
    @LocalState private var searchGenre: MusicGenre?
    @LocalState private var detailArtist: Artist?
    @LocalState private var detailPlaylist: PlaylistReveal?
    @LocalState private var detailHistory: [DetailOrigin] = []

    @LocalState private var detailID = UUID()

    private struct DetailOrigin: Identifiable {
        let id: UUID
        let album: Album?
        let artist: Artist?
        let playlist: PlaylistReveal?
        let selectsFirstTrack: Bool
        let songReveal: SongRevealRequest?
    }

    private struct SidebarPin: Codable, Identifiable {
        enum Kind: String, Codable { case playlist, album, artist, song }

        let kind: Kind
        let itemID: String
        var title: String? = nil
        var artwork: String? = nil
        var song: Song? = nil
        var id: String { kind.rawValue + "-" + itemID }
    }

    private struct SidebarPlaylistRequest: Equatable {
        let session: UUID?
        let revision: Int
        let offlineDownloadRevision: Int?
    }

    private struct SidebarPlaylistPlayback: Identifiable {
        enum Mode { case play, shuffle, next, download }

        let id = UUID()
        let playlistID: String
        let mode: Mode
    }

    private enum SidebarLibraryItem: Int, CaseIterable, Identifiable {
        case recent, artists, albums, songs, genres, downloads

        var id: Self { self }
        var mask: Int { 1 << rawValue }
        var visibleByDefault: Bool { self != .genres && self != .downloads }
        var section: Section {
            switch self {
            case .recent: .recentlyAdded
            case .artists: .artists
            case .albums: .albums
            case .songs: .songs
            case .genres: .genres
            case .downloads: .downloads
            }
        }
        var title: String { section.rawValue }
        var icon: String { section.icon }
    }

    var body: some View {
        libraryContent
            .focusedSceneValue(\.librarySearchAction, librarySearchAction)
            .background {
                MainWindowChrome(queueExpansionRequest: queueExpansionRequest, animated: !reduceMotion,
                                 fullScreenPlayback: requestsFullScreenPlayback) {
                    setImmersivePresented(false)
                }
            }
            .alert("部分歌曲无法下载", isPresented: downloadIssuePresented) {
                Button("好", role: .cancel) {}
            } message: {
                Text(library.downloadIssue ?? "")
            }
    }

    private var libraryLayout: some View {
        GeometryReader { geometry in
            let panelWidth = MainPlaybackPanelLayout.width(windowWidth: geometry.size.width)
            let hasPanel = playerPanel != nil && library.client != nil
            // Use the same interpolated width for the panel clip and the surrounding layout.
            PlaybackPanelLayout(width: hasPanel ? panelWidth : 0) { visiblePanelWidth in
                let availableWidth = geometry.size.width - visiblePanelWidth
                let maximum = min(340, max(160, availableWidth - 510))
                let restingWidth = min(maximum, max(160, sidebarWidth))
                let width = min(maximum, max(160, restingWidth + sidebarDragTranslation))
                let playerInset = PlayerBar.horizontalInset(windowWidth: geometry.size.width)
                HStack(spacing: 0) {
                    sidebar.frame(width: width)
                    sidebarDivider(width: width, restingWidth: restingWidth, maximum: maximum)
                    HStack(spacing: 0) {
                        content(lyricsOverlayWidth: (playerPanel ?? lastPlayerPanel) == .lyrics ? visiblePanelWidth : 0)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .contentMargins(.bottom, PlayerBar.scrollClearance, for: .scrollContent)
                        .overlay(alignment: .bottom) {
                            GeometryReader { playerArea in
                                let playerWidth = min(PlayerBar.maximumWidth, playerArea.size.width)
                                PlayerBar(library: library, playback: playback, showNowPlaying: openNowPlaying, showLyrics: {
                                    togglePlayerPanel(.lyrics)
                                }, showQueue: {
                                    togglePlayerPanel(.queue)
                                }, activePanel: playerPanel, availableWidth: playerWidth)
                                .frame(width: playerWidth)
                                .frame(maxWidth: .infinity)
                            }
                            .frame(height: PlayerBar.height)
                            .padding(.horizontal, playerInset)
                            .padding(.bottom, PlayerBar.bottomSpacing)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)

                        Color.clear
                            .frame(width: visiblePanelWidth)
                            .overlay(alignment: .leading) {
                                if visiblePanelWidth > 0, let kind = playerPanel ?? lastPlayerPanel,
                                   let client = library.client {
                                    HStack(spacing: 0) {
                                        Divider()
                                            .frame(width: MainPlaybackPanelLayout.separatorWidth)
                                        PlaybackPanel(kind: kind, client: client, playback: playback)
                                            .frame(width: panelWidth - MainPlaybackPanelLayout.separatorWidth)
                                            .id(kind)
                                            .transition(.identity)
                                    }
                                    .frame(width: panelWidth)
                                    .disabled(!hasPanel)
                                    .allowsHitTesting(hasPanel)
                                    .accessibilityHidden(!hasPanel)
                                    .transition(.identity)
                                }
                            }
                            .clipped()
                    }
                    .background(Color(nsColor: .textBackgroundColor))
                }
            }
            .animation(reduceMotion ? nil : .smooth(duration: 0.32), value: hasPanel)
        }
        .ignoresSafeArea(.container, edges: .top)
        .disabled(immersivePresented)
        .allowsHitTesting(!immersivePresented)
        .accessibilityHidden(immersivePresented)
        .overlay {
            if immersivePresented, let client = library.client, let song = playback.current {
                NowPlayingView(song: song, client: client, playback: playback, panel: $immersivePanel) {
                    setImmersivePresented(false)
                }
                .ignoresSafeArea(.container, edges: .top)
                .transition(reduceMotion ? .identity : .move(edge: .bottom))
            }
        }
    }

    private var libraryLayoutObservers: some View {
        libraryLayout
        .onChange(of: playback.current == nil) { _, isEmpty in
            if isEmpty { setImmersivePresented(false) }
        }
        .onChange(of: playback.canSetPlaybackOrder) { _, hasSong in
            guard !hasSong else { return }
            if playerPanel == .lyrics { playerPanel = nil }
            if immersivePanel == .lyrics { immersivePanel = nil }
        }
        .focusedSceneValue(\.playbackPanelActions, playbackPanelActions)
        .tint(.pulse)
        .environment(library)
        .environment(\.openCreatedPlaylist, openPlaylist)
        .environment(\.createEmptyPlaylist, createPlaylistAction)
        .focusedSceneValue(\.createEmptyPlaylist, createPlaylistAction)
        .modifier(PlaylistFilePresenter(client: library.client) { playlist, song in
            library.playlistRevision += 1
            if let playlist { openPlaylist(playlist, song: song) }
        })
        .sheet(item: $newPlaylistRequest) { request in
            PlaylistCreationSheet(client: request.client, songs: request.songs)
                .environment(library)
                .environment(\.openCreatedPlaylist, openPlaylist)
        }
        .environment(\.showSongInLibrary, showSongLocation)
        .environment(\.showPlaybackSongLocation, showSongLocation)
        .environment(\.songPinActions, songPinActions)
        .onChange(of: externalSongLocation?.id, initial: true) {
            guard let request = externalSongLocation else { return }
            externalSongLocation = nil
            showSongLocation(request)
        }
        .onDisappear(perform: cancelSongLocation)
        .alert("无法定位到资料库", isPresented: Binding(
            get: { songLocationIssue != nil }, set: { if !$0 { songLocationIssue = nil } }
        )) {
            Button("好", role: .cancel) {}
        } message: {
            Text(songLocationIssue ?? "")
        }
        .task(id: library.client.map { "\($0.sessionID)/\(library.restoredOffline)" }) {
            if let client = library.client { await library.loadFavorites(using: client) }
        }
        .sheet(item: $playlistLookupSong) { request in
            playlistLookupSheet(for: request)
        }
        .sheet(isPresented: $connecting) {
            ConnectionForm(library: library, playback: playback)
                .tint(.pulse)
        }
    }

    private var libraryContent: some View {
        libraryLayoutObservers
        .onChange(of: pendingSongReveal?.id, initial: true) {
            guard let request = pendingSongReveal else { return }
            pendingSongReveal = nil
            guard let client = library.client, request.sessionID == client.sessionID else { return }
            if let albumTrack = request.albumTrack {
                if section != .albums { navigate(.albums) }
                showSongLocation(SongLocationRequest(song: request.song, location: .album, albumTrack: albumTrack))
                return
            }
            navigate(.songs)
            activeSongReveal = request
        }
        .onChange(of: playbackPresentation, initial: true) { _, presentation in
            guard let presentation else { return }
            playbackPresentation = nil
            guard playback.current != nil, library.client != nil else { return }
            requestsFullScreenPlayback = presentation == .fullScreen
            openNowPlaying()
        }
        .task(id: SidebarPlaylistRequest(session: library.client?.sessionID, revision: library.playlistRevision,
                                        offlineDownloadRevision: library.restoredOffline ? library.downloadRevision : nil)) {
            guard let client = library.client else { return }
            let offline = library.restoredOffline
            let playlists = offline ? OfflineAudio.playlistSnapshots(using: client)
                : try? await client.playlists()
            guard let playlists, !Task.isCancelled, library.client?.sessionID == client.sessionID,
                  library.restoredOffline == offline else { return }
            var seen = Set<String>()
            let uniquePlaylists = playlists.filter { seen.insert($0.id).inserted }
            sidebarPlaylists = uniquePlaylists.sorted {
                $0.name.localizedStandardCompare($1.name) == .orderedAscending
            }
        }
        .task(id: sidebarPlayback?.id) {
            if let sidebarPlayback { await playSidebarPlaylist(sidebarPlayback) }
        }
        .alert("无法完成播放列表操作", isPresented: Binding(
            get: { sidebarPlaybackIssue != nil }, set: { if !$0 { sidebarPlaybackIssue = nil } }
        )) {
            Button("好", role: .cancel) { sidebarPlaybackIssue = nil }
        } message: {
            Text(sidebarPlaybackIssue ?? "")
        }
        .confirmationDialog("删除「\(playlistToDelete?.name ?? "")」？",
                            isPresented: $confirmsSidebarPlaylistDeletion, presenting: playlistToDelete) { playlist in
            Button("从资料库删除", role: .destructive) {
                Task { await deleteSidebarPlaylist(playlist) }
            }
        } message: { _ in
            Text("播放列表中的歌曲会保留在资料库中。")
        }
        .onChange(of: library.client?.sessionID) {
            confirmsSidebarPlaylistDeletion = false
            playlistToDelete = nil
            playlistDropTarget = nil
            newPlaylistDropTarget = false
            playlistLookupSong = nil
            sidebarPlaylists = []
            sidebarPlayback = nil
            sidebarPlaybackIssue = nil
            navigate(library.restoredOffline ? .downloads : .library)
            playerPanel = nil
            immersivePanel = nil
            hasOpenedImmersiveWithSong = false
            query = ""
            submittedSearch = ""
            searchGenre = nil
        }
        .animation(.easeInOut(duration: 0.18), value: section)
    }

    @ViewBuilder
    private func playlistLookupSheet(for request: SongRevealRequest) -> some View {
        if let client = library.client {
            let song = request.song
            PlaylistSongLookup(client: client,
                               song: song,
                               sourcePlaylistID: request.playlistTrack?.playlistID) { playlist in
                guard library.client?.sessionID == client.sessionID else { return }
                if library.downloadedMusicOnly, !library.restoredOffline,
                   OfflineAudio.file(for: song, using: client) == nil {
                    library.selectMusicScope(downloadedOnly: false)
                }
                playlistLookupSong = nil
                openPlaylistContaining(playlist, song: song, playlistTrack: request.playlistTrack)
            }
        }
    }

    private var downloadIssuePresented: Binding<Bool> {
        Binding(get: { library.downloadIssue != nil }, set: { presented in
            if !presented { library.downloadIssue = nil }
        })
    }

    private var sidebar: some View {
        let pins = currentPins
        let pinnedPlaylistIDs = Set(pins.filter { $0.kind == .playlist }.map(\.itemID))
        let playlistsByID = Dictionary(sidebarPlaylists.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let visiblePins = pins.filter { $0.kind != .playlist || playlistsByID[$0.itemID] != nil }
        return VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    VStack(spacing: 1) {
                        sidebarItem(.search)
                        sidebarItem(.library)
                        sidebarItem(.discovery)
                        sidebarItem(.radio)
                    }
                    sidebarGroup("资料库", editable: true) {
                        ForEach(SidebarLibraryItem.allCases) { item in
                            sidebarLibraryRow(item)
                        }
                    }
                    .onHover { hoveringSidebarLibrary = $0 }
                    if !visiblePins.isEmpty {
                        sidebarGroup("置顶") {
                            ForEach(visiblePins) { pin in
                                pinnedRow(pin) {
                                    switch pin.kind {
                                    case .playlist:
                                        if let playlist = playlistsByID[pin.itemID] {
                                            sidebarPlaylistRow(playlist, pinned: true)
                                        }
                                    case .album:
                                        pinnedAlbumRow(pin)
                                    case .artist:
                                        pinnedArtistRow(pin)
                                    case .song:
                                        if let song = pin.song { pinnedSongRow(pin, song: song) }
                                    }
                                }
                            }
                        }
                    }
                    sidebarGroup("播放列表", expanded: $sidebarPlaylistsExpanded) {
                        sidebarItem(.playlists)
                        sidebarItem(.favorites)
                        ForEach(sidebarPlaylists.filter { !pinnedPlaylistIDs.contains($0.id) }) { playlist in
                            sidebarPlaylistRow(playlist, pinned: false)
                        }
                    }
                }
            }
            .scrollIndicators(.never)
            if !library.activeDownloadIDs.isEmpty {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Button("正在下载 \(library.activeDownloadIDs.count) 首") {
                        openWindow(id: "download-activity")
                    }
                    .buttonStyle(.plain)
                    .font(MusicTypography.metadata)
                    .lineLimit(1)
                    .help("打开活动")
                    Spacer(minLength: 2)
                    Button("停止所有下载", systemImage: "xmark.circle", action: library.stopDownloads)
                        .labelStyle(.iconOnly)
                        .buttonStyle(.plain)
                        .help("停止所有下载")
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
            }
            Button { connecting = true } label: {
                HStack(spacing: 9) {
                    Image(systemName: "waveform")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 31, height: 31)
                        .background(Color(red: 0.43, green: 0.47, blue: 0.67).gradient, in: Circle())
                    Text("Navidrome").font(MusicTypography.itemTitle)
                    Spacer()
                    Image(systemName: "gearshape").foregroundStyle(.secondary)
                }
                .padding(.horizontal, 11)
                .frame(height: 42)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("服务器设置")
            .padding(.bottom, 13)
        }
        .padding(10)
        .padding(.top, 42)
        .background(.regularMaterial)
        .overlay(alignment: .top) {
            WindowDragRegion().frame(height: 42)
        }
    }

    private func sidebarGroup<Rows: View>(_ title: String, editable: Bool = false,
                                         expanded: Binding<Bool>? = nil,
                                         @ViewBuilder rows: () -> Rows) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack {
                if let expanded {
                    Button {
                        setSidebarGroup(expanded, expanded: !expanded.wrappedValue)
                    } label: {
                        HStack {
                            Text(title)
                            Spacer()
                            Image(systemName: expanded.wrappedValue ? "chevron.down" : "chevron.right")
                                .opacity(hoveringPlaylistGroup || playlistGroupFocused || !expanded.wrappedValue ? 1 : 0)
                                .accessibilityHidden(true)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .focused($playlistGroupFocused)
                    .reservesPlaybackKeys()
                    .onKeyPress(keys: [.leftArrow, .rightArrow], phases: .down) { press in
                        guard press.modifiers.isEmpty else { return .ignored }
                        setSidebarGroup(expanded, expanded: press.key == .rightArrow)
                        return .handled
                    }
                    .onHover { hoveringPlaylistGroup = $0 }
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityValue(expanded.wrappedValue ? "已展开" : "已折叠")
                    .accessibilityHint(expanded.wrappedValue ? "折叠播放列表" : "展开播放列表")
                    .overlay {
                        if newPlaylistDropTarget {
                            RoundedRectangle(cornerRadius: 5).strokeBorder(Color.pulse.opacity(0.8), lineWidth: 2)
                                .allowsHitTesting(false)
                        }
                    }
                    .dropDestination(for: QueueDrop.self) { items, _ in
                        acceptSidebarTracks(items, into: nil)
                    } isTargeted: { targeted in
                        newPlaylistDropTarget = targeted && library.client != nil && !library.restoredOffline
                    }
                } else {
                    Text(title).accessibilityAddTraits(.isHeader)
                }
                if editable {
                    Spacer()
                    Button(editingSidebarLibrary ? "完成" : "编辑") {
                        editingSidebarLibrary.toggle()
                    }
                    .buttonStyle(.plain)
                    .focused($sidebarEditFocused)
                    .reservesPlaybackKeys()
                    .accessibilityLabel(editingSidebarLibrary ? "完成编辑资料库" : "编辑资料库")
                    .opacity(editingSidebarLibrary || hoveringSidebarLibrary || sidebarEditFocused ? 1 : 0)
                    .disabled(library.client == nil)
                }
            }
            .font(MusicTypography.sidebarGroup)
            .foregroundStyle(.secondary)
            .padding(.leading, 6)
            .padding(.bottom, 3)
            if expanded?.wrappedValue != false { rows() }
        }
        .padding(.top, 16)
    }

    private func setSidebarGroup(_ group: Binding<Bool>, expanded: Bool) {
        guard group.wrappedValue != expanded else { return }
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) {
            group.wrappedValue = expanded
        }
    }

    @ViewBuilder private func sidebarLibraryRow(_ item: SidebarLibraryItem) -> some View {
        let visible = (hiddenSidebarLibraryItems & item.mask == 0) == item.visibleByDefault
        if editingSidebarLibrary {
            Toggle(isOn: Binding(
                get: { (hiddenSidebarLibraryItems & item.mask == 0) == item.visibleByDefault },
                set: { visible in
                    if visible == item.visibleByDefault { hiddenSidebarLibraryItems &= ~item.mask }
                    else { hiddenSidebarLibraryItems |= item.mask }
                }
            )) {
                HStack(spacing: 7) {
                    Image(systemName: item.icon)
                        .font(.system(size: 16))
                        .foregroundStyle(Color.pulse)
                        .frame(width: 20)
                        .accessibilityHidden(true)
                    Text(item.title).font(MusicTypography.sidebarRow)
                }
            }
            .toggleStyle(.checkbox)
            .padding(.leading, 14)
            .frame(height: 31)
        } else if visible || (item == .downloads && (library.downloadedMusicOnly || section == .downloads)) {
            sidebarItem(item.section)
        }
    }

    private var pinScope: String? {
        library.client.map { $0.server.absoluteString + "\n" + $0.username }
    }

    private var savedPins: [String: [SidebarPin]] {
        if let pins = try? JSONDecoder().decode([String: [SidebarPin]].self, from: sidebarPlaylistPins) {
            return pins
        }
        let legacy = (try? JSONDecoder().decode([String: [String]].self, from: sidebarPlaylistPins)) ?? [:]
        return legacy.mapValues { $0.map { SidebarPin(kind: .playlist, itemID: $0) } }
    }

    private var currentPins: [SidebarPin] {
        guard let pinScope else { return [] }
        return savedPins[pinScope] ?? []
    }

    private func togglePin(_ pin: SidebarPin) {
        guard let pinScope else { return }
        var pins = savedPins
        var entries = pins[pinScope] ?? []
        if let index = entries.firstIndex(where: { $0.id == pin.id }) {
            entries.remove(at: index)
        } else {
            entries.append(pin)
        }
        pins[pinScope] = entries.isEmpty ? nil : entries
        savePins(pins)
    }

    private func savePins(_ pins: [String: [SidebarPin]]) {
        if let data = try? JSONEncoder().encode(pins) { sidebarPlaylistPins = data }
    }

    private func pinnedAlbumRow(_ pin: SidebarPin) -> some View {
        let title = pin.title ?? "专辑"
        return sidebarLink(title, symbol: "square.stack", artwork: pin.artwork,
                           selected: selected?.id == pin.itemID) {
            let album = Album(id: pin.itemID, name: title, artist: nil, coverArt: pin.artwork, year: nil, song: nil)
            navigate(.albums)
            openAlbum(album)
        }
        .contextMenu {
            pinOrderMenu(pin)
            Button("取消置顶专辑", systemImage: "pin.slash") { togglePin(pin) }
        }
    }

    private func pinnedArtistRow(_ pin: SidebarPin) -> some View {
        let title = pin.title ?? "艺人"
        return sidebarLink(title, symbol: "music.mic", artwork: pin.artwork,
                           selected: section == .artists && selected == nil && selectedArtist?.id == pin.itemID) {
            navigate(.artists)
            selectedArtist = Artist(id: pin.itemID, name: title, coverArt: pin.artwork, albumCount: nil, album: nil)
        }
        .contextMenu {
            pinOrderMenu(pin)
            Button("取消置顶艺人", systemImage: "pin.slash") { togglePin(pin) }
        }
    }

    private var songPinActions: SongPinActions? {
        guard library.client != nil else { return nil }
        let songIDs = Set(currentPins.filter { $0.kind == .song }.map(\.itemID))
        return SongPinActions(isPinned: { songIDs.contains($0.id) }, toggle: { song in
            togglePin(SidebarPin(kind: .song, itemID: song.id, song: song))
        })
    }

    private func pinnedSongRow(_ pin: SidebarPin, song: Song) -> some View {
        sidebarLink(song.title, symbol: "music.note", artwork: song.coverArt,
                    selected: section == .songs && activeSongReveal?.song.id == song.id) {
            navigate(.songs)
            activeSongReveal = SongRevealRequest(song: song)
        }
        .contextMenu {
            pinOrderMenu(pin)
            Button("取消置顶歌曲", systemImage: "pin.slash") { togglePin(pin) }
        }
    }

    private func pinnedRow<Content: View>(_ pin: SidebarPin, @ViewBuilder content: () -> Content) -> some View {
        let prefix = "pulse-playlist-pin:" + (library.client?.sessionID.uuidString ?? "") + ":"
        return content()
            .overlay {
                if pinnedPlaylistDropTarget == pin.id {
                    Capsule().strokeBorder(Color.pulse.opacity(0.7), lineWidth: 1)
                        .allowsHitTesting(false)
                }
            }
            .draggable(prefix + pin.id)
            .accessibilityAction(named: "向上移动置顶项目") { movePinByOne(pin, forward: false) }
            .accessibilityAction(named: "向下移动置顶项目") { movePinByOne(pin, forward: true) }
            .dropDestination(for: String.self) { items, location in
                guard items.count == 1, let item = items.first, item.hasPrefix(prefix) else { return false }
                let sourceID = String(item.dropFirst(prefix.count))
                return movePin(sourceID, beside: pin.id, after: location.y >= 15.5)
            } isTargeted: { targeted in
                if targeted { pinnedPlaylistDropTarget = pin.id }
                else if pinnedPlaylistDropTarget == pin.id { pinnedPlaylistDropTarget = nil }
            }
            .accessibilityIdentifier("pinned-" + pin.id)
    }

    private func adjacentPin(to pin: SidebarPin, forward: Bool) -> SidebarPin? {
        let playlistIDs = Set(sidebarPlaylists.map(\.id))
        let visible = currentPins.filter { $0.kind != .playlist || playlistIDs.contains($0.itemID) }
        guard let index = visible.firstIndex(where: { $0.id == pin.id }) else { return nil }
        let destination = index + (forward ? 1 : -1)
        return visible.indices.contains(destination) ? visible[destination] : nil
    }

    private func movePinByOne(_ pin: SidebarPin, forward: Bool) {
        guard let neighbor = adjacentPin(to: pin, forward: forward) else { return }
        _ = movePin(pin.id, beside: neighbor.id, after: forward)
    }

    @ViewBuilder private func pinOrderMenu(_ pin: SidebarPin) -> some View {
        Button("向上移动", systemImage: "chevron.up") { movePinByOne(pin, forward: false) }
            .disabled(adjacentPin(to: pin, forward: false) == nil)
        Button("向下移动", systemImage: "chevron.down") { movePinByOne(pin, forward: true) }
            .disabled(adjacentPin(to: pin, forward: true) == nil)
        Divider()
    }

    private func movePin(_ sourceID: String, beside targetID: String, after: Bool) -> Bool {
        guard let pinScope, sourceID != targetID else { return false }
        var pins = savedPins
        guard var ids = pins[pinScope],
              let source = ids.firstIndex(where: { $0.id == sourceID }),
              let target = ids.firstIndex(where: { $0.id == targetID }) else { return false }
        ids.move(fromOffsets: IndexSet(integer: source), toOffset: target + (after ? 1 : 0))
        pins[pinScope] = ids
        savePins(pins)
        return true
    }

    private func sidebarPlaylistRow(_ playlist: MusicPlaylist, pinned: Bool) -> some View {
        let editable = library.client.map { canDropTracks(into: playlist, using: $0) } ?? false
        let artwork = library.restoredOffline
            ? library.client.flatMap { OfflineAudio.playlistArtworkID(playlist, using: $0) }
            : playlist.coverArt
        return sidebarLink(playlist.name, symbol: "music.note.list", artwork: artwork,
                           selected: section == .playlists && selectedPlaylist?.id == playlist.id) {
            openPlaylist(playlist, song: nil)
        }
        .contextMenu {
            if pinned { pinOrderMenu(SidebarPin(kind: .playlist, itemID: playlist.id)) }
            playlistActions(playlist)
        }
        .onKeyPress(.delete) {
            guard selectedPlaylist?.id == playlist.id, canDeleteSidebarPlaylist(playlist) else { return .ignored }
            requestSidebarPlaylistDeletion(playlist)
            return .handled
        }
        .overlay {
            if editable, playlistDropTarget == playlist.id {
                Capsule().strokeBorder(Color.pulse.opacity(0.8), lineWidth: 2)
                    .allowsHitTesting(false)
            }
        }
        .dropDestination(for: QueueDrop.self) { items, _ in
            acceptSidebarTracks(items, into: playlist)
        } isTargeted: { targeted in
            if targeted && editable { playlistDropTarget = playlist.id }
            else if playlistDropTarget == playlist.id { playlistDropTarget = nil }
        }
    }

    private func acceptSidebarTracks(_ items: [QueueDrop], into playlist: MusicPlaylist?) -> Bool {
        guard !addingSidebarTracks, let client = library.client, canDropTracks(into: playlist, using: client),
              !items.isEmpty, items.allSatisfy({ $0.session == client.sessionID }) else { return false }
        addingSidebarTracks = true
        Task { await addSidebarTracks(items, to: playlist, using: client) }
        return true
    }

    private func canDropTracks(into playlist: MusicPlaylist?, using client: Navidrome) -> Bool {
        library.client?.sessionID == client.sessionID && !library.restoredOffline
            && (playlist == nil ? newPlaylistRequest == nil : playlist?.owner == nil || playlist?.owner == client.username)
    }

    private func addSidebarTracks(_ items: [QueueDrop], to playlist: MusicPlaylist?, using client: Navidrome) async {
        defer { addingSidebarTracks = false }
        do {
            var songs: [Song] = []
            for item in items {
                guard canDropTracks(into: playlist, using: client) else { return }
                songs += try await item.songs(using: client, downloadedOnly: library.downloadedMusicOnly)
            }
            guard canDropTracks(into: playlist, using: client) else { return }
            let tracks = library.scopedSongs(songs, using: client)
            guard !tracks.isEmpty else { throw PulseError(message: "没有可添加到播放列表的曲目。") }
            if let playlist {
                try await client.addToPlaylist(id: playlist.id, songIDs: tracks.map(\.id))
                guard library.client?.sessionID == client.sessionID else { return }
                defer {
                    if library.client?.sessionID == client.sessionID { library.playlistRevision += 1 }
                }
                do {
                    _ = try await client.playlist(id: playlist.id)
                } catch {
                    throw PulseError(message: "曲目已提交，但无法刷新播放列表的本机快照。\(error.localizedDescription)")
                }
            } else {
                newPlaylistRequest = NewPlaylistRequest(client: client, songs: tracks)
            }
        } catch {
            if library.client?.sessionID == client.sessionID {
                sidebarPlaybackIssue = error.localizedDescription
            }
        }
    }

    @ViewBuilder private func playlistActions(_ playlist: MusicPlaylist) -> some View {
        let pin = SidebarPin(kind: .playlist, itemID: playlist.id)
        let pinned = currentPins.contains { $0.id == pin.id }
        Button("播放", systemImage: "play.fill") { requestSidebarPlayback(playlist, mode: .play) }
            .disabled(playlist.songCount == 0)
        Button("随机播放", systemImage: "shuffle") { requestSidebarPlayback(playlist, mode: .shuffle) }
            .disabled(playlist.songCount == 0)
        Divider()
        Button(pinned ? "取消置顶播放列表" : "置顶播放列表", systemImage: pinned ? "pin.slash" : "pin") {
            togglePin(pin)
        }
        Button("下载", systemImage: "arrow.down") { requestSidebarPlayback(playlist, mode: .download) }
            .disabled(library.restoredOffline || playlist.songCount == 0)
        Divider()
        Button("插播", systemImage: "text.line.first.and.arrowtriangle.forward") {
            requestSidebarPlayback(playlist, mode: .next)
        }
        .disabled(playlist.songCount == 0)
        Button("复制", systemImage: "plus.square.on.square") {
            Task { await copyPlaylist(playlist) }
        }
        .disabled(library.restoredOffline || copyingPlaylist)
        Button("在新窗口中打开", systemImage: "macwindow") {
            guard let client = library.client else { return }
            openWindow(id: "playlist-detail", value: PlaylistWindowRequest(
                sessionID: client.sessionID, playlistID: playlist.id
            ))
        }
        let shareText = [playlist.name, playlist.comment]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n")
        ShareLink(item: shareText) {
            Label("分享", systemImage: "square.and.arrow.up")
        }
        if let client = library.client, !library.restoredOffline,
           playlist.owner == nil || playlist.owner == client.username {
            Divider()
            Button("从资料库删除", systemImage: "trash", role: .destructive) {
                requestSidebarPlaylistDeletion(playlist)
            }
            .disabled(deletingSidebarPlaylist)
        }
    }

    private func canDeleteSidebarPlaylist(_ playlist: MusicPlaylist) -> Bool {
        guard let client = library.client, !library.restoredOffline, !deletingSidebarPlaylist else { return false }
        return playlist.owner == nil || playlist.owner == client.username
    }

    private func requestSidebarPlaylistDeletion(_ playlist: MusicPlaylist) {
        guard canDeleteSidebarPlaylist(playlist) else { return }
        playlistToDelete = playlist
        confirmsSidebarPlaylistDeletion = true
    }

    private func deleteSidebarPlaylist(_ playlist: MusicPlaylist) async {
        guard let client = library.client, canDeleteSidebarPlaylist(playlist),
              playlistToDelete?.id == playlist.id else { return }
        playlistToDelete = nil
        deletingSidebarPlaylist = true
        defer {
            deletingSidebarPlaylist = false
            if library.client?.sessionID == client.sessionID { library.playlistRevision += 1 }
        }
        do {
            try await client.deletePlaylist(id: playlist.id)
            guard library.client?.sessionID == client.sessionID else { return }
            sidebarPlaylists.removeAll { $0.id == playlist.id }
            let pin = SidebarPin(kind: .playlist, itemID: playlist.id)
            if currentPins.contains(where: { $0.id == pin.id }) { togglePin(pin) }
            if selectedPlaylist?.id == playlist.id { navigate(.playlists) }
            removeDeletedPlaylistFromHistory(playlist.id)
        } catch {
            if library.client?.sessionID == client.sessionID { sidebarPlaybackIssue = error.localizedDescription }
        }
    }

    private func copyPlaylist(_ summary: MusicPlaylist) async {
        guard let client = library.client, !library.restoredOffline, !copyingPlaylist else { return }
        copyingPlaylist = true
        defer { copyingPlaylist = false }
        sidebarPlaybackIssue = nil
        do {
            async let original = client.playlist(id: summary.id)
            async let catalog = client.playlists()
            let (playlist, existing) = try await (original, catalog)
            guard library.client?.sessionID == client.sessionID, !library.restoredOffline,
                  !Task.isCancelled else { return }
            let name = Self.copyName(for: playlist.name, existingNames: Set(existing.map(\.name)))
            let tracks = playlist.entry ?? []
            let created = try await client.createPlaylist(name: name, songs: tracks)
            guard library.client?.sessionID == client.sessionID else { return }
            library.playlistRevision += 1
            guard !library.restoredOffline, !Task.isCancelled else { return }
            guard let created else {
                throw PulseError(message: "服务器已接受复制请求，但未返回副本编号。请在侧栏查看结果。")
            }
            let description = playlist.comment.flatMap { $0.isEmpty ? nil : $0 }
            if let description {
                do {
                    try await client.updatePlaylistInfo(id: created.id, name: nil, comment: description, isPublic: nil)
                    if library.client?.sessionID == client.sessionID { library.playlistRevision += 1 }
                } catch {
                    throw PulseError(message: "副本已创建，但描述保存失败：\(error.localizedDescription)")
                }
            }
            guard library.client?.sessionID == client.sessionID, !library.restoredOffline,
                  !Task.isCancelled else { return }
            let copy = try await client.playlist(id: created.id)
            guard library.client?.sessionID == client.sessionID, !library.restoredOffline,
                  !Task.isCancelled else { return }
            guard (copy.entry ?? []).map(\.id) == tracks.map(\.id) else {
                throw PulseError(message: "副本已创建，但服务器返回的曲目或顺序与原列表不同。请在侧栏查看副本。")
            }
            if let description, copy.comment != description {
                throw PulseError(message: "副本已创建，但服务器返回的描述与原列表不同。请在侧栏查看副本。")
            }
        } catch {
            if !Task.isCancelled, library.client?.sessionID == client.sessionID {
                sidebarPlaybackIssue = error.localizedDescription
            }
        }
    }

    private static func copyName(for original: String, existingNames: Set<String>) -> String {
        let base = original + " 副本"
        var name = base
        var suffix = 2
        while existingNames.contains(name) {
            name = "\(base) \(suffix)"
            suffix += 1
        }
        return name
    }

    private func sidebarItem(_ item: Section) -> some View {
        let selected = section == item && (item != .playlists || selectedPlaylist == nil)
        return sidebarLink(item == .library ? "主页" : item.rawValue, symbol: item.icon,
                           favoritesArtwork: item == .favorites, selected: selected) {
            if item == .nowPlaying { openNowPlaying() }
            else { navigate(item) }
        }
    }

    private func sidebarLink(_ label: String, symbol: String, artwork: String? = nil,
                             favoritesArtwork: Bool = false, selected: Bool = false,
                             action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 7) {
                Group {
                    if favoritesArtwork {
                        FavoritesCover(size: 20, cornerRadius: 4)
                    } else if let artwork, !artwork.isEmpty {
                        Artwork(client: library.client, id: artwork, size: 20, cornerRadius: 4)
                    } else {
                        Image(systemName: symbol)
                            .font(.system(size: 16))
                            .foregroundStyle(Color.pulse)
                    }
                }
                .frame(width: 20)
                .accessibilityHidden(true)
                Text(label).font(MusicTypography.sidebarRow)
                    .fontWeight(selected ? .semibold : .regular)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .foregroundStyle(.primary)
            .padding(.leading, 18)
            .padding(.trailing, 10)
            .frame(height: 31)
            .background(selected ? Color.primary.opacity(0.10) : .clear, in: RoundedRectangle(cornerRadius: 8))
            .contentShape(RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .disabled(library.client == nil)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func sidebarDivider(width: CGFloat, restingWidth: CGFloat, maximum: CGFloat) -> some View {
        Rectangle()
            .fill(.separator)
            .frame(width: 1)
            .overlay {
                Color.clear
                    .frame(width: 10)
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 2, coordinateSpace: .global)
                            .updating($sidebarDragTranslation) { value, translation, _ in
                                translation = value.translation.width
                            }
                            .onEnded { value in
                                saveSidebarWidth(restingWidth + value.translation.width,
                                                 current: restingWidth, maximum: maximum)
                            }
                    )
                    .simultaneousGesture(TapGesture(count: 2).onEnded {
                        sidebarWidth = Self.defaultSidebarWidth
                    })
                    .help("拖动调整侧栏宽度，连按两次恢复默认宽度")
                    .onHover { hovering in
                        if hovering { NSCursor.resizeLeftRight.set() }
                        else { NSCursor.arrow.set() }
                    }
            }
            .focusable(!immersivePresented)
            .focusEffectDisabled()
            .reservesPlaybackKeys()
            .onKeyPress(keys: [.leftArrow, .rightArrow], phases: [.down, .repeat]) { press in
                guard press.modifiers.isEmpty else { return .ignored }
                let step: CGFloat = press.key == .leftArrow ? -10 : 10
                saveSidebarWidth(restingWidth + step, current: restingWidth, maximum: maximum)
                return .handled
            }
            .accessibilityElement()
            .accessibilityLabel("侧栏宽度")
            .accessibilityValue("\(Int(width)) 点")
            .accessibilityAction(named: "恢复默认宽度") {
                sidebarWidth = Self.defaultSidebarWidth
            }
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: saveSidebarWidth(restingWidth + 10, current: restingWidth, maximum: maximum)
                case .decrement: saveSidebarWidth(restingWidth - 10, current: restingWidth, maximum: maximum)
                @unknown default: break
                }
            }
    }

    private func saveSidebarWidth(_ proposed: CGFloat, current: CGFloat, maximum: CGFloat) {
        let adjusted = min(maximum, max(160, proposed))
        if adjusted != current { sidebarWidth = adjusted }
    }

    private var header: some View {
        HStack {
            Text(section == .library ? "主页" : section.rawValue).font(MusicTypography.pageTitle)
            Spacer()
            if section == .nowPlaying {
                Button { navigate(.search) } label: {
                    Image(systemName: "magnifyingglass")
                }
                .buttonStyle(.borderless)
                .help("搜索")
                .accessibilityLabel("搜索")
            }
        }
        .font(MusicTypography.body)
        .padding(.horizontal, section == .library || section == .discovery || section == .radio ? 34 : 26)
        .frame(height: 58)
        .padding(.top, section == .radio ? 41 : 0)
        .background {
            if section != .radio { WindowDragRegion() }
        }
        .overlay(alignment: .top) {
            if section == .radio {
                browseSearchBar
            }
        }
        .focusedSceneValue(\.canRefreshHome, section == .library && baseSectionIsActive && !library.downloadedMusicOnly)
    }

    private var browseSearchBar: some View {
        LibraryBrowseSearchBar { term in
            searchGenre = nil
            query = term
            submittedSearch = term
            navigate(.search)
        }
    }

    private var showsBaseSection: Bool { selected == nil && detailArtist == nil && detailPlaylist == nil }
    private var baseSectionIsActive: Bool { showsBaseSection && !immersivePresented }

    @ViewBuilder private func content(lyricsOverlayWidth: CGFloat) -> some View {
        if let client = library.client {
            VStack(spacing: 0) {
                if (section == .search && library.restoredOffline) ||
                    (library.downloadedMusicOnly && [.library, .songs, .albums, .recentlyAdded, .recentlyPlayed, .artists, .genres, .playlists, .favorites].contains(section)) {
                    downloadedScopeNotice
                }
                if ![.library, .songs, .playlists, .favorites, .artists, .albums, .recentlyAdded, .recentlyPlayed, .genres, .downloads, .search, .discovery].contains(section) {
                    header
                }
                sectionContent(client, lyricsOverlayWidth: lyricsOverlayWidth)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .opacity(showsBaseSection ? 1 : 0)
            .disabled(!baseSectionIsActive)
            .allowsHitTesting(baseSectionIsActive)
            .accessibilityHidden(!baseSectionIsActive)
            .overlay {
                ZStack {
                    ForEach(detailHistory + [currentDetail]) { detail in
                        let isVisible = detail.id == detailID
                        let isActive = isVisible && !immersivePresented
                        if detail.album != nil || detail.artist != nil || detail.playlist != nil {
                            VStack(spacing: 0) {
                                if library.downloadedMusicOnly { downloadedScopeNotice }
                                if let album = detail.album {
                                    albumDetail(album, client: client, selectsFirstTrack: detail.selectsFirstTrack,
                                                songReveal: detail.songReveal, isVisible: isActive)
                                        .id(detail.songReveal?.id)
                                } else if let artist = detail.artist {
                                    ContextualArtistDetail(artist: artist, client: client, playback: playback,
                                                           openAlbum: openAlbum, back: backFromDetail,
                                                           isPinned: currentPins.contains { $0.kind == .artist && $0.itemID == artist.id },
                                                           togglePin: { toggleArtistPin(artist) }, isVisible: isActive)
                                } else if let reveal = detail.playlist {
                                    PlaylistDetail(client: client, playback: playback, playlistID: reveal.playlist.id,
                                                   reveal: reveal.song, initialPlaylist: reveal.playlist, back: backFromDetail) {
                                        removeDeletedPlaylistFromHistory(reveal.playlist.id)
                                    }
                                }
                            }
                            .opacity(isVisible ? 1 : 0)
                            .disabled(!isActive)
                            .allowsHitTesting(isActive)
                            .accessibilityHidden(!isActive)
                        }
                    }
                }
            }
        } else {
            ViewThatFits(in: .vertical) {
                connectionPrompt.fixedSize(horizontal: false, vertical: true)
                ScrollView {
                    connectionPrompt.frame(maxWidth: .infinity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var connectionPrompt: some View {
        VStack(spacing: 17) {
            Image(systemName: "waveform")
                .font(.system(size: 50, weight: .light))
                .foregroundStyle(.white)
                .frame(width: 112, height: 112)
                .background(
                    LinearGradient(colors: [Color(red: 1, green: 0.38, blue: 0.54), .pulse, Color(red: 0.58, green: 0.12, blue: 0.47)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing),
                    in: RoundedRectangle(cornerRadius: 29)
                )
                .shadow(color: .pulse.opacity(0.27), radius: 28, y: 14)
                .padding(.bottom, 12)
            Text("你的音乐，随时开播。")
                .font(MusicTypography.pageTitle)
            Text("连接 Navidrome，在 Mac 上聆听你的私人曲库。")
                .foregroundStyle(.secondary)
            if let issue = library.issue {
                Text(issue).foregroundStyle(.secondary).font(.callout)
            }
            Button("连接音乐库") { connecting = true }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(library.busy)
            if !library.username.isEmpty {
                Button("重试已保存的连接") {
                    Task { await library.retrySavedConnection() }
                }
                .buttonStyle(.glass)
                .disabled(library.busy)
            }
            Text(library.address)
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
        }
        .padding(30)
        .multilineTextAlignment(.center)
    }

    private var downloadedScopeNotice: some View {
        HStack(spacing: 7) {
            Text("仅显示已下载的音乐").foregroundStyle(.secondary)
            Button(library.restoredOffline ? "重新连接" : "显示所有音乐") {
                if library.client?.hasCredentials == false {
                    connecting = true
                } else {
                    library.selectMusicScope(downloadedOnly: false)
                }
            }
                .buttonStyle(.plain)
                .foregroundStyle(Color.pulse)
                .disabled(library.restoredOffline && library.busy)
            if library.restoredOffline, let issue = library.issue {
                Text(issue).foregroundStyle(.secondary).lineLimit(1).help(issue)
            }
        }
        .font(MusicTypography.metadata)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 20)
        .padding(.top, 4)
    }

    @ViewBuilder private func sectionContent(_ client: Navidrome, lyricsOverlayWidth: CGFloat) -> some View {
        switch section {
        case .library, .recentlyPlayed, .albums, .recentlyAdded, .favorites:
            homeAndRelatedPages(client, lyricsOverlayWidth: lyricsOverlayWidth)
        case .search:
            SearchPage(draft: $query, submitted: $submittedSearch, genre: $searchGenre,
                       client: client, playback: playback, playlists: sidebarPlaylists,
                       openAlbum: openAlbum, openArtist: openArtistDetail,
                       openPlaylist: { openPlaylistContaining($0, song: nil) }, isVisible: baseSectionIsActive,
                       focusRequested: $searchFocusRequested)
                .id(client.sessionID)
        case .nowPlaying:
            ContentUnavailableView("暂无播放", systemImage: "music.note",
                                   description: Text("从专辑或搜索结果选择一首歌。"))
        case .artists:
            let pinnedArtists = Set(currentPins.filter { $0.kind == .artist }.map(\.itemID))
            ArtistsPage(client: client, playback: playback, selection: $selectedArtist, openAlbum: openAlbum,
                        isPinned: { pinnedArtists.contains($0.id) }, togglePin: toggleArtistPin,
                        isVisible: baseSectionIsActive)
        case .songs:
            LibrarySongsPage(client: client, playback: playback, reveal: activeSongReveal,
                             paginationEnabled: baseSectionIsActive)
                .id(client.sessionID)
        case .genres:
            LibraryGenresPage(client: client, playback: playback, openAlbum: openAlbum, isVisible: baseSectionIsActive)
                .id(client.sessionID)
        case .downloads:
            DownloadedSongsPage(client: client, playback: playback)
                .id(client.sessionID)
        case .playlists:
            PlaylistsPage(client: client, playback: playback, openFavorites: { navigate(.favorites) },
                          reveal: playlistReveal, selection: $selectedPlaylist,
                          playlistActions: playlistActions)
                .id(client.sessionID)
        case .discovery:
            DiscoveryPage(client: client, playback: playback, isVisible: baseSectionIsActive,
                          lyricsOverlayWidth: lyricsOverlayWidth,
                          showsSongShelf: $showsDiscoverySongs,
                          openAlbum: openAlbum, showAlbumInLibrary: showAlbumInLibrary,
                          isPinned: { album in
                              currentPins.contains { $0.kind == .album && $0.itemID == album.id }
                          }, togglePin: toggleAlbumPin) {
                browseSearchBar
            }
                .id(client.sessionID)
        case .radio:
            RadioPage(client: client, playback: playback, lyricsOverlayWidth: lyricsOverlayWidth)
                .id(client.sessionID)
        }
    }

    private func homeAndRelatedPages(_ client: Navidrome, lyricsOverlayWidth: CGFloat) -> some View {
        let keepsHome = section == .recentlyPlayed || returnsToHome
        let back: (() -> Void)?
        if keepsHome {
            back = { returnToHome() }
        } else {
            back = nil
        }
        return ZStack {
            if section == .library || keepsHome {
                catalog(client, lyricsOverlayWidth: lyricsOverlayWidth)
                    .opacity(section == .library ? 1 : 0)
                    .disabled(!homeIsActive)
                    .allowsHitTesting(homeIsActive)
                    .accessibilityHidden(!homeIsActive)
            }
            switch section {
            case .recentlyPlayed:
                libraryAlbums(client, mode: .recentlyPlayed, back: back)
            case .recentlyAdded:
                libraryAlbums(client, mode: .recentlyAdded, back: back)
            case .albums:
                libraryAlbums(client, mode: .catalog, back: back)
            case .favorites:
                FavoritesPage(library: library, client: client, playback: playback, back: back) { artist in
                    navigate(.artists)
                    selectedArtist = artist
                }
                .id(client.sessionID)
            default:
                EmptyView()
            }
        }
    }

    private func libraryAlbums(_ client: Navidrome, mode: LibraryAlbumsPage.Mode,
                               back: (() -> Void)? = nil) -> some View {
        let pinnedAlbums = Set(currentPins.filter { $0.kind == .album }.map(\.itemID))
        return LibraryAlbumsPage(client: client, playback: playback, openAlbum: openAlbum,
                                 showAlbumInLibrary: showAlbumInLibrary, mode: mode,
                                 paginationEnabled: baseSectionIsActive, back: back,
                                 isPinned: { pinnedAlbums.contains($0.id) }, togglePin: toggleAlbumPin)
            .id(section)
            .id(client.sessionID)
    }

    private func albumDetail(_ album: Album, client: Navidrome, selectsFirstTrack: Bool,
                             songReveal: SongRevealRequest?, isVisible: Bool) -> some View {
        AlbumDetail(album: album, client: client, playback: playback,
                    selectsFirstTrack: selectsFirstTrack, songReveal: songReveal, back: backFromDetail,
                    openArtist: openArtistDetail, openAlbum: openAlbum,
                    isPinned: currentPins.contains { $0.kind == .album && $0.itemID == album.id },
                    togglePin: toggleAlbumPin, isVisible: isVisible)
    }

    private var currentDetail: DetailOrigin {
        DetailOrigin(id: detailID, album: selected, artist: detailArtist, playlist: detailPlaylist,
                     selectsFirstTrack: selectsFirstAlbumTrack, songReveal: albumSongReveal)
    }

    private func rememberDetail() {
        detailHistory.append(currentDetail)
        detailID = UUID()
    }

    private func openArtistDetail(_ artist: Artist) {
        guard selected != nil || detailArtist?.id != artist.id else { return }
        rememberDetail()
        detailArtist = artist
        detailPlaylist = nil
        selected = nil
    }

    private func removeDeletedPlaylistFromHistory(_ playlistID: String) {
        detailHistory.removeAll { $0.playlist?.playlist.id == playlistID }
        if detailPlaylist?.playlist.id == playlistID {
            backFromDetail()
        }
    }

    private func backFromDetail() {
        let origin = detailHistory.popLast()
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) {
            detailID = origin?.id ?? UUID()
            detailArtist = origin?.artist
            detailPlaylist = origin?.playlist
            selected = origin?.album
            selectsFirstAlbumTrack = origin?.selectsFirstTrack ?? false
            albumSongReveal = origin?.songReveal
        }
    }

    private func toggleAlbumPin(_ album: Album) {
        togglePin(SidebarPin(kind: .album, itemID: album.id, title: album.name, artwork: album.coverArt))
    }

    private func toggleArtistPin(_ artist: Artist) {
        togglePin(SidebarPin(kind: .artist, itemID: artist.id, title: artist.name, artwork: artist.coverArt))
    }

    private var homeIsActive: Bool { section == .library && baseSectionIsActive }

    private func catalog(_ client: Navidrome, lyricsOverlayWidth: CGFloat) -> some View {
        let downloadsOnly = library.downloadedMusicOnly
        let localSnapshotIsCurrent = homeDownloadSession == client.sessionID
        let albums = downloadsOnly ? (localSnapshotIsCurrent ? homeDownloadedAlbums : []) : library.albums
        let recent = downloadsOnly ? (localSnapshotIsCurrent ? homeDownloadedRecent : []) : library.recentAlbums
        let frequent = !downloadsOnly && homeFrequent?.session == client.sessionID ? homeFrequent?.albums ?? [] : []
        let featured = Self.homeFeaturedAlbums(frequent: frequent, recent: recent, catalog: albums)
        let stations = downloadsOnly ? [] : (library.radioDirectory(using: client) ?? []).filter { $0.streamURL != nil }
        let canFetchMore = !downloadsOnly && library.hasMore && !library.busy && library.issue == nil
        return ScrollView {
            VStack(spacing: 0) {
                header
                VStack(alignment: .leading, spacing: 24) {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("专属精选推荐").font(MusicTypography.shelfTitle)
                            .padding(.horizontal, 34)
                            .padding(.top, 8)
                        ScrollView(.horizontal) {
                            LazyHStack(alignment: .top, spacing: 16) {
                                homeFavoritesCard
                                ForEach(featured.prefix(homeFeaturedLimit)) { album in
                                    featuredCard(album, client: client)
                                }
                                if !downloadsOnly {
                                    homeCatalogStatus(width: 208, height: 278)
                                }
                            }
                            .padding(.leading, 34)
                            .padding(.trailing, 34 + lyricsOverlayWidth)
                        }
                        .modifier(ScrollPageTrigger(
                            page: min(homeFeaturedLimit, featured.count),
                            enabled: homeIsActive && (homeFeaturedLimit < featured.count || canFetchMore),
                            axis: .horizontal
                        ) {
                            if homeFeaturedLimit < featured.count {
                                homeFeaturedLimit = min(featured.count, homeFeaturedLimit + 9)
                            } else if canFetchMore {
                                loadMoreHomeAlbums()
                            }
                        })
                        .scrollIndicators(.never)
                    }
                    if !recent.isEmpty || (!downloadsOnly && (library.recentPageIssue != nil || library.recentPageLoading)) {
                        homeAlbumShelf(recent, client: client, pagination: downloadsOnly ? .downloadedRecent : .recent,
                                       lyricsOverlayWidth: lyricsOverlayWidth) {
                            homeShelfLink("最近播放", destination: .recentlyPlayed)
                        }
                        .id("\(client.sessionID)/\(downloadsOnly)")
                    }
    
                    if !stations.isEmpty {
                        homeRadioShelf(stations, client: client, lyricsOverlayWidth: lyricsOverlayWidth)
                    }
    
                    ForEach(Self.homeAlbumGroups(albums), id: \.title) { group in
                        homeAlbumShelf(group.albums, client: client, pagination: downloadsOnly ? .none : .catalog,
                                       lyricsOverlayWidth: lyricsOverlayWidth) {
                            Text(group.title).font(MusicTypography.shelfTitle)
                        }
                    }
    
                    VStack(alignment: .leading, spacing: 16) {
                        if albums.isEmpty && (downloadsOnly || (!library.busy && library.issue == nil)) {
                            ContentUnavailableView(downloadsOnly ? "暂无已下载的专辑" : "还没有专辑", systemImage: "music.note")
                        }
                        if !albums.isEmpty {
                            HStack(spacing: 18) {
                                homeShelfLink(downloadsOnly ? "已下载专辑" : "全部专辑", destination: .albums)
                                homeShelfLink("最近添加", destination: .recentlyAdded)
                            }
                            AlbumGrid(albums: albums, client: client, open: openAlbum)
                        }
                        if !downloadsOnly, let issue = library.issue {
                            Text(issue).foregroundStyle(.secondary)
                            Button("重试") { Task { await library.retryAlbums() } }
                        }
                        if !downloadsOnly && library.busy {
                            ProgressView().controlSize(.small).frame(maxWidth: .infinity)
                        }
                    }
                    .padding(.horizontal, 34)
                    .padding(.trailing, lyricsOverlayWidth)
                }
                .padding(.top, 8)
                .padding(.bottom, PlayerBar.scrollClearance)
            }
        }
        .modifier(ScrollPageTrigger(page: library.albums.count,
                                    enabled: !downloadsOnly && homeIsActive && library.hasMore && !library.busy && library.issue == nil) {
            loadMoreHomeAlbums()
        })
        .contentMargins(.trailing, lyricsOverlayWidth, for: .scrollIndicators)
        .padding(.trailing, -lyricsOverlayWidth)
        .onChange(of: client.sessionID) { homeFeaturedLimit = 9 }
        .sheet(item: $homeAlbumInfo) { AlbumInfoView(album: $0, client: client) }
        .alert("无法完成专辑操作", isPresented: Binding(
            get: { homeAlbumIssue != nil },
            set: { if !$0 { homeAlbumIssue = nil } }
        )) {
            Button("好", role: .cancel) {}
        } message: {
            Text(homeAlbumIssue ?? "")
        }
        .task(id: homeIsActive ? homeAlbumRequest?.id : nil) {
            if homeIsActive, let request = homeAlbumRequest {
                await runHomeAlbumRequest(request, using: client)
            }
        }
        .task(id: homeIsActive && !library.restoredOffline
              ? "\(client.sessionID)/\(library.playlistRevision)/\(homePlaylistRetry)" : nil) {
            guard homeIsActive, !library.restoredOffline else { return }
            homeEditablePlaylists = nil
            do {
                let playlists = try await client.editablePlaylists()
                try Task.checkCancellation()
                guard canEditHomePlaylists(using: client) else { return }
                homeEditablePlaylists = (client.sessionID, .success(playlists))
            } catch {
                if !Task.isCancelled, canEditHomePlaylists(using: client) {
                    homeEditablePlaylists = (client.sessionID, .failure(error))
                }
            }
        }
        .onChange(of: downloadsOnly) { homeFeaturedLimit = 9 }
        .task(id: downloadsOnly ? nil : client.sessionID) {
            guard !downloadsOnly else { return }
            _ = try? await library.loadRadioDirectory(using: client)
        }
        .task(id: downloadsOnly ? nil : "\(client.sessionID)/\(playback.serverHistoryRevision)") {
            guard !downloadsOnly else { return }
            async let recentLoad: Void = library.fetchRecent(using: client)
            let frequent = try? await client.frequentAlbums()
            if !Task.isCancelled, !library.downloadedMusicOnly, library.client?.sessionID == client.sessionID,
               let frequent {
                homeFrequent = (client.sessionID, frequent)
            }
            await recentLoad
        }
        .task(id: downloadsOnly ? "\(client.sessionID)/\(library.downloadRevision)/\(playback.downloadHistoryRevision)" : nil) {
            guard downloadsOnly else { return }
            let local = OfflineAudio.albums(from: OfflineAudio.downloadedSongs(using: client))
            homeDownloadedAlbums = OfflineAudio.chronologicalAlbums(local, by: { $0.addedAt }, includesUndated: true)
            homeDownloadedRecent = OfflineAudio.chronologicalAlbums(
                local, by: { $0.lastPlayedAt }, includesUndated: false
            )
            homeDownloadSession = client.sessionID
        }
    }

    private static func homeFeaturedAlbums(frequent: [Album], recent: [Album], catalog: [Album]) -> [Album] {
        var seen: Set<String> = []
        return (frequent + recent + catalog).filter { seen.insert($0.id).inserted }
    }

    private static func homeAlbumGroups(_ albums: [Album]) -> [(title: String, albums: [Album])] {
        var keys: [String] = []
        var groups: [String: [Album]] = [:]
        for album in albums {
            guard let genre = album.genre?.trimmingCharacters(in: .whitespacesAndNewlines), !genre.isEmpty,
                  let year = album.originalReleaseDate?.year ?? album.year,
                  (1900...2099).contains(year) else { continue }
            let title = "\(year / 10 * 10) 年代 · \(genre)"
            if groups[title] == nil { keys.append(title) }
            groups[title, default: []].append(album)
        }
        return Array(keys.lazy.compactMap { title -> (title: String, albums: [Album])? in
            guard let group = groups[title], group.count >= 4 else { return nil }
            return (title, group)
        }.prefix(3))
    }

    private enum HomeShelfPagination {
        case none, recent, downloadedRecent, catalog
    }

    private struct RecentShelfScrollAnchor: ViewModifier {
        let albumIDs: [String]
        let stride: CGFloat
        let leadingInset: CGFloat
        @LocalState private var position = ScrollPosition()
        @LocalState private var offset: CGFloat = 0

        func body(content: Content) -> some View {
            content
                .scrollPosition($position)
                .onScrollGeometryChange(for: CGFloat.self) { albumIDs.isEmpty ? 0 : $0.visibleRect.minX } action: { _, value in
                    offset = value
                }
                .onChange(of: albumIDs) { old, new in
                    guard offset > 1, !old.isEmpty else { return }
                    let index = min(old.count - 1, max(0, Int((offset - leadingInset) / stride)))
                    let newIndices = Dictionary(new.enumerated().map { ($0.element, $0.offset) },
                                                uniquingKeysWith: { first, _ in first })
                    guard let anchor = old.indices.dropFirst(index).first(where: { newIndices[old[$0]] != nil })
                        ?? old.indices.prefix(index).reversed().first(where: { newIndices[old[$0]] != nil }),
                        let updatedIndex = newIndices[old[anchor]], updatedIndex != anchor else { return }
                    position.scrollTo(x: max(0, offset + CGFloat(updatedIndex - anchor) * stride))
                }
        }
    }

    private func homeAlbumShelf<Header: View>(_ albums: [Album], client: Navidrome,
                                              pagination: HomeShelfPagination,
                                              lyricsOverlayWidth: CGFloat,
                                              @ViewBuilder header: () -> Header) -> some View {
        let page = pagination == .recent ? library.recentNextOffset : library.albums.count
        let tracksRecentPosition = pagination == .recent || pagination == .downloadedRecent
        let cardWidth: CGFloat = 152
        let cardSpacing: CGFloat = 16
        let leadingInset: CGFloat = 34
        let canLoad = switch pagination {
        case .none, .downloadedRecent: false
        case .recent: library.recentNextOffset != nil && !library.recentPageLoading && library.recentPageIssue == nil
        case .catalog: library.hasMore && !library.busy && library.issue == nil
        }
        return VStack(alignment: .leading, spacing: 14) {
            header().padding(.horizontal, 34)
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: cardSpacing) {
                    ForEach(albums) { album in
                        Button { openAlbum(album) } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Artwork(client: client, id: album.coverArt, size: 152, cornerRadius: 8)
                                Text(album.name).font(MusicTypography.itemTitle).lineLimit(1)
                                Text(album.artist ?? "未知艺人")
                                    .font(MusicTypography.metadata).foregroundStyle(.secondary).lineLimit(1)
                            }
                            .frame(width: cardWidth, alignment: .leading)
                        }
                        .buttonStyle(.plain)
                        .draggable(QueueDrop.album(album, using: client))
                        .contextMenu { homeAlbumMenu(album, client: client) }
                    }
                    if pagination == .recent, let issue = library.recentPageIssue {
                        Button("重试加载", systemImage: "arrow.clockwise") {
                            Task { await library.retryRecent(using: client) }
                        }
                        .buttonStyle(.glass)
                        .frame(width: 152, height: 152)
                        .help(issue)
                        .accessibilityHint(issue)
                    } else if pagination == .recent && library.recentPageLoading {
                        ProgressView()
                            .controlSize(.small)
                            .frame(width: 152, height: 152)
                            .accessibilityLabel("正在加载最近播放")
                    } else if pagination == .catalog {
                        homeCatalogStatus(width: 152, height: 152)
                    }
                }
                .padding(.leading, leadingInset)
                .padding(.trailing, 34 + lyricsOverlayWidth)
            }
            .modifier(RecentShelfScrollAnchor(albumIDs: tracksRecentPosition ? albums.map(\.id) : [],
                                              stride: cardWidth + cardSpacing, leadingInset: leadingInset))
            .modifier(ScrollPageTrigger(
                page: page ?? 0,
                enabled: homeIsActive && canLoad,
                axis: .horizontal,
                requiresHorizontalScroll: pagination == .catalog
            ) {
                if pagination == .recent {
                    Task {
                        guard homeIsActive else { return }
                        await library.fetchRecent(using: client, append: true)
                    }
                } else if pagination == .catalog {
                    loadMoreHomeAlbums()
                }
            })
            .scrollIndicators(.never)
        }
    }

    private func loadMoreHomeAlbums() {
        let count = library.albums.count
        Task {
            guard homeIsActive else { return }
            await library.fetchMoreAlbums(afterLoadedCount: count)
        }
    }

    @ViewBuilder private func homeCatalogStatus(width: CGFloat, height: CGFloat) -> some View {
        if library.busy {
            ProgressView()
                .controlSize(.small)
                .frame(width: width, height: height)
                .accessibilityLabel("正在加载专辑")
        } else if let issue = library.issue {
            Button("重试加载", systemImage: "arrow.clockwise") {
                Task { await library.retryAlbums() }
            }
            .buttonStyle(.glass)
            .frame(width: width, height: height)
            .help(issue)
            .accessibilityHint(issue)
        }
    }

    private func homeRadioShelf(_ stations: [RadioStation], client: Navidrome,
                                lyricsOverlayWidth: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("专属电台推荐")
                .font(MusicTypography.shelfTitle)
                .accessibilityAddTraits(.isHeader)
                .padding(.horizontal, 34)
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 16) {
                    ForEach(stations) { station in
                        let presentation = RadioStationPresentation(station, playback: playback)
                        Button {
                            playback.toggleRadioStation(station)
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                if let cover = station.coverArt, !cover.isEmpty {
                                    Artwork(client: client, id: cover, size: 152, cornerRadius: 8)
                                } else {
                                    Image(systemName: "dot.radiowaves.left.and.right")
                                        .font(.system(size: 34, weight: .semibold))
                                        .foregroundStyle(.white)
                                        .frame(width: 152, height: 152)
                                        .background(Color.pulse.gradient, in: RoundedRectangle(cornerRadius: 8))
                                }
                                Text(station.name).font(MusicTypography.itemTitle).lineLimit(1)
                                Text(presentation.isCurrent ? presentation.subtitle : "广播电台")
                                    .font(MusicTypography.metadata).foregroundStyle(.secondary).lineLimit(1)
                            }
                            .frame(width: 152, alignment: .leading)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(station.name)
                        .help(presentation.actionTitle)
                        .accessibilityValue(presentation.subtitle)
                        .accessibilityAddTraits(presentation.isCurrent ? .isSelected : [])
                    }
                }
                .padding(.leading, 34)
                .padding(.trailing, 34 + lyricsOverlayWidth)
            }
            .scrollIndicators(.never)
        }
    }

    private func homeShelfLink(_ title: String, destination: Section) -> some View {
        Button {
            navigate(destination, fromHome: true)
        } label: {
            HStack(spacing: 6) {
                Text(title).font(MusicTypography.shelfTitle)
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
        }
        .buttonStyle(.plain)
    }

    private var homeFavoritesCard: some View {
        Button {
            navigate(.favorites, fromHome: true)
        } label: {
            VStack(alignment: .leading, spacing: 0) {
                FavoritesCover(size: 176, cornerRadius: 7, featured: true)
                    .frame(width: 208, height: 208)
                VStack(alignment: .leading, spacing: 1) {
                    Text("由你制作").font(MusicTypography.metadata).foregroundStyle(.white.opacity(0.68))
                    Text("喜爱歌曲").font(MusicTypography.itemTitle)
                    Text("所有激励你追逐梦想的歌曲。").font(MusicTypography.metadata)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .padding(.top, 7)
                .frame(height: 70, alignment: .topLeading)
            }
            .frame(width: 208)
            .foregroundStyle(.white)
            .background(Color(red: 38.0 / 255, green: 38.0 / 255, blue: 41.0 / 255))
            .clipShape(RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("喜爱歌曲")
    }

    private func featuredCard(_ album: Album, client: Navidrome) -> some View {
        Button { openAlbum(album) } label: {
            ZStack(alignment: .bottomLeading) {
                Color(red: 0.27, green: 0.14, blue: 0.23)
                Artwork(client: client, id: album.coverArt, size: 278,
                        cornerRadius: 0, showsPlaceholderIcon: false)
                    .blur(radius: 28)
                    .frame(width: 208, height: 278)
                    .accessibilityHidden(true)
                Artwork(client: client, id: album.coverArt, size: 208, cornerRadius: 0)
                    .mask {
                        LinearGradient(stops: [
                            .init(color: .white, location: 0),
                            .init(color: .white, location: 0.76),
                            .init(color: .clear, location: 1)
                        ], startPoint: .top, endPoint: .bottom)
                    }
                    .frame(maxHeight: .infinity, alignment: .top)
                LinearGradient(stops: [
                    .init(color: .clear, location: 0.48),
                    .init(color: .black.opacity(0.52), location: 0.76),
                    .init(color: .black.opacity(0.72), location: 1)
                ], startPoint: .top, endPoint: .bottom)
                VStack(alignment: .leading, spacing: 3) {
                    Text(album.name).font(.system(size: 13, weight: .semibold)).lineLimit(2)
                    Text(album.artist ?? "未知艺人")
                        .font(MusicTypography.metadata).foregroundStyle(.white.opacity(0.82)).lineLimit(1)
                    if let year = album.originalReleaseDate?.year ?? album.year {
                        Text(String(year)).font(MusicTypography.metadata).foregroundStyle(.white.opacity(0.72))
                    }
                }
                .padding(16)
            }
            .frame(width: 208, height: 278)
            .foregroundStyle(.white)
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .contentShape(RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .draggable(QueueDrop.album(album, using: client))
        .contextMenu { homeAlbumMenu(album, client: client) }
    }

    @ViewBuilder private func homeAlbumMenu(_ album: Album, client: Navidrome) -> some View {
        Button("播放", systemImage: "play.fill") { requestHomeAlbum(album, mode: .play, using: client) }
            .disabled(homeAlbumRequest != nil)
        Button("随机播放", systemImage: "shuffle") { requestHomeAlbum(album, mode: .shuffle, using: client) }
            .disabled(homeAlbumRequest != nil)
        Divider()
        let pinned = currentPins.contains { $0.kind == .album && $0.itemID == album.id }
        Button(pinned ? "取消置顶专辑" : "置顶专辑", systemImage: pinned ? "pin.slash" : "pin") {
            toggleAlbumPin(album)
        }
        PlaylistDestinationMenu(
            playlists: homeEditablePlaylists?.session == client.sessionID ? homeEditablePlaylists?.result : nil,
            create: { requestHomeAlbum(album, mode: .createPlaylist, using: client) },
            add: { requestHomeAlbum(album, mode: .addToPlaylist($0), using: client) },
            retry: { homePlaylistRetry += 1 }
        )
        .disabled(!canEditHomePlaylists(using: client) || homeAlbumRequest != nil)
        Divider()
        Button("插播") { requestHomeAlbum(album, mode: .next, using: client) }
            .disabled(homeAlbumRequest != nil)
        Divider()
        Button("显示简介") { homeAlbumInfo = album }
        Button("在资料库中显示专辑", systemImage: "square.stack") {
            showAlbumInLibrary(album)
        }
        Divider()
        let metadata = library.downloadedMusicOnly ? library.albums.first { $0.id == album.id } ?? album : album
        let favorite = library.isAlbumFavorite(metadata)
        Button(favorite ? "取消喜爱" : "喜爱", systemImage: favorite ? "star.fill" : "star") {
            Task {
                do { try await library.toggleAlbumFavorite(metadata, using: client) }
                catch {
                    if library.client?.sessionID == client.sessionID { homeAlbumIssue = error.localizedDescription }
                }
            }
        }
        .disabled(library.restoredOffline || library.albumFavoritesSaving.contains(album.id))
    }

    private func canEditHomePlaylists(using client: Navidrome) -> Bool {
        !library.restoredOffline && library.client?.sessionID == client.sessionID
    }

    private func requestHomeAlbum(_ album: Album, mode: HomeAlbumRequest.Mode, using client: Navidrome) {
        guard homeAlbumRequest == nil, library.client?.sessionID == client.sessionID else { return }
        homeAlbumRequest = HomeAlbumRequest(album: album, mode: mode, playbackItemID: playback.itemID,
                                           sessionID: client.sessionID)
    }

    private func runHomeAlbumRequest(_ request: HomeAlbumRequest, using client: Navidrome) async {
        defer { if homeAlbumRequest?.id == request.id { homeAlbumRequest = nil } }
        let editsPlaylists = request.mode.editsPlaylists
        guard request.sessionID == client.sessionID, !editsPlaylists || canEditHomePlaylists(using: client) else { return }
        do {
            let downloadsOnly = library.downloadedMusicOnly
            let tracks = try await QueueDrop.album(request.album, using: client)
                .songs(using: client, downloadedOnly: !editsPlaylists && downloadsOnly)
            try Task.checkCancellation()
            guard editsPlaylists || downloadsOnly == library.downloadedMusicOnly else { return }
            guard library.client?.sessionID == client.sessionID else { return }
            guard editsPlaylists ? canEditHomePlaylists(using: client) : playback.itemID == request.playbackItemID else { return }
            let indices = editsPlaylists ? Array(tracks.indices) : library.scopedSongIndices(tracks, using: client)
            let songs = indices.map { tracks[$0] }
            let albumOrigins = QueueEntry.AlbumTrack.origins(albumID: request.album.id, songs: tracks)
            let origins = downloadsOnly ? nil : indices.map { albumOrigins[$0] }
            guard !songs.isEmpty else { throw PulseError(message: "这张专辑暂无可用的曲目。") }
            switch request.mode {
            case .play: playback.play(songs, using: client, albumTracks: origins)
            case .shuffle: playback.playShuffled(songs, using: client, albumTracks: origins)
            case .next: playback.enqueue(songs, next: true, using: client, albumTracks: origins)
            case .createPlaylist: newPlaylistRequest = NewPlaylistRequest(client: client, songs: songs)
            case .addToPlaylist(let id):
                try await client.addToPlaylist(id: id, songIDs: songs.map(\.id))
                if canEditHomePlaylists(using: client) { library.playlistRevision += 1 }
            }
        } catch {
            if !Task.isCancelled, library.client?.sessionID == client.sessionID {
                homeAlbumIssue = error.localizedDescription
            }
        }
    }

    private func openNowPlaying() {
        guard playback.current != nil else {
            navigate(.nowPlaying)
            return
        }
        if !immersivePresented, playback.canSetPlaybackOrder, !hasOpenedImmersiveWithSong {
            immersivePanel = playerPanel ?? .lyrics
            hasOpenedImmersiveWithSong = true
        }
        dismissPlaybackWindow(id: "mini-player")
        setImmersivePresented(true)
    }

    private var playbackPanelActions: PlaybackPanelActions {
        let canOpenImmersive = library.client != nil && playback.current != nil
        var actions = PlaybackPanelActions(
            visible: immersivePresented ? immersivePanel : playerPanel,
            canShowQueue: library.client != nil,
            canShowLyrics: library.client != nil && playback.canSetPlaybackOrder,
            toggle: togglePlayerPanel
        )
        if canOpenImmersive {
            actions.immersiveVisible = immersivePresented
            actions.toggleImmersive = { toggleImmersivePlayback() }
        }
        return actions
    }

    private func toggleImmersivePlayback() {
        if immersivePresented {
            setImmersivePresented(false)
        } else {
            openNowPlaying()
        }
    }

    private func setImmersivePresented(_ presented: Bool) {
        if !presented { requestsFullScreenPlayback = false }
        withAnimation(reduceMotion ? nil : .smooth(duration: 0.36)) {
            immersivePresented = presented
        }
    }

    private func togglePlayerPanel(_ panel: PlaybackPanelKind) {
        guard library.client != nil, panel != .lyrics || playback.canSetPlaybackOrder else { return }
        if immersivePresented {
            immersivePanel = immersivePanel == panel ? nil : panel
        } else {
            if playerPanel == nil && panel == .queue && library.client != nil {
                queueExpansionRequest += 1
            }
            lastPlayerPanel = panel
            playerPanel = playerPanel == panel ? nil : panel
        }
    }

    private func returnToHome() {
        navigate(.library)
    }

    private var librarySearchAction: (() -> Void)? {
        guard library.client != nil, !immersivePresented else { return nil }
        return focusLibrarySearch
    }

    private func focusLibrarySearch() {
        if section != .search || !showsBaseSection { navigate(.search) }
        searchFocusRequested = true
    }

    private func navigate(_ destination: Section, fromHome: Bool = false) {
        setImmersivePresented(false)
        showsDiscoverySongs = false
        cancelSongLocation()
        playlistReveal = nil
        selectedPlaylist = nil
        activeSongReveal = nil
        selected = nil
        albumSongReveal = nil
        selectedArtist = nil
        detailArtist = nil
        detailPlaylist = nil
        detailHistory = []
        detailID = UUID()
        returnsToHome = fromHome
        section = destination
    }

    private func showSongLocation(_ song: Song, _ location: SongLibraryLocation) {
        showSongLocation(SongLocationRequest(song: song, location: location))
    }

    private func showSongLocation(_ request: SongLocationRequest) {
        cancelSongLocation()
        songLocationIssue = nil
        if request.location == .playlist {
            playlistLookupSong = SongRevealRequest(song: request.song, playlistTrack: request.playlistTrack)
            return
        }

        songLocation = request
        songLocationTask = Task {
            guard !Task.isCancelled else { return }
            await reveal(request)
            guard songLocation?.id == request.id else { return }
            songLocation = nil
            songLocationTask = nil
        }
    }

    private func cancelSongLocation() {
        songLocationTask?.cancel()
        songLocationTask = nil
        songLocation = nil
    }

    private func reveal(_ request: SongLocationRequest) async {
        guard let client = library.client else { return }
        do {
            if library.downloadedMusicOnly {
                try revealDownloadedLocation(request, client: client)
                return
            }
            let initialID = request.location == .album
                ? request.albumTrack?.albumID ?? request.location.id(in: request.song)
                : request.location.id(in: request.song)
            let targetID: String
            if let initialID {
                targetID = initialID
            } else {
                let details = try await client.song(id: request.song.id)
                try Task.checkCancellation()
                guard library.client?.sessionID == client.sessionID,
                      !library.downloadedMusicOnly, songLocation?.id == request.id else { return }
                guard let id = request.location.id(in: details) else {
                    throw PulseError(message: "服务器未提供对应的资料库条目。")
                }
                targetID = id
            }
            switch request.location {
            case .album:
                let album = try await client.album(id: targetID)
                try Task.checkCancellation()
                guard album.song?.contains(where: { $0.id == request.song.id }) == true else {
                    throw PulseError(message: "这张专辑中找不到所选曲目。")
                }
                guard library.client?.sessionID == client.sessionID,
                      !library.downloadedMusicOnly, songLocation?.id == request.id else { return }
                setImmersivePresented(false)
                presentAlbum(album, selectsFirstTrack: false,
                             songReveal: SongRevealRequest(song: request.song, hasLoadedAlbum: true, albumTrack: request.albumTrack))
            case .artist:
                let artist = try await client.artist(id: targetID)
                try Task.checkCancellation()
                guard library.client?.sessionID == client.sessionID,
                      !library.downloadedMusicOnly, songLocation?.id == request.id else { return }
                setImmersivePresented(false)
                openArtistDetail(artist)
            case .playlist:
                break
            }
        } catch {
            if !Task.isCancelled, library.client?.sessionID == client.sessionID, songLocation?.id == request.id {
                songLocationIssue = error.localizedDescription
            }
        }
    }

    private func revealDownloadedLocation(_ request: SongLocationRequest, client: Navidrome) throws {
        let downloads = OfflineAudio.downloadedSongs(using: client)
        switch request.location {
        case .album:
            if let album = OfflineAudio.albums(from: downloads).first(where: {
                $0.song?.contains(where: { $0.id == request.song.id }) == true
            }) {
                setImmersivePresented(false)
                presentAlbum(album, selectsFirstTrack: false, songReveal: SongRevealRequest(song: request.song))
                return
            }
        case .artist:
            let artistID = request.location.id(in: request.song) ?? "local-artist:" + (request.song.artist ?? "")
            if let artist = OfflineAudio.artists(from: downloads).first(where: { $0.id == artistID }) {
                setImmersivePresented(false)
                openArtistDetail(artist)
                return
            }
        case .playlist:
            return
        }
        throw PulseError(message: "已下载的音乐中没有对应的资料库条目。")
    }

    private func requestSidebarPlayback(_ playlist: MusicPlaylist, mode: SidebarPlaylistPlayback.Mode) {
        sidebarPlaybackIssue = nil
        sidebarPlayback = SidebarPlaylistPlayback(playlistID: playlist.id, mode: mode)
    }

    private func playSidebarPlaylist(_ request: SidebarPlaylistPlayback) async {
        defer {
            if sidebarPlayback?.id == request.id { sidebarPlayback = nil }
        }
        guard let client = library.client else { return }
        do {
            let playlist: MusicPlaylist
            if library.restoredOffline {
                guard request.mode != .download,
                      let snapshot = OfflineAudio.playlistSnapshot(id: request.playlistID, using: client) else { return }
                playlist = snapshot
            } else {
                playlist = try await client.playlist(id: request.playlistID)
            }
            try Task.checkCancellation()
            guard sidebarPlayback?.id == request.id, library.client?.sessionID == client.sessionID else { return }
            let entries = playlist.entry ?? []
            let indices = request.mode == .download ? Array(entries.indices) : library.scopedSongIndices(entries, using: client)
            let songs = indices.map { entries[$0] }
            guard !songs.isEmpty else { return }
            let origins = QueueEntry.PlaylistTrack.origins(in: playlist)
            let playlistTracks = indices.map { origins[$0] }
            switch request.mode {
            case .play: playback.play(songs, using: client, playlistTracks: playlistTracks)
            case .shuffle: playback.playShuffled(songs, using: client, playlistTracks: playlistTracks)
            case .next: playback.enqueue(songs, next: true, using: client, playlistTracks: playlistTracks)
            case .download: library.startDownloads(songs, using: client)
            }
        } catch {
            if !Task.isCancelled { sidebarPlaybackIssue = error.localizedDescription }
        }
    }

    private func openPlaylist(_ playlist: MusicPlaylist, song: Song?) {
        navigate(.playlists)
        selectedPlaylist = playlist
        playlistReveal = PlaylistReveal(playlist: playlist, song: song.map { SongRevealRequest(song: $0) })
    }

    private func openPlaylistContaining(_ playlist: MusicPlaylist, song: Song?, playlistTrack: QueueEntry.PlaylistTrack? = nil) {
        setImmersivePresented(false)
        if detailPlaylist?.playlist.id != playlist.id { rememberDetail() }
        selected = nil
        detailArtist = nil
        detailPlaylist = PlaylistReveal(playlist: playlist, song: song.map { SongRevealRequest(song: $0, playlistTrack: playlistTrack) })
    }

    private func openAlbum(_ album: Album) {
        presentAlbum(album, selectsFirstTrack: false)
    }

    private func showAlbumInLibrary(_ album: Album) {
        presentAlbum(album, selectsFirstTrack: true)
    }

    private func presentAlbum(_ album: Album, selectsFirstTrack: Bool, songReveal: SongRevealRequest? = nil) {
        if selected?.id != album.id { rememberDetail() }
        selectsFirstAlbumTrack = selectsFirstTrack
        albumSongReveal = songReveal
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) {
            detailArtist = nil
            detailPlaylist = nil
            selected = album
        }
    }
}

struct AlbumGrid: View {
    let albums: [Album]
    let client: Navidrome
    let open: (Album) -> Void

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 133), spacing: 19)], alignment: .leading, spacing: 22) {
            ForEach(albums) { album in
                Button { open(album) } label: {
                    VStack(alignment: .leading, spacing: 5) {
                        Artwork(client: client, id: album.coverArt)
                        Text(album.name).font(MusicTypography.itemTitle).lineLimit(1)
                        Text(album.artist ?? "未知艺人")
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .draggable(QueueDrop.album(album, using: client))
                .accessibilityHint("拖移到播放器以加入待播清单")
            }
        }
    }
}

private struct AlbumDetail: View {
    @Environment(Library.self) private var library
    let album: Album
    let client: Navidrome
    let playback: Playback
    let selectsFirstTrack: Bool
    let songReveal: SongRevealRequest?
    let back: () -> Void
    let openArtist: (Artist) -> Void
    let openAlbum: (Album) -> Void
    let isPinned: Bool
    let togglePin: (Album) -> Void
    let isVisible: Bool
    @LocalState private var detail: Album?
    @LocalState private var issue: String?
    @LocalState private var actionIssue: String?
    @LocalState private var loading = true
    @LocalState private var attempt = 0
    @LocalState private var filter = ""
    @LocalState private var editablePlaylists: Result<[MusicPlaylist], Error>?
    @LocalState private var playlistRetry = 0
    @LocalState private var playlistDestination: PlaylistAppend?
    @LocalState private var creatingPlaylist: PlaylistCreation?
    @LocalState private var selectedTrack: TrackSelection?

    private struct TrackSelection {
        let songID: String
        let occurrence: Int
        let occurrenceCount: Int
    }
    @LocalState private var handledReveal: UUID?
    @LocalState private var consumedAlbumReveal: UUID?
    @LocalState private var showsAlbumInfo = false
    @LocalState private var downloadedSongs: Set<String> = []
    @LocalState private var confirmsDownloadRemoval = false

    @LocalState private var verifiedLossless: (request: LosslessRequest, ids: Set<String>)?

    private struct PlaylistAppend: Equatable {
        let playlistID: String
        let songIDs: [String]
    }

    private struct PlaylistCreation: Identifiable {
        let id = UUID()
        let songs: [Song]
    }

    private struct LosslessRequest: Equatable {
        let session: UUID
        let revision: Int
        let songs: [String]
    }

    private var losslessRequest: LosslessRequest? {
        let ids = playableSongs.filter { $0.suffix?.lowercased() == "m4a" }.map(\.id)
        guard isVisible, !ids.isEmpty else { return nil }
        return LosslessRequest(session: client.sessionID, revision: library.downloadRevision, songs: ids)
    }

    @LocalState private var relatedResponse: (request: RelatedRequest, albums: [Album])?

    private struct LoadRequest: Equatable {
        let attempt: Int
        let downloadsOnly: Bool
        let loadedRevealID: UUID?
    }

    private var loadRequest: LoadRequest {
        LoadRequest(attempt: attempt, downloadsOnly: library.downloadedMusicOnly,
                    loadedRevealID: songReveal?.hasLoadedAlbum == true ? songReveal?.id : nil)
    }

    private struct RevealTarget: Equatable {
        let requestID: UUID
        let songIndex: Int
        let rowIndex: Int
    }

    private var revealTarget: RevealTarget? {
        guard isVisible, !loading, issue == nil, let songReveal else { return nil }
        let songIndex: Int?
        if let track = songReveal.albumTrack, track.albumID == album.id {
            songIndex = track.position(of: songReveal.song.id, in: songs)
        } else {
            songIndex = songs.firstIndex { $0.id == songReveal.song.id }
        }
        guard let songIndex, let rowIndex = visibleTracks.firstIndex(of: songIndex) else { return nil }
        return RevealTarget(requestID: songReveal.id, songIndex: songIndex, rowIndex: rowIndex)
    }

    private struct RelatedRequest: Equatable {
        let artistID: String?
        let artistName: String?
        let downloadRevision: Int?
    }

    private var relatedRequest: RelatedRequest {
        RelatedRequest(artistID: item.artistId, artistName: item.artist,
                       downloadRevision: library.downloadedMusicOnly ? library.downloadRevision : nil)
    }

    private var relatedAlbums: [Album] {
        relatedResponse?.request == relatedRequest ? relatedResponse?.albums ?? [] : []
    }

    private var item: Album { detail ?? album }
    private var songs: [Song] { detail?.song ?? album.song ?? [] }
    private var albumDownloaded: Bool { !songs.isEmpty && songs.allSatisfy { downloadedSongs.contains($0.id) } }
    private var downloading: Bool { songs.contains { library.activeDownloadIDs.contains($0.id) } }
    private var visibleTracks: [Int] {
        let query = filter.trimmingCharacters(in: .whitespacesAndNewlines)
        return songs.indices.filter {
            (!library.downloadedMusicOnly || downloadedSongs.contains(songs[$0].id)) &&
                (query.isEmpty || songs[$0].title.localizedStandardContains(query))
        }
    }
    private var selectedAlbumIndex: Int? {
        guard let selectedTrack else { return selectsFirstTrack ? songs.indices.first : nil }
        let matches = songs.indices.filter { songs[$0].id == selectedTrack.songID }
        guard matches.count == selectedTrack.occurrenceCount else { return nil }
        return matches[selectedTrack.occurrence]
    }

    private func selectAlbumTrack(at index: Int) {
        let id = songs[index].id
        let matches = songs.indices.filter { songs[$0].id == id }
        guard let occurrence = matches.firstIndex(of: index) else { return }
        selectedTrack = TrackSelection(songID: id, occurrence: occurrence, occurrenceCount: matches.count)
    }

    private var playableAlbumIndices: [Int] {
        songs.indices.filter { !library.downloadedMusicOnly || downloadedSongs.contains(songs[$0].id) }
    }

    private var playableSongs: [Song] {
        playableAlbumIndices.map { songs[$0] }
    }

    private var albumOrigins: [QueueEntry.AlbumTrack] {
        QueueEntry.AlbumTrack.origins(albumID: album.id, songs: songs)
    }

    private func enqueueAlbum(next: Bool) {
        let indices = playableAlbumIndices
        let origins = albumOrigins
        playback.enqueue(indices.map { songs[$0] }, next: next, using: client,
                         albumTracks: indices.map { origins[$0] })
    }

    private var playingAlbumIndex: Int? {
        playback.playingAlbumPosition(albumID: album.id, songs: songs, using: client)
    }

    private func playAlbum(startingAt track: Int? = nil, shuffled: Bool = false) {
        let indices = playableAlbumIndices
        let ordered = indices.map { songs[$0] }
        let origins = albumOrigins
        let origin = indices.map { origins[$0] }
        if shuffled {
            playback.playShuffled(ordered, using: client, albumTracks: origin)
        } else {
            let start = track.map { indices.firstIndex(of: $0) } ?? indices.indices.first
            guard let start else { return }
            playback.play(ordered, at: start, using: client, albumTracks: origin)
        }
    }
    private var albumMetadata: String {
        [item.genre, item.year.map(String.init)].compactMap { $0 }
            .filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private var hasLosslessSources: Bool {
        !playableSongs.isEmpty && playableSongs.allSatisfy { song in
            guard let suffix = song.suffix?.lowercased() else { return false }
            return suffix == "flac" || suffix == "alac" ||
                (suffix == "m4a" && verifiedLossless?.request == losslessRequest &&
                    verifiedLossless?.ids.contains(song.id) == true)
        }
    }

    var body: some View {
        GeometryReader { geometry in
            VStack(spacing: 0) {
                toolbar
                ScrollViewReader { scroll in
                    ScrollView {
                        let insetExpansion = min(1, max(0, (geometry.size.width - 680) / 100))
                        let inset = 20 + insetExpansion * 20
                        VStack(alignment: .leading, spacing: 18) {
                            let contentWidth = geometry.size.width - inset * 2
                            let coverSize = min(270, max(130, contentWidth * 0.39))
                            let compact = geometry.size.width < 560
                            let headerSpacing: CGFloat = compact ? 20 : 32
                            let headingExpansion = max(0, (coverSize - 190) / 80)
                            let headingTopInset = 6 + headingExpansion * (coverSize * 0.22 - 2)
                            HStack(alignment: .top, spacing: headerSpacing) {
                                Artwork(client: client, id: item.coverArt ?? album.coverArt, size: coverSize, cornerRadius: 12)
                                    .shadow(color: .black.opacity(0.12), radius: 14, y: 8)
                                VStack(alignment: .leading, spacing: 0) {
                                    VStack(alignment: .leading, spacing: 5) {
                                        VStack(alignment: .leading, spacing: compact ? 5 : 1) {
                                            Text(item.name)
                                                .font(compact ? .system(size: 21, weight: .bold) : MusicTypography.detailTitle)
                                                .lineLimit(2)
                                            artistLabel(size: coverSize >= 190 ? 26 : 17)
                                        }
                                        albumMetadataLine
                                    }
                                    .padding(.top, headingTopInset)
                                    Spacer(minLength: 6)
                                    transport(compact: compact, availableWidth: contentWidth - coverSize - headerSpacing)
                                }
                                .frame(minHeight: compact ? coverSize : nil)
                                .frame(height: compact ? nil : coverSize)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            trackList(scroll: scroll)
                                .padding(.top, 2)
                                .padding(.trailing, 24 * insetExpansion)
                            if !loading, issue == nil, !playableSongs.isEmpty {
                                releaseFooter
                            }
                            if !relatedAlbums.isEmpty { relatedShelf(outerInset: inset) }
                        }
                        .padding(.horizontal, inset)
                        .padding(.bottom, 5)
                    }
                    .onChange(of: songReveal?.id, initial: true) {
                        if songReveal != nil { filter = "" }
                    }
                    .task(id: revealTarget) {
                        guard let target = revealTarget, handledReveal != target.requestID else { return }
                        await Task.yield()
                        guard !Task.isCancelled, revealTarget == target else { return }
                        selectAlbumTrack(at: target.songIndex)
                        scroll.scrollTo(SongList.RowID.position(target.rowIndex), anchor: .center)
                        handledReveal = target.requestID
                    }
                }
            }
        }
        .task(id: loadRequest) { [request = loadRequest, album] in
            guard !Task.isCancelled, request == loadRequest else { return }
            if request.downloadsOnly {
                let localTracks = OfflineAudio.albums(from: OfflineAudio.downloadedSongs(using: client))
                    .first { $0.id == album.id }
                if var metadata = OfflineAudio.albumSnapshot(id: album.id, using: client) {
                    metadata.song = localTracks?.song ?? album.song
                    if metadata.coverArt.flatMap({ OfflineAudio.artworkData(id: $0, using: client) }) == nil {
                        metadata.coverArt = localTracks?.coverArt ?? album.coverArt
                    }
                    detail = metadata
                } else if detail == nil, album.song == nil {
                    detail = localTracks
                }
                loading = false
                issue = nil
                return
            }
            loading = true
            issue = nil
            defer { if !Task.isCancelled, request == loadRequest { loading = false } }
            do {
                let loaded: Album
                if let id = request.loadedRevealID, id != consumedAlbumReveal {
                    loaded = album
                    consumedAlbumReveal = id
                } else {
                    loaded = try await client.album(id: album.id)
                    try Task.checkCancellation()
                    guard request == loadRequest else { return }
                }
                detail = loaded
                if loaded.song?.contains(where: { OfflineAudio.file(for: $0, using: client) != nil }) == true {
                    OfflineAudio.saveAlbumSnapshot(loaded, using: client)
                }
            } catch {
                if !Task.isCancelled, request == loadRequest { issue = error.localizedDescription }
            }
        }
        .task(id: losslessRequest) { [request = losslessRequest] in
            guard let request else { return }
            let candidates = Set(request.songs)
            var confirmed = Set<String>()
            for song in playableSongs where candidates.contains(song.id) {
                guard !Task.isCancelled else { return }
                if let file = OfflineAudio.file(for: song, using: client),
                   await OfflineAudio.isAppleLossless(at: file) {
                    confirmed.insert(song.id)
                }
            }
            guard !Task.isCancelled, losslessRequest == request else { return }
            verifiedLossless = (request, confirmed)
        }
        .task(id: isVisible ? relatedRequest : nil) { [request = relatedRequest] in
            guard isVisible, request == relatedRequest, relatedResponse?.request != request else { return }
            let albums: [Album]
            if request.downloadRevision != nil {
                albums = OfflineAudio.albums(from: OfflineAudio.downloadedSongs(using: client)).filter {
                    if let id = request.artistID { return $0.artistId == id }
                    return request.artistName != nil && $0.artist == request.artistName
                }
            } else if let id = request.artistID {
                guard let artist = try? await client.artist(id: id) else { return }
                albums = artist.album ?? []
            } else {
                albums = []
            }
            guard !Task.isCancelled, isVisible, relatedRequest == request,
                  library.client?.sessionID == client.sessionID else { return }
            var seen = Set([album.id])
            let uniqueAlbums = albums.filter { seen.insert($0.id).inserted }
            relatedResponse = (request, Array(uniqueAlbums.prefix(12)))
        }
        .onChange(of: selectsFirstTrack) { selectedTrack = nil }
        .task(id: canEditAlbumPlaylists ? [library.playlistRevision, playlistRetry] : nil) {
            editablePlaylists = nil
            guard canEditAlbumPlaylists else { return }
            do {
                let playlists = try await client.editablePlaylists()
                try Task.checkCancellation()
                editablePlaylists = .success(playlists)
            } catch {
                if !Task.isCancelled { editablePlaylists = .failure(error) }
            }
        }
        .task(id: playlistDestination) {
            guard let playlistDestination else { return }
            defer { self.playlistDestination = nil }
            guard canEditAlbumPlaylists else { return }
            do {
                try await client.addToPlaylist(id: playlistDestination.playlistID, songIDs: playlistDestination.songIDs)
                if library.client?.sessionID == client.sessionID { library.playlistRevision += 1 }
            } catch {
                if !Task.isCancelled { actionIssue = error.localizedDescription }
            }
        }
        .sheet(item: $creatingPlaylist) { request in
            PlaylistCreationSheet(client: client, songs: request.songs)
        }
        .sheet(isPresented: $showsAlbumInfo) {
            AlbumInfoView(album: item, client: client)
        }
        .task(id: songs.map(\.id)) {
            refreshDownloads()
            guard !library.restoredOffline, !downloadedSongs.isEmpty else { return }
            var covers = Set(songs.filter { downloadedSongs.contains($0.id) }.compactMap(\.coverArt))
            if let cover = item.coverArt { covers.insert(cover) }
            for cover in covers {
                await OfflineAudio.cacheArtwork(id: cover, using: client)
            }
        }
        .onChange(of: library.downloadRevision) { refreshDownloads() }
        .confirmationDialog("移除这张专辑的下载？", isPresented: $confirmsDownloadRemoval) {
            Button("移除下载", role: .destructive) {
                do {
                    for song in songs { try OfflineAudio.remove(song, using: client) }
                } catch {
                    actionIssue = error.localizedDescription
                }
                refreshDownloads()
                library.downloadRevision += 1
            }
        }
        .alert("无法完成专辑操作", isPresented: Binding(
            get: { actionIssue != nil }, set: { if !$0 { actionIssue = nil } }
        )) {
            Button("好", role: .cancel) {}
        } message: {
            Text(actionIssue ?? "")
        }
    }

    private var toolbar: some View {
        LibraryTopBar(leadingInset: LibraryBackButton.leadingInset) {
            LibraryBackButton(action: back)
        } trailing: {
            LibraryToolbarMenuGroup {
                let text = [item.name, item.artist].compactMap { $0 }
                    .filter { !$0.isEmpty }.joined(separator: " — ")
                ShareLink(item: text) {
                    Label("分享专辑", systemImage: "square.and.arrow.up")
                        .labelStyle(.iconOnly)
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(.primary)
                        .frame(width: 36, height: 36)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help("分享专辑")
                LibraryToolbarMenu(title: "更多", symbol: "ellipsis", hasGlass: false) {
                    Button(isPinned ? "取消置顶专辑" : "置顶专辑", systemImage: isPinned ? "pin.slash" : "pin") {
                        togglePin(item)
                    }
                    Button(downloadTitle, systemImage: downloadSymbol, action: toggleDownload)
                        .disabled(songs.isEmpty)
                    if !downloading && !albumDownloaded && !downloadedSongs.isEmpty {
                        Button("移除下载", systemImage: "trash") { confirmsDownloadRemoval = true }
                    }
                    Divider()
                    playlistMenu(for: songs)
                    Divider()
                    Button("插播") { enqueueAlbum(next: true) }
                        .disabled(playableSongs.isEmpty)
                    Button("添加到队列") { enqueueAlbum(next: false) }
                        .disabled(playableSongs.isEmpty)
                    Divider()
                    Button("显示简介") { showsAlbumInfo = true }
                    Divider()
                    Button(library.isAlbumFavorite(item) ? "取消喜爱" : "喜爱", systemImage: "star") {
                        toggleFavorite()
                    }
                    .disabled(loading || library.albumFavoritesSaving.contains(item.id))
                }
            }
            LibraryFindField(prompt: "在专辑中查找", text: $filter)
        }
    }

    @ViewBuilder private func artistLabel(size: CGFloat) -> some View {
        if let artistId = item.artistId, let name = item.artist {
            Button(name) {
                openArtist(Artist(id: artistId, name: name, coverArt: nil, albumCount: nil, album: nil))
            }
            .buttonStyle(.plain)
            .foregroundStyle(Color.musicRed)
            .font(.system(size: size))
            .lineLimit(1)
        } else {
            Text(item.artist ?? "未知艺人")
                .font(.system(size: size))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }

    @ViewBuilder private var albumMetadataLine: some View {
        if !albumMetadata.isEmpty || hasLosslessSources {
            HStack(spacing: 4) {
                if !albumMetadata.isEmpty { Text(albumMetadata).lineLimit(1) }
                if hasLosslessSources {
                    if !albumMetadata.isEmpty { Text("·").accessibilityHidden(true) }
                    HStack(spacing: 0) {
                        Canvas { context, _ in
                            var waves = Path()
                            for offset in [0.0, 3.5, 7.0] {
                                waves.move(to: CGPoint(x: 0.7 + offset, y: 5))
                                waves.addCurve(to: CGPoint(x: 8.0 + offset, y: 5),
                                               control1: CGPoint(x: 2.8 + offset, y: -9),
                                               control2: CGPoint(x: 5.8 + offset, y: 19))
                            }
                            context.stroke(waves, with: .foreground,
                                           style: StrokeStyle(lineWidth: 0.9, lineCap: .round))
                        }
                        .frame(width: 15.5, height: 10)
                        .accessibilityHidden(true)
                        Text("无损")
                    }
                    .fixedSize()
                    .help("曲库源文件为无损格式，实际串流格式取决于播放设置。")
                }
            }
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(.secondary)
        }
    }

    private func transport(compact: Bool, availableWidth: CGFloat) -> some View {
        let spacing: CGFloat = compact ? 8 : 12
        let progressFitsInline = !compact && availableWidth >= 36 + 130 + 36 + 64 + spacing * 3
        return VStack(alignment: .leading, spacing: 6) {
            GlassEffectContainer(spacing: spacing) {
                HStack(spacing: spacing) {
                    transportButton("随机播放", symbol: "shuffle", compact: compact) {
                        playAlbum(shuffled: true)
                    }
                    .disabled(playableSongs.isEmpty)
                    transportButton("播放", symbol: "play.fill", showsTitle: true, compact: compact) {
                        playAlbum()
                    }
                    .disabled(playableSongs.isEmpty)
                    transportButton(downloadTitle, symbol: downloadSymbol, compact: compact, action: toggleDownload)
                        .disabled(songs.isEmpty)
                    if downloading && progressFitsInline { albumDownloadProgress }
                }
            }
            if downloading && !progressFitsInline { albumDownloadProgress }
        }
    }

    private var albumDownloadProgress: some View {
        ProgressView(value: Double(downloadedSongs.count), total: Double(max(1, songs.count)))
            .frame(width: 64)
            .accessibilityLabel("下载进度")
    }

    private var downloadTitle: String {
        if downloading { return "停止所有下载" }
        return albumDownloaded ? "移除下载" : "下载"
    }

    private var downloadSymbol: String {
        if downloading { return "stop.fill" }
        return albumDownloaded ? "checkmark" : "arrow.down"
    }

    private func toggleDownload() {
        if downloading { library.stopDownloads() }
        else if albumDownloaded { confirmsDownloadRemoval = true }
        else { library.startDownloads(songs.filter { !downloadedSongs.contains($0.id) }, using: client) }
    }

    private func refreshDownloads() {
        downloadedSongs = Set(songs.filter { OfflineAudio.file(for: $0, using: client) != nil }.map(\.id))
        for song in songs where downloadedSongs.contains(song.id) {
            OfflineAudio.indexExistingFile(for: song, using: client)
        }
    }

    private func transportButton(_ title: String, symbol: String, showsTitle: Bool = false, compact: Bool,
                                 action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 2) {
                Image(systemName: symbol)
                    .font(.system(size: compact ? 13 : symbol == "shuffle" ? 16 : 15, weight: .semibold))
                if showsTitle { Text(title) }
            }
            .font(.system(size: compact ? 13 : 15, weight: .semibold))
            .foregroundStyle(Color.musicRed)
            .frame(width: showsTitle ? (compact ? 92 : 130) : (compact ? 32 : 36), height: compact ? 32 : 36)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.tint(.primary.opacity(0.12)).interactive(), in: Capsule())
        .accessibilityLabel(title)
        .help(title)
    }

    @ViewBuilder private func trackList(scroll: ScrollViewProxy) -> some View {
        if loading {
            ProgressView().controlSize(.small)
        } else if let issue {
            Text(issue).foregroundStyle(.secondary)
            Button("重试") { attempt += 1 }
        } else if visibleTracks.isEmpty {
            if playableSongs.isEmpty {
                Text(library.downloadedMusicOnly ? "这张专辑没有已下载的曲目。" : "这张专辑没有曲目。")
                    .foregroundStyle(.secondary)
            } else {
                ContentUnavailableView("没有匹配的歌曲", systemImage: "magnifyingglass")
                    .frame(maxWidth: .infinity)
            }
        } else {
            let tracks = visibleTracks
            let displayedSongs = tracks.map { songs[$0] }
            let origins = albumOrigins
            let selection = selectedAlbumIndex.flatMap { tracks.firstIndex(of: $0) }
            SongList(songs: displayedSongs, playback: playback, client: client,
                     showsFavoriteButtons: true, albumTracks: true, spaciousAlbumRows: true,
                     albumTrackIndices: tracks, playingAlbumIndex: playingAlbumIndex, selectedIndex: selection,
                     keyboardSelectionEnabled: isVisible,
                     keyboardFocusRequest: handledReveal,
                     albumPlaylistMenu: { playlistMenu(for: [$0]) },
                     albumOrigin: { origins[tracks[$0]] },
                     onSelect: { index in
                         selectAlbumTrack(at: tracks[index])
                         scroll.scrollTo(SongList.RowID.position(index))
                     }) { index in
                let track = tracks[index]
                selectAlbumTrack(at: track)
                playAlbum(startingAt: track)
            }
            .modifier(SelectedTrackCommands(song: isVisible ? selection.map { displayedSongs[$0] } : nil,
                                            client: client, playback: playback,
                                            infoTracks: displayedSongs, infoIndex: selection,
                                            albumOrigin: selection.map { origins[tracks[$0]] },
                                            playlistDestination: selection.map { playlistMenu(for: [displayedSongs[$0]]) }))
        }
    }

    private var canEditAlbumPlaylists: Bool {
        !library.restoredOffline && library.client?.sessionID == client.sessionID
    }

    private func playlistMenu(for tracks: [Song]) -> PlaylistDestinationMenu {
        PlaylistDestinationMenu(playlists: editablePlaylists, create: {
            guard canEditAlbumPlaylists, !tracks.isEmpty else { return }
            creatingPlaylist = PlaylistCreation(songs: tracks)
        }, add: { id in
            guard canEditAlbumPlaylists, !tracks.isEmpty, playlistDestination == nil else { return }
            playlistDestination = PlaylistAppend(playlistID: id, songIDs: tracks.map(\.id))
        }, retry: {
            playlistRetry += 1
        }, isAvailable: canEditAlbumPlaylists && !tracks.isEmpty && playlistDestination == nil)
    }

    private var releaseFooter: some View {
        let release = item.releaseDate?.displayText ?? item.originalReleaseDate?.displayText
            ?? item.year.flatMap { $0 > 0 ? "\($0)年" : nil }
        let count = playableSongs.count
        let duration = library.downloadedMusicOnly
            ? playableSongs.completeNonnegativeTotal(\.duration) : item.summaryDuration
        let labels = (item.recordLabels ?? []).map(\.name).filter { !$0.isEmpty }.joined(separator: "、")
        return VStack(alignment: .leading, spacing: 3) {
            if let release { Text(release) }
            Text(duration.map { "\(count)首歌曲，\(releaseDurationText($0))" } ?? "\(count)首歌曲")
            if !labels.isEmpty { Text("唱片公司  \(labels)") }
        }
        .font(MusicTypography.body)
        .foregroundStyle(.secondary)
        .padding(.leading, 12)
        .padding(.top, 12)
        .padding(.bottom, 6)
    }

    private func releaseDurationText(_ seconds: Int) -> String {
        if seconds < 60 { return "\(seconds)秒" }
        let minutes = seconds / 60
        let hours = minutes / 60
        let remainingMinutes = minutes % 60
        if hours == 0 { return "\(minutes)分钟" }
        if remainingMinutes == 0 { return "\(hours)小时" }
        return "\(hours)小时\(remainingMinutes)分钟"
    }

    private func relatedShelf(outerInset: CGFloat) -> some View {
        let shelfInset = min(34, outerInset)
        let cardSize: CGFloat = 158
        return VStack(alignment: .leading, spacing: 12) {
            let title = item.artist.map { "更多\($0)的作品" } ?? "同一艺人的专辑"
            Group {
                if let id = item.artistId, let name = item.artist {
                    Button {
                        openArtist(Artist(id: id, name: name, coverArt: nil, albumCount: nil, album: nil))
                    } label: {
                        HStack(spacing: 6) {
                            Text(title).font(MusicTypography.sectionTitle)
                            Image(systemName: "chevron.right")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(.secondary)
                                .accessibilityHidden(true)
                        }
                    }
                    .buttonStyle(.plain)
                } else {
                    Text(title).font(MusicTypography.sectionTitle)
                }
            }
            .padding(.horizontal, shelfInset)
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 16) {
                    ForEach(relatedAlbums) { related in
                        Button { openAlbum(related) } label: {
                            VStack(alignment: .leading, spacing: 5) {
                                Artwork(client: client, id: related.coverArt, size: cardSize, cornerRadius: 7)
                                Text(related.name).font(MusicTypography.itemTitle).lineLimit(1)
                                if let year = related.releaseDate?.year ?? related.originalReleaseDate?.year ?? related.year, year > 0 {
                                    Text(String(year) + "年").font(MusicTypography.metadata).foregroundStyle(.secondary)
                                }
                            }
                            .frame(width: cardSize, alignment: .leading)
                        }
                        .buttonStyle(.plain)
                        .draggable(QueueDrop.album(related, using: client))
                    }
                }
            }
            .contentMargins(.horizontal, shelfInset, for: .scrollContent)
            .scrollIndicators(.never)
        }
        .padding(.vertical, 24)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.028))
        .padding(.horizontal, -outerInset)
    }

    private func toggleFavorite() {
        Task {
            do { try await library.toggleAlbumFavorite(item, using: client) }
            catch { actionIssue = error.localizedDescription }
        }
    }
}

struct TrackPlaybackIndicator: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @LocalState private var startedAt = Date.now
    var foreground = Color.musicRed

    private static let poses: [[CGFloat]] = [
        [11, 11, 10, 7.5],
        [7, 15, 11, 14.5],
        [14, 8, 15, 9],
        [9, 14, 7, 12]
    ]

    var body: some View {
        TimelineView(.animation(paused: reduceMotion)) { context in
            let heights = reduceMotion ? Self.poses[0] : heights(at: context.date)
            HStack(alignment: .bottom, spacing: 1) {
                ForEach(heights.indices, id: \.self) { index in
                    Capsule().fill(foreground)
                        .frame(width: 3, height: heights[index])
                }
            }
            .frame(width: 15, height: 16, alignment: .bottom)
        }
        .accessibilityHidden(true)
    }

    private func heights(at date: Date) -> [CGFloat] {
        let phase = (max(0, date.timeIntervalSince(startedAt)) / 0.19)
            .truncatingRemainder(dividingBy: Double(Self.poses.count))
        let index = Int(phase)
        let progress = CGFloat(phase - Double(index))
        let eased = progress * progress * (3 - 2 * progress)
        let start = Self.poses[index]
        let end = Self.poses[(index + 1) % Self.poses.count]
        return start.indices.map { start[$0] + (end[$0] - start[$0]) * eased }
    }
}

struct SongList: View {
    private static let durationWidth: CGFloat = 42
    private static let albumDurationInset: CGFloat = 6

    let songs: [Song]
    let playback: Playback
    let client: Navidrome
    var showsColumns = false
    var showsFavoriteButtons = false
    var albumTracks = false
    var spaciousAlbumRows = false
    var albumTrackIndices: [Int]?
    var playingAlbumIndex: Int?
    var showsArtistTrackControls = false
    var artistTrackRowID: ((Int) -> ArtistTrackRowID)?
    var playlistArtistWidth: CGFloat?
    var identifiesRowsBySong = false
    var selectedIndex: Int?
    var keyboardSelectionEnabled = true
    var keyboardFocusRequest: UUID?
    var albumPlaylistMenu: ((Song) -> PlaylistDestinationMenu)?
    var albumOrigin: ((Int) -> QueueEntry.AlbumTrack?)?
    var onSelect: ((Int) -> Void)?
    var scrollToPlaylistTrack: ((Int) -> Void)?
    let action: (Int) -> Void
    @Environment(Library.self) private var library: Library?
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.scrollToArtistTrack) private var scrollToArtistTrack
    @LocalState private var editingSong: Song?
    @LocalState private var infoSongs: SongInfoSequence?
    @LocalState private var mutationIssue: String?
    @LocalState private var hoveredTrack: Int?
    @LocalState private var hasRoomForArtistTrackControls = false
    @FocusState private var trackListFocused: Bool

    enum RowID: Hashable {
        case song(String)
        case position(Int)
    }

    private struct RowPosition: Identifiable {
        let id: RowID
        let index: Int
    }

    private var rowPositions: [RowPosition] {
        songs.indices.map { index in
            RowPosition(id: identifiesRowsBySong ? .song(songs[index].id) : .position(index), index: index)
        }
    }

    private var handlesTrackKeyboardSelection: Bool {
        keyboardSelectionEnabled && onSelect != nil &&
            (playlistArtistWidth != nil || (albumTracks && (spaciousAlbumRows || showsArtistTrackControls)))
    }


    private var showsInlineArtistTrackControls: Bool {
        showsArtistTrackControls && hasRoomForArtistTrackControls
    }

    var body: some View {
        LazyVStack(spacing: playlistArtistWidth == nil ? 2 : 0) {
            if let artistWidth = playlistArtistWidth {
                PlaylistTrackColumnHeader(artistWidth: artistWidth)
            } else if showsColumns {
                HStack(spacing: 13) {
                    if showsFavoriteButtons { Spacer().frame(width: 17) }
                    Text("#").frame(width: 24)
                    Text("名称").frame(maxWidth: .infinity, alignment: .leading)
                    Text("艺人").frame(width: 105, alignment: .leading)
                    Text("专辑").frame(width: 105, alignment: .leading)
                    Text("时间").frame(width: 42, alignment: .trailing)
                }
                .font(MusicTypography.columnHeader)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 10)
                .padding(.bottom, 8)
                .accessibilityHidden(true)
            }
            ForEach(rowPositions) { position in
                let index = position.index
                let song = songs[index]
                if let artistWidth = playlistArtistWidth {
                    playlistRow(song, index: index, artistWidth: artistWidth)
                } else {
                    let current = isPlayingRow(at: index)
                    let selected = index == selectedIndex
                    let usesAlbumSelection = spaciousAlbumRows && albumTracks
                    let usesPlaybackIndicator = usesAlbumSelection || showsArtistTrackControls
                    let selectedInk = selected && !usesAlbumSelection
                    let rowColor: Color = if usesAlbumSelection {
                        selected ? .primary.opacity(colorScheme == .dark ? 0.14 : 0.165) : .clear
                    } else {
                        selected ? .pulse : current ? .pulse.opacity(0.11) :
                            .primary.opacity(!spaciousAlbumRows && !showsArtistTrackControls &&
                                             index.isMultiple(of: 2) ? 0.035 : 0)
                    }
                    let row = HStack(spacing: 3) {
                        if !spaciousAlbumRows, showsFavoriteButtons, let library {
                            favoriteButton(song, library: library, selected: showsArtistTrackControls && selectedInk)
                        }
                        Button {
                            if let onSelect {
                                onSelect(index)
                                if handlesTrackKeyboardSelection { trackListFocused = true }
                            } else {
                                action(index)
                            }
                        } label: {
                            HStack(spacing: usesAlbumSelection ? 12 : 13) {
                                Group {
                                    if usesPlaybackIndicator && current && playback.playing && !playback.waiting {
                                        TrackPlaybackIndicator(foreground: selectedInk ? .white : Color.musicRed)
                                            .offset(x: usesAlbumSelection ? -0.5 : 0)
                                    } else if current && !usesPlaybackIndicator {
                                        Image(systemName: "waveform").foregroundStyle(selectedInk ? .white : Color.pulse)
                                    } else {
                                        Text(String(trackNumber(song, at: index)))
                                            .foregroundStyle(selectedInk ? Color.white.opacity(0.82) : Color.secondary)
                                    }
                                }
                                .frame(width: 24)
                                Text(song.title).font(current && !usesPlaybackIndicator ? MusicTypography.itemTitle : MusicTypography.body).lineLimit(1)
                                    .frame(maxWidth: showsColumns || showsInlineArtistTrackControls ? .infinity : nil,
                                           alignment: .leading)
                                if showsColumns {
                                    Text(song.artist ?? "—").lineLimit(1).foregroundStyle(.secondary)
                                        .frame(width: 105, alignment: .leading)
                                    Text(song.album ?? "—").lineLimit(1).foregroundStyle(.secondary)
                                        .frame(width: 105, alignment: .leading)
                                } else {
                                    if !showsInlineArtistTrackControls {
                                        Spacer(minLength: usesAlbumSelection && showsFavoriteButtons ? 30 : nil)
                                    }
                                    if !albumTracks, let artist = song.artist {
                                        Text(artist).lineLimit(1).foregroundStyle(.secondary)
                                    }
                                }
                                if !showsInlineArtistTrackControls { trackDuration(song, selected: selectedInk) }
                            }
                            .foregroundStyle(selectedInk ? Color.white : Color.primary)
                            .padding(.leading, showsArtistTrackControls ? 0 : usesAlbumSelection ? 8 : 10)
                            .padding(.trailing, usesAlbumSelection ? Self.albumDurationInset : 10)
                            .padding(.vertical, spaciousAlbumRows ? 0 : albumTracks ? 5 : 10)
                            .frame(minHeight: spaciousAlbumRows ? 46 : nil)
                            .background(spaciousAlbumRows || showsInlineArtistTrackControls ? .clear : rowColor,
                                        in: RoundedRectangle(cornerRadius: 7))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .onKeyPress(.return) {
                            guard keyboardSelectionEnabled, let onSelect else { return .ignored }
                            onSelect(index)
                            action(index)
                            return .handled
                        }
                        .simultaneousGesture(TapGesture(count: 2).onEnded { action(index) },
                                             including: onSelect == nil ? .none : .all)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                        .accessibilityHint(onSelect == nil ? "播放" : "选中曲目")
                        .accessibilityActions {
                            if onSelect != nil { Button("播放") { action(index) } }
                        }
                        .overlay(alignment: .trailing) {
                            if usesAlbumSelection, showsFavoriteButtons, let library,
                               hoveredTrack == index || library.isSongFavorite(song) {
                                favoriteButton(song, library: library)
                                    .padding(.trailing, Self.durationWidth + Self.albumDurationInset)
                            }
                        }
                        if showsInlineArtistTrackControls, let library {
                            artistTrackControls(song, library: library, selected: selectedInk)
                                .padding(.trailing, 8)
                            trackDuration(song, selected: selectedInk)
                                .padding(.trailing, 17)
                        }
                        if spaciousAlbumRows && !usesAlbumSelection, showsFavoriteButtons, let library {
                            let favorite = library.isSongFavorite(song)
                            favoriteButton(song, library: library, selected: selectedInk)
                                .opacity(hoveredTrack == index || favorite ? 1 : 0)
                        }
                        if showsArtistTrackControls {
                            LibraryToolbarMenu(title: "更多", symbol: "ellipsis", hasGlass: false,
                                               emphasized: true, emphasisColor: selectedInk ? .white : .pulse, size: 26) {
                                trackActions(song, index: index)
                            }
                        } else if usesAlbumSelection {
                            let menuInk = Color(white: colorScheme == .dark ? 0.62 : 0.5)
                            LibraryToolbarMenu(title: "更多", symbol: "ellipsis", hasGlass: false,
                                               emphasized: true, emphasisColor: menuInk, size: 26, iconSize: 14) {
                                trackActions(song, index: index)
                            }
                            .padding(.trailing, 6.5)
                        } else if albumTracks {
                            Menu {
                                trackActions(song, index: index)
                            } label: {
                                Label("更多", systemImage: "ellipsis").labelStyle(.iconOnly)
                            }
                            .menuIndicator(.hidden)
                            .buttonStyle(.borderless)
                            .tint(spaciousAlbumRows ? (selectedInk ? .white : .secondary) : nil)
                        }
                    }
                    .padding(.trailing, showsInlineArtistTrackControls ? 11 : 0)
                    .background(spaciousAlbumRows || showsInlineArtistTrackControls ? rowColor : .clear,
                                in: RoundedRectangle(cornerRadius: 7))
                    .overlay(alignment: .bottom) {
                        if usesAlbumSelection {
                            Divider()
                                .padding(.leading, 42)
                                .padding(.trailing, 6)
                                .allowsHitTesting(false)
                        } else if spaciousAlbumRows && !selected && !current {
                            Divider().padding(.leading, 47).allowsHitTesting(false)
                        }
                    }
                    .onHover { inside in
                        guard spaciousAlbumRows else { return }
                        if inside { hoveredTrack = index }
                        else if hoveredTrack == index { hoveredTrack = nil }
                    }
                    .contextMenu { trackActions(song, index: index) }
                    if let artistTrackRowID {
                        row.id(artistTrackRowID(index))
                    } else if let origin = albumOrigin?(index) {
                        row.draggable(QueueDrop.song(song, using: client, albumTrack: origin))
                    } else {
                        row
                    }
                }
            }
        }
        .focusable(handlesTrackKeyboardSelection)
        .focused($trackListFocused)
        .onChange(of: keyboardFocusRequest) { _, request in
            if request != nil, handlesTrackKeyboardSelection { trackListFocused = true }
        }
        .onChange(of: keyboardSelectionEnabled) {
            if !keyboardSelectionEnabled { trackListFocused = false }
        }
        .focusedValue(\.playSelectedTracks, selectedTrackPlaybackAction)
        .focusEffectDisabled(handlesTrackKeyboardSelection)
        .onKeyPress(keys: [.upArrow, .downArrow], phases: [.down, .repeat]) { press in
            guard press.modifiers.isEmpty else { return .ignored }
            return moveTrackSelection(by: press.key == .upArrow ? -1 : 1)
        }
        .onKeyPress(.return) {
            playTrackSelection()
        }
        .onGeometryChange(for: Bool.self) { geometry in
            geometry.size.width >= 340
        } action: { hasRoomForArtistTrackControls = $0 }
        .sheet(item: $infoSongs) { $0.view(using: client) }
        .sheet(item: $editingSong) { song in
            AddToPlaylistSheet(client: client, songs: [song])
        }
        .alert("无法更新歌曲", isPresented: Binding(
            get: { mutationIssue != nil },
            set: { if !$0 { mutationIssue = nil } }
        )) {
            Button("好", role: .cancel) {}
        } message: {
            Text(mutationIssue ?? "")
        }
    }

    private func trackNumber(_ song: Song, at index: Int) -> Int {
        guard albumTracks else { return index + 1 }
        if let track = song.track, track > 0 { return track }
        return (albumTrackIndices?[index] ?? index) + 1
    }

    private func moveTrackSelection(by offset: Int) -> KeyPress.Result {
        guard handlesTrackKeyboardSelection, let onSelect, !songs.isEmpty else { return .ignored }
        let next = selectedIndex.map { min(songs.count - 1, max(0, $0 + offset)) }
            ?? (offset > 0 ? 0 : songs.count - 1)
        if next != selectedIndex {
            onSelect(next)
            scrollToPlaylistTrack?(next)
            if let id = artistTrackRowID?(next) { scrollToArtistTrack?(id) }
        }
        return .handled
    }

    private func isPlayingRow(at index: Int) -> Bool {
        if let albumTrackIndices { return albumTrackIndices[index] == playingAlbumIndex }
        return songs[index].id == playback.currentLibrarySongID(using: client)
    }

    private var selectedTrackPlaybackAction: (() -> Void)? {
        guard playlistArtistWidth != nil || (spaciousAlbumRows && albumTrackIndices != nil), handlesTrackKeyboardSelection,
              let selectedIndex, songs.indices.contains(selectedIndex),
              !isPlayingRow(at: selectedIndex) else { return nil }
        return { _ = playTrackSelection() }
    }

    private func playTrackSelection() -> KeyPress.Result {
        guard handlesTrackKeyboardSelection, let selectedIndex,
              songs.indices.contains(selectedIndex) else { return .ignored }
        action(selectedIndex)
        return .handled
    }

    private func trackDuration(_ song: Song, selected: Bool) -> some View {
        Text(song.duration.map { clockText(Double($0)) } ?? "—")
            .monospacedDigit()
            .foregroundStyle(selected ? Color.white.opacity(0.82) : Color.secondary)
            .frame(width: Self.durationWidth, alignment: .trailing)
    }

    private func artistTrackControls(_ song: Song, library: Library, selected: Bool) -> some View {
        let _ = library.downloadRevision
        let downloaded = OfflineAudio.file(for: song, using: client) != nil
        let downloading = library.activeDownloadIDs.contains(song.id)
        let downloadTitle = downloading ? "正在下载" : downloaded ? "已下载" : "下载歌曲"
        return HStack(spacing: 44) {
            SongRatingStars(rating: library.rating(for: song),
                            setRating: { setTrackRating($0, for: song, library: library) },
                            compact: true, foreground: selected ? .white : .pulse)
                .disabled(library.restoredOffline || library.songRatingsSaving.contains(song.id))
            Button(downloadTitle, systemImage: downloading ? "arrow.down.circle" : downloaded ? "checkmark" : "arrow.down") {
                library.startDownloads([song], using: client)
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.plain)
            .foregroundStyle(selected ? Color.white : Color.pulse)
            .frame(width: 24)
            .disabled(downloaded || downloading || library.restoredOffline)
        }
    }

    private func setTrackRating(_ rating: Int, for song: Song, library: Library) {
        Task {
            do { try await library.setRating(rating, for: song, using: client) }
            catch { mutationIssue = error.localizedDescription }
        }
    }

    private func playlistRow(_ song: Song, index: Int, artistWidth: CGFloat) -> some View {
        let selected = selectedIndex == index
        let current = playback.currentLibrarySongID(using: client) == song.id
        return HStack(spacing: 5) {
            if let library { favoriteButton(song, library: library, selected: selected) }
            Button {
                onSelect?(index)
                if handlesTrackKeyboardSelection { trackListFocused = true }
            } label: {
                PlaylistTrackLabel(song: song, client: client, artistWidth: artistWidth, selected: selected)
                .frame(height: PlaylistTrackLabel.rowHeight)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onKeyPress(.return) {
                onSelect?(index)
                action(index)
                return .handled
            }
            .draggable(QueueDrop.song(song, using: client))
            .simultaneousGesture(TapGesture(count: 2).onEnded { action(index) })
            .accessibilityAddTraits(selected ? .isSelected : [])
            .accessibilityAction(named: Text("播放")) { action(index) }
            Menu {
                trackActions(song, index: index)
            } label: {
                Label("更多", systemImage: "ellipsis").labelStyle(.iconOnly)
            }
            .menuIndicator(.hidden)
            .menuStyle(.borderlessButton)
            .fixedSize()
            .frame(width: PlaylistTrackLabel.menuWidth)
            .tint(selected ? .white : .secondary)
        }
        .background(selected ? Color.pulse : current ? Color.pulse.opacity(0.11) : .clear,
                    in: RoundedRectangle(cornerRadius: 6))
        .overlay(alignment: .bottom) {
            Divider().padding(.leading, PlaylistTrackLabel.separatorLeading).allowsHitTesting(false)
        }
        .contextMenu { trackActions(song, index: index) }
    }

    private func favoriteButton(_ song: Song, library: Library, selected: Bool = false) -> some View {
        let favorite = library.isSongFavorite(song)
        let playlistStar = playlistArtistWidth != nil
        let accent: Color = playlistStar ? .musicRed : .pulse
        return Button {
            toggleFavorite(song, library: library)
        } label: {
            Image(systemName: favorite ? "star.fill" : "star")
                .font(showsArtistTrackControls ? .system(size: 9) : playlistStar ? .system(size: 10) : nil)
                .foregroundStyle(selected ? Color.white : favorite || showsArtistTrackControls ? accent : .secondary)
                .frame(width: showsArtistTrackControls ? 18 : 27, height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!library.canEditFavorites)
        .accessibilityLabel(favorite ? "取消喜爱" : "添加到喜爱歌曲")
    }

    @ViewBuilder private func trackActions(_ song: Song, index: Int) -> some View {
        if showsArtistTrackControls, let library {
            let rating = library.rating(for: song)
            Menu("评分") {
                ForEach(1...5, id: \.self) { value in
                    Button("\(value) 星") { setTrackRating(value, for: song, library: library) }
                }
                Button("清除评分") { setTrackRating(0, for: song, library: library) }
                    .disabled(rating == 0)
            }
            .disabled(library.restoredOffline || library.songRatingsSaving.contains(song.id))
            if !showsInlineArtistTrackControls {
                Button("下载歌曲", systemImage: "arrow.down") { library.startDownloads([song], using: client) }
                    .disabled(library.restoredOffline || library.activeDownloadIDs.contains(song.id)
                              || OfflineAudio.file(for: song, using: client) != nil)
            }
            Divider()
        }
        if spaciousAlbumRows, let library, library.canDownload(song, using: client) {
            Button("下载", systemImage: "arrow.down") {
                guard library.canDownload(song, using: client) else { return }
                library.startDownloads([song], using: client)
            }
            Divider()
        }
        TrackMenuItems(song: song, client: client, playback: playback,
                       showInfo: { infoSongs = SongInfoSequence(songs: songs, index: index) },
                       addToPlaylist: { editingSong = song },
                       reportError: { mutationIssue = $0 },
                       playlistDestination: albumPlaylistMenu?(song), albumOrigin: albumOrigin?(index))
    }

    private func toggleFavorite(_ song: Song, library: Library) {
        Task {
            do { try await library.toggleFavorite(song, using: client) }
            catch { mutationIssue = error.localizedDescription }
        }
    }

}

struct TrackMenuItems: View {
    @Environment(Library.self) private var library: Library?
    @Environment(\.showSongInLibrary) private var showSongInLibrary
    let song: Song
    let client: Navidrome
    let playback: Playback
    let showInfo: () -> Void
    var addToPlaylist: (() -> Void)? = nil
    let reportError: (String) -> Void
    var playlistDestination: PlaylistDestinationMenu? = nil
    var albumOrigin: QueueEntry.AlbumTrack? = nil

    var body: some View {
        Button("插播") { playback.enqueue([song], next: true, using: client, albumTracks: albumOrigin.map { [$0] }) }
        Button("添加到队列") { playback.enqueue([song], next: false, using: client, albumTracks: albumOrigin.map { [$0] }) }
        if let playlistDestination {
            playlistDestination.disabled(library?.restoredOffline == true)
        } else if let addToPlaylist {
            Button("添加到播放列表…", systemImage: "text.badge.plus", action: addToPlaylist)
                .disabled(library?.restoredOffline == true)
        }
        Divider()
        Button("显示简介…", action: showInfo)
        if let library {
            let favorite = library.isSongFavorite(song)
            Button(favorite ? "取消喜爱" : "喜爱",
                   systemImage: favorite ? "star.slash" : "star") {
                Task {
                    do { try await library.toggleFavorite(song, using: client) }
                    catch { reportError(error.localizedDescription) }
                }
            }
            .disabled(!library.canEditFavorites)
        }
        let recommendsLess = playback.recommendsLess(song, using: client)
        Button(recommendsLess ? "撤销减少推荐" : "减少推荐") {
            guard library?.client?.sessionID == client.sessionID else { return }
            playback.toggleRecommendLess(song, using: client)
        }
        .disabled(library?.client?.sessionID != client.sessionID)
        SongPinButton(song: song)
        Button("创建电台", systemImage: "dot.radiowaves.left.and.right") {
            playback.startSongStation(song, using: client)
        }
        .disabled(!playback.canStartSongStation(song, using: client))
        Divider()
        SongLibraryLinks(song: song, action: showSongInLibrary, albumTrack: albumOrigin)
        Divider()
        ShareLink(item: song.shareText) {
            Label("分享", systemImage: "square.and.arrow.up")
        }
    }
}


struct PlaylistTrackLabel: View {
    static let rowHeight: CGFloat = 56
    static let menuWidth: CGFloat = 32
    nonisolated static let separatorLeading: CGFloat = 84
    static let durationWidth: CGFloat = 36

    let song: Song
    let client: Navidrome
    let artistWidth: CGFloat
    var selected = false
    var playing = false

    var body: some View {
        HStack(spacing: 12) {
            Artwork(client: client, id: song.coverArt, size: 40, cornerRadius: 5)
                .overlay {
                    if playing {
                        RoundedRectangle(cornerRadius: 5).fill(.black.opacity(0.38))
                        TrackPlaybackIndicator(foreground: .white)
                    }
                }
            VStack(alignment: .leading, spacing: 1) {
                Text(song.title).font(MusicTypography.itemTitle).lineLimit(1)
                if let album = song.album {
                    Text(album).foregroundStyle(selected ? Color.white.opacity(0.82) : .secondary)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(song.artist ?? "—").lineLimit(1).frame(width: artistWidth, alignment: .leading)
                .foregroundStyle(selected ? Color.white.opacity(0.82) : .secondary)
            Text(song.duration.map { clockText(Double($0)) } ?? "—")
                .monospacedDigit().frame(width: Self.durationWidth, alignment: .trailing)
                .foregroundStyle(selected ? Color.white.opacity(0.82) : .secondary)
        }
        .font(MusicTypography.body)
        .foregroundStyle(selected ? .white : .primary)
        .accessibilityValue(playing ? "正在播放" : "")
    }
}

struct PlaylistTrackColumnHeader: View {
    let artistWidth: CGFloat

    var body: some View {
        HStack(spacing: 12) {
            Text("歌曲").frame(maxWidth: .infinity, alignment: .leading)
            Text("艺人").frame(width: artistWidth, alignment: .leading)
                .overlay(alignment: .leading) { separator }
            Text("时长").frame(width: PlaylistTrackLabel.durationWidth, alignment: .trailing)
                .overlay(alignment: .leading) { separator }
        }
        .font(MusicTypography.columnHeader)
        .foregroundStyle(.secondary)
        .padding(.leading, 35)
        .padding(.trailing, PlaylistTrackLabel.menuWidth + 5)
        .padding(.bottom, 8)
        .accessibilityHidden(true)
    }

    private var separator: some View {
        Rectangle()
            .fill(.separator)
            .frame(width: 1, height: 16)
            .offset(x: -12)
    }
}
