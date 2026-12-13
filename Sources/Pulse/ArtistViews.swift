import SwiftUI

struct ArtistsPage: View {
    @Environment(Library.self) private var library
    let client: Navidrome
    let playback: Playback
    @Binding var selection: Artist?
    let openAlbum: (Album) -> Void
    let isPinned: (Artist) -> Bool
    let togglePin: (Artist) -> Void
    var isVisible = true

    @LocalState private var filter = ""
    @LocalState private var ascending = true
    @LocalState private var selectedTrack: AlbumTrackSelection?

    var body: some View {
        VStack(spacing: 0) {
            LibraryTopBar("艺人") {
                LibraryNameSortMenu(ascending: $ascending)
                LibraryFindField(prompt: "在艺人中查找", text: $filter)
            }
            artistCatalog
        }
        .onChange(of: selection?.id) { selectedTrack = nil }
        .onChange(of: filter) { selectedTrack = nil }
        .onChange(of: library.downloadedMusicOnly) { selectedTrack = nil }
        .modifier(SelectedTrackCommands(song: isVisible ? selectedTrack?.song : nil, client: client, playback: playback,
                                        infoTracks: selectedTrack?.songs ?? [], infoIndex: selectedTrack?.index, albumOrigin: selectedTrack?.albumOrigin))
    }

    private var artistCatalog: some View {
        let downloadsOnly = library.downloadedMusicOnly
        return LibraryResource(empty: "还没有艺人", icon: "music.mic", load: { () async throws -> [Artist] in
            if downloadsOnly {
                return OfflineAudio.artists(from: OfflineAudio.downloadedSongs(using: client))
            }
            return try await client.artists()
        }) { artists in
            let query = filter.trimmingCharacters(in: .whitespacesAndNewlines)
            let filtered = artists.filter { query.isEmpty || $0.name.localizedStandardContains(query) }
            let current = filtered.first { $0.id == selection?.id }
            let ordered = filtered.sorted {
                $0.name.localizedStandardCompare($1.name) == (ascending ? .orderedAscending : .orderedDescending)
            }
            let visibleArtists = current.map { [$0] } ?? ordered
            HSplitView {
                List(selection: Binding(
                    get: { current?.id ?? "" },
                    set: { id in
                        if id.isEmpty { selection = nil }
                        else if let artist = artists.first(where: { $0.id == id }) { selection = artist }
                    }
                )) {
                    HStack(spacing: 9) {
                        Image(systemName: "music.mic")
                            .font(.system(size: 23))
                            .foregroundStyle(.secondary)
                            .frame(width: 36)
                        Text("所有艺人")
                        Spacer(minLength: 0)
                    }
                    .padding(.leading, 7)
                    .frame(height: 46)
                    .contentShape(Rectangle())
                    .tag("")
                    ForEach(ordered) { artist in
                        artistRow(artist).tag(artist.id)
                    }
                }
                .listStyle(.inset)
                .font(MusicTypography.body)
                // The inset list reserves 10 points above its first row on macOS 26.
                .padding(.top, -10)
                .clipped()
                .frame(minWidth: 120, idealWidth: 300, maxWidth: 300)

                ArtistTrackScrollView(isVisible: isVisible) {
                    LazyVStack(alignment: .leading, spacing: 24) {
                        ForEach(visibleArtists) { artist in
                            ArtistCatalogSection(artist: artist, client: client, playback: playback,
                                                 selectedTrack: $selectedTrack, openAlbum: openAlbum, isVisible: isVisible,
                                                 isPinned: isPinned(artist), togglePin: { togglePin(artist) },
                                                 inLibraryPane: true)
                        }
                    }
                    .padding(.horizontal, 30)
                    .padding(.vertical, 18)
                }
                .id(current?.id)
                .overlay {
                    if ordered.isEmpty {
                        ContentUnavailableView.search(text: query)
                    }
                }
                .frame(minWidth: 155, maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .id(library.downloadedMusicOnly ? library.downloadRevision : nil)
    }

    private func artistRow(_ artist: Artist) -> some View {
        HStack(spacing: 9) {
            Artwork(client: client, id: artist.coverArt, size: 36)
                .clipShape(Circle())
            Text(artist.name).lineLimit(1)
            Spacer(minLength: 0)
        }
        .padding(.leading, 7)
        .frame(height: 46)
        .overlay(alignment: .bottom) {
            Divider()
                .padding(.leading, 52)
                .padding(.trailing, 8)
                .offset(y: 4)
        }
        .contentShape(Rectangle())
    }
}

struct ContextualArtistDetail: View {
    let artist: Artist
    let client: Navidrome
    let playback: Playback
    let openAlbum: (Album) -> Void
    let back: () -> Void
    let isPinned: Bool
    let togglePin: () -> Void
    let isVisible: Bool

    @LocalState private var selectedTrack: AlbumTrackSelection?

    var body: some View {
        VStack(spacing: 0) {
            LibraryTopBar(leadingInset: LibraryBackButton.leadingInset) {
                LibraryBackButton(action: back)
            } trailing: {
                EmptyView()
            }
            ArtistTrackScrollView(isVisible: isVisible) {
                ArtistCatalogSection(artist: artist, client: client, playback: playback,
                                     selectedTrack: $selectedTrack, openAlbum: openAlbum, isVisible: isVisible,
                                     isPinned: isPinned, togglePin: togglePin)
                    .padding(.horizontal, 24)
                    .padding(.vertical, 18)
            }
        }
        .modifier(SelectedTrackCommands(song: isVisible ? selectedTrack?.song : nil, client: client, playback: playback,
                                        infoTracks: selectedTrack?.songs ?? [], infoIndex: selectedTrack?.index, albumOrigin: selectedTrack?.albumOrigin))
    }
}

private struct ArtistActionsMenu: View {
    let isPinned: Bool
    let togglePin: () -> Void

    var body: some View {
        LibraryToolbarMenu(title: "更多艺人操作", symbol: "ellipsis", emphasized: true, size: 26) {
            Button(isPinned ? "取消置顶艺人" : "置顶艺人", systemImage: isPinned ? "pin.slash" : "pin",
                   action: togglePin)
        }
    }
}

actor ArtistAlbumTracks {
    private var requests: [String: Task<[Song], Error>] = [:]

    func tracks(for albumID: String, using client: Navidrome) async throws -> [Song] {
        try Task.checkCancellation()
        if let request = requests[albumID] { return try await request.value }

        let request = Task { try await client.album(id: albumID).song ?? [] }
        requests[albumID] = request
        do {
            return try await request.value
        } catch {
            requests[albumID] = nil
            throw error
        }
    }
}

private struct ArtistCatalogSection: View {
    @Environment(Library.self) private var library
    let artist: Artist
    let client: Navidrome
    let playback: Playback
    @Binding var selectedTrack: AlbumTrackSelection?
    let openAlbum: (Album) -> Void
    let isVisible: Bool
    let isPinned: Bool
    let togglePin: () -> Void
    var inLibraryPane = false
    @LocalState private var catalogTracks = ArtistAlbumTracks()
    @LocalState private var loadedArtist: Artist?
    @LocalState private var loadedDownloadRevision: Int?
    @LocalState private var playbackRequest: PlaybackRequest?
    @LocalState private var issue: String?
    private struct PlaybackRequest: Equatable {
        let id = UUID()
        let shuffled: Bool
        let itemID: UUID
        let downloadRevision: Int?
    }

    private var downloadRevision: Int? {
        library.downloadedMusicOnly ? library.downloadRevision : nil
    }

    private var availableAlbums: [Album] {
        guard loadedDownloadRevision == downloadRevision else { return [] }
        return loadedArtist?.album ?? []
    }

    private func requestPlayback(shuffled: Bool) {
        playbackRequest = PlaybackRequest(shuffled: shuffled, itemID: playback.itemID,
                                          downloadRevision: downloadRevision)
    }

    var body: some View {
        let revision = downloadRevision
        let downloadsOnly = revision != nil
        return VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center, spacing: 10) {
                Text(artist.name).font(MusicTypography.detailTitle).lineLimit(2)
                Spacer(minLength: 0)
                if playbackRequest != nil { ProgressView().controlSize(.small) }
                LibraryToolbarButton(title: "播放艺人", symbol: "play.fill", size: 26, emphasized: true) {
                    requestPlayback(shuffled: false)
                }
                .disabled(playbackRequest != nil || availableAlbums.isEmpty)
                LibraryToolbarButton(title: "随机播放艺人", symbol: "shuffle", size: 26, emphasized: true) {
                    requestPlayback(shuffled: true)
                }
                .disabled(playbackRequest != nil || availableAlbums.isEmpty)
                let favorite = library.isArtistFavorite(loadedArtist ?? artist)
                LibraryToolbarButton(title: favorite ? "取消喜爱艺人" : "喜爱艺人",
                                     symbol: favorite ? "star.fill" : "star", size: 26, emphasized: true) {
                    toggleFavorite()
                }
                .disabled(library.artistFavoritesSaving.contains(artist.id) || loadedArtist == nil || library.downloadedMusicOnly)
                .accessibilityAddTraits(favorite ? .isSelected : [])
                ArtistActionsMenu(isPinned: isPinned, togglePin: togglePin)
            }
            .controlSize(.small)
            .padding(.leading, inLibraryPane ? 10 : 0)
            .offset(y: inLibraryPane ? -4 : 0)

            LibraryResource(empty: "这位艺人暂无专辑", icon: "square.stack", load: {
                if downloadsOnly {
                    let local = OfflineAudio.artists(from: OfflineAudio.downloadedSongs(using: client))
                    return local.first { $0.id == artist.id }.map { [$0] } ?? []
                }
                if !inLibraryPane, artist.album != nil { return [artist] }
                return [try await client.artist(id: artist.id)]
            }) { details in
                if let detail = details.first {
                    let albums = detail.album ?? []
                    LazyVStack(alignment: .leading, spacing: 14) {
                        if albums.isEmpty {
                            Text("这位艺人暂无专辑")
                                .font(MusicTypography.metadata)
                                .foregroundStyle(.secondary)
                        }
                        ForEach(albums) { album in
                            ArtistAlbumSection(album: album, client: client, playback: playback,
                                               artistID: artist.id, selectedTrack: $selectedTrack, openAlbum: openAlbum,
                                               alignsWithArtistHeader: inLibraryPane && album.id == albums.first?.id,
                                               catalogTracks: catalogTracks)
                        }
                    }
                    .onAppear {
                        loadedArtist = detail
                        loadedDownloadRevision = revision
                    }
                }
            }
            .id(revision)
            if let issue {
                Text(issue).font(MusicTypography.body).foregroundStyle(Color.pulse)
            }
        }
        .onChange(of: isVisible) {
            if !isVisible { playbackRequest = nil }
        }
        .task(id: isVisible ? playbackRequest : nil) { [request = playbackRequest] in
            if let request { await start(request) }
        }
    }

    private func toggleFavorite() {
        guard let loadedArtist else { return }
        issue = nil
        Task {
            do {
                try await library.toggleArtistFavorite(loadedArtist, using: client)
            } catch {
                if library.client?.sessionID == client.sessionID { issue = error.localizedDescription }
            }
        }
    }

    private func isCurrent(_ request: PlaybackRequest) -> Bool {
        !Task.isCancelled && isVisible && playbackRequest == request &&
            playback.itemID == request.itemID && downloadRevision == request.downloadRevision &&
            library.client?.sessionID == client.sessionID
    }

    private func start(_ request: PlaybackRequest) async {
        defer { if playbackRequest == request { playbackRequest = nil } }
        guard isCurrent(request) else { return }
        let albums = availableAlbums
        guard !albums.isEmpty else { return }
        issue = nil
        do {
            var songs: [Song] = []
            var origins: [QueueEntry.AlbumTrack?] = []
            for album in albums {
                guard isCurrent(request) else { return }
                let tracks: [Song]
                if let loaded = album.song {
                    tracks = loaded
                } else if request.downloadRevision == nil {
                    tracks = try await catalogTracks.tracks(for: album.id, using: client)
                } else {
                    continue
                }
                songs += tracks
                if request.downloadRevision == nil {
                    origins += QueueEntry.AlbumTrack.origins(albumID: album.id, songs: tracks)
                } else {
                    origins += Array(repeating: nil, count: tracks.count)
                }
            }
            guard isCurrent(request) else { return }
            let indices = library.scopedSongIndices(songs, using: client)
            songs = indices.map { songs[$0] }
            let albumTracks = indices.map { origins[$0] }
            guard !songs.isEmpty else {
                issue = "这位艺人暂无可播放的歌曲。"
                return
            }
            if request.shuffled { playback.playShuffled(songs, using: client, albumTracks: albumTracks) }
            else { playback.play(songs, using: client, albumTracks: albumTracks) }
        } catch {
            if isCurrent(request) { issue = error.localizedDescription }
        }
    }

}

struct AlbumTrackSelection {
    let albumID: String
    let artistID: String?
    let index: Int
    let songs: [Song]
    var albumOrigin: QueueEntry.AlbumTrack? = nil
    var song: Song { songs[index] }

}

struct ArtistTrackRowID: Hashable {
    let artistID: String
    let albumID: String
    let index: Int
}

private struct ScrollToArtistTrackKey: EnvironmentKey {
    static var defaultValue: ((ArtistTrackRowID) -> Void)? { nil }
}

extension EnvironmentValues {
    var scrollToArtistTrack: ((ArtistTrackRowID) -> Void)? {
        get { self[ScrollToArtistTrackKey.self] }
        set { self[ScrollToArtistTrackKey.self] = newValue }
    }
}

private struct ArtistTrackScrollView<Content: View>: View {
    let isVisible: Bool
    @ViewBuilder let content: Content

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView { content }
                .contentMargins(.bottom, PlayerBar.scrollClearance, for: .scrollContent)
                .environment(\.scrollToArtistTrack) { id in
                    if isVisible { proxy.scrollTo(id, anchor: .center) }
                }
        }
    }
}

struct ArtistAlbumSection: View {
    private struct RowIdentity: Equatable {
        let songID: String
        let origin: QueueEntry.AlbumTrack?
    }

    @Environment(Library.self) private var library
    let album: Album
    let client: Navidrome
    let playback: Playback
    var artistID: String?
    var genre: MusicGenre?
    @Binding var selectedTrack: AlbumTrackSelection?
    let openAlbum: (Album) -> Void
    var alignsWithArtistHeader = false
    var catalogTracks: ArtistAlbumTracks?

    var body: some View {
        let downloadsOnly = library.downloadedMusicOnly
        return VStack(alignment: .leading, spacing: 7) {
            Divider()
                .padding(.leading, alignsWithArtistHeader ? 10 : 0)
                .offset(y: alignsWithArtistHeader ? -5 : 0)
            Button { openAlbum(album) } label: {
                if artistID != nil {
                    Artwork(client: client, id: album.coverArt, size: 116, cornerRadius: 7)
                        .padding(.top, 18)
                        .padding(.bottom, 33)
                } else {
                    HStack(spacing: 12) {
                        Artwork(client: client, id: album.coverArt, size: 68)
                        albumHeading(showChevron: true)
                    }
                }
            }
            .buttonStyle(.plain)
            .accessibilityLabel(album.name)
            .accessibilityHint("打开专辑详情")
            LibraryResource(empty: genre == nil ? "专辑暂无曲目" : "此专辑没有该类型的曲目", icon: "music.note", load: {
                let tracks: [Song]
                if let songs = album.song {
                    tracks = songs
                } else if downloadsOnly {
                    tracks = OfflineAudio.downloadedSongs(using: client).filter { $0.albumId == album.id }
                } else if let catalogTracks {
                    tracks = try await catalogTracks.tracks(for: album.id, using: client)
                } else {
                    tracks = try await client.album(id: album.id).song ?? []
                }
                if let genre, !tracks.contains(where: genre.contains) { return [] }
                return tracks
            }) { (tracks: [Song]) in
                let indices = library.scopedSongIndices(tracks, using: client).filter {
                    genre?.contains(tracks[$0]) ?? true
                }
                let songs = indices.map { tracks[$0] }
                let origins = QueueEntry.AlbumTrack.origins(albumID: album.id, songs: tracks)
                let albumTracks: [QueueEntry.AlbumTrack?] = indices.map {
                    library.downloadedMusicOnly ? nil : origins[$0]
                }
                if artistID != nil {
                    HStack(spacing: 8) {
                        Button { openAlbum(album) } label: { albumHeading(showChevron: false) }
                            .buttonStyle(.plain)
                        albumActions(songs, albumTracks: albumTracks)
                    }
                    .padding(.bottom, 21)
                    Divider()
                }
                let selectedIndex: Int? = selectedTrack.flatMap { selection in
                    guard selection.albumID == album.id, selection.artistID == artistID else { return nil }
                    if let origin = selection.albumOrigin {
                        return origin.position(of: selection.song.id, in: tracks).flatMap { indices.firstIndex(of: $0) }
                    }
                    guard songs.indices.contains(selection.index),
                          songs[selection.index].id == selection.song.id else { return nil }
                    return selection.index
                }
                let select: (Int) -> Void = { index in
                    selectedTrack = AlbumTrackSelection(albumID: album.id, artistID: artistID,
                                                        index: index, songs: songs, albumOrigin: albumTracks[index])
                }
                SongList(songs: songs, playback: playback, client: client,
                         showsFavoriteButtons: true, albumTracks: true,
                         albumTrackIndices: indices,
                         playingAlbumIndex: playback.playingAlbumPosition(albumID: album.id, songs: tracks, using: client),
                         showsArtistTrackControls: artistID != nil,
                         artistTrackRowID: artistID.map { artistID in
                             { index in ArtistTrackRowID(artistID: artistID, albumID: album.id, index: index) }
                         },
                         selectedIndex: selectedIndex, albumOrigin: { albumTracks[$0] }, onSelect: select) { index in
                    select(index)
                    playback.play(songs, at: index, using: client, albumTracks: albumTracks)
                }
                .onChange(of: zip(songs, albumTracks).map { RowIdentity(songID: $0.0.id, origin: $0.1) }) {
                    guard selectedTrack?.albumID == album.id, selectedTrack?.artistID == artistID else { return }
                    if let selectedIndex { select(selectedIndex) }
                    else { selectedTrack = nil }
                }
                .padding(.leading, artistID != nil ? -24 : 0)
            }
        }
    }

    private func albumActions(_ songs: [Song], albumTracks: [QueueEntry.AlbumTrack?]) -> some View {
        let _ = library.downloadRevision
        let downloading = songs.contains { library.activeDownloadIDs.contains($0.id) }
        let remaining = songs.filter { OfflineAudio.file(for: $0, using: client) == nil }
        let title = downloading ? "正在下载" : remaining.isEmpty ? "已下载" : "下载专辑"
        let downloadSymbol = downloading ? "arrow.down.circle" : remaining.isEmpty ? "checkmark" : "arrow.down"
        return HStack(spacing: 10) {
            LibraryToolbarButton(title: title, symbol: downloadSymbol, size: 26, emphasized: true) {
                library.startDownloads(remaining, using: client)
            }
            .disabled(library.restoredOffline || downloading || remaining.isEmpty)
            LibraryToolbarMenu(title: "更多专辑操作", symbol: "ellipsis", emphasized: true, size: 26) {
                Button("播放", systemImage: "play.fill") { playback.play(songs, using: client, albumTracks: albumTracks) }
                Button("随机播放", systemImage: "shuffle") { playback.playShuffled(songs, using: client, albumTracks: albumTracks) }
                Button("插播") { playback.enqueue(songs, next: true, using: client, albumTracks: albumTracks) }
                Button("添加到队列") { playback.enqueue(songs, next: false, using: client, albumTracks: albumTracks) }
                Divider()
                Button("打开专辑") { openAlbum(album) }
            }
        }
    }

    private func albumHeading(showChevron: Bool) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: showChevron ? 5 : 10) {
                Text(album.name)
                    .font(showChevron ? MusicTypography.sectionTitle : .system(size: 19, weight: .semibold))
                    .lineLimit(2)
                let metadata = [album.genre, album.year.map(String.init)]
                    .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
                if !metadata.isEmpty {
                    Text(metadata).font(MusicTypography.metadata).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
            if showChevron {
                Image(systemName: "chevron.right").font(MusicTypography.metadata).foregroundStyle(.secondary)
            }
        }
        .contentShape(Rectangle())
    }

}
