import AppKit
import SwiftUI

private struct TrackViewOptionsKey: FocusedValueKey {
    typealias Value = Binding<Bool>
}

private struct TrackStatusBarAvailableKey: FocusedValueKey {
    typealias Value = Bool
}

extension FocusedValues {
    var trackViewOptions: Binding<Bool>? {
        get { self[TrackViewOptionsKey.self] }
        set { self[TrackViewOptionsKey.self] = newValue }
    }

    var trackStatusBarAvailable: Bool? {
        get { self[TrackStatusBarAvailableKey.self] }
        set { self[TrackStatusBarAvailableKey.self] = newValue }
    }
}

private struct RemovePlaylistTracksKey: FocusedValueKey {
    typealias Value = () -> Void
}

extension FocusedValues {
    var removePlaylistTracks: (() -> Void)? {
        get { self[RemovePlaylistTracksKey.self] }
        set { self[RemovePlaylistTracksKey.self] = newValue }
    }
}

private struct CreatePlaylistFromSelectionKey: FocusedValueKey {
    typealias Value = () -> Void
}

private struct AddPlaylistTracksKey: FocusedValueKey {
    typealias Value = () -> Void
}

private struct PlaylistDestinationsKey: FocusedValueKey {
    typealias Value = PlaylistDestinationMenu
}

struct TrackSelectionActions {
    let enqueue: (Bool) -> Void
    let createStation: (() -> Void)?
    let download: (() -> Void)?
}

private struct TrackSelectionActionsKey: FocusedValueKey {
    typealias Value = TrackSelectionActions
}

extension FocusedValues {
    var trackSelectionActions: TrackSelectionActions? {
        get { self[TrackSelectionActionsKey.self] }
        set { self[TrackSelectionActionsKey.self] = newValue }
    }

    var createPlaylistFromSelection: (() -> Void)? {
        get { self[CreatePlaylistFromSelectionKey.self] }
        set { self[CreatePlaylistFromSelectionKey.self] = newValue }
    }

    var addPlaylistTracks: (() -> Void)? {
        get { self[AddPlaylistTracksKey.self] }
        set { self[AddPlaylistTracksKey.self] = newValue }
    }

    var playlistDestinations: PlaylistDestinationMenu? {
        get { self[PlaylistDestinationsKey.self] }
        set { self[PlaylistDestinationsKey.self] = newValue }
    }
}

struct TrackTable: View {
    let songs: [Song]
    let client: Navidrome
    let playback: Playback
    var reveal: SongRevealRequest? = nil
    var optionsPresented: Binding<Bool>? = nil
    let removeTracks: (([Int], Bool) -> Void)?
    let removesDownloads: Bool
    let loadMore: (() -> Void)?
    let playlistArtistWidth: CGFloat?
    let playlistHeader: AnyView?
    let playlistFooter: AnyView?
    let playlistID: String?
    let playlistTracks: [QueueEntry.PlaylistTrack]
    let playlistOrder: String?
    let onRevealHandled: ((UUID) -> Void)?
    let tableHeader: ((AnyView?) -> AnyView)?
    let hasMoreTracks: Bool
    let canAdvanceToNextPage: Bool
    @LocalState private var localOptionsPresented = false
    @AppStorage private var columns: TableColumnCustomization<Row>
    @AppStorage private var alwaysShowsArtwork: Bool
    @AppStorage private var artworkSizeStep: Double

    init(songs: [Song], client: Navidrome, playback: Playback, reveal: SongRevealRequest? = nil,
         optionsPresented: Binding<Bool>? = nil, removeTracks: (([Int], Bool) -> Void)? = nil,
         removesDownloads: Bool = false,
         loadMore: (() -> Void)? = nil, playlistArtistWidth: CGFloat? = nil,
         playlistHeader: AnyView? = nil, playlistFooter: AnyView? = nil, hasMoreTracks: Bool = false,
         canAdvanceToNextPage: Bool = false, tableHeader: ((AnyView?) -> AnyView)? = nil,
         playlistID: String? = nil, playlistTracks: [QueueEntry.PlaylistTrack] = [],
         playlistOrder: String? = nil, onRevealHandled: ((UUID) -> Void)? = nil) {
        self.songs = songs
        self.client = client
        self.playback = playback
        self.reveal = reveal
        self.optionsPresented = optionsPresented
        self.removeTracks = removeTracks
        self.removesDownloads = removesDownloads
        self.loadMore = loadMore
        self.playlistArtistWidth = playlistArtistWidth
        self.playlistHeader = playlistHeader
        self.playlistFooter = playlistFooter
        self.playlistID = playlistID
        self.playlistTracks = playlistTracks
        self.playlistOrder = playlistOrder
        self.onRevealHandled = onRevealHandled
        self.hasMoreTracks = hasMoreTracks
        self.canAdvanceToNextPage = canAdvanceToNextPage
        self.tableHeader = tableHeader
        let key = optionsPresented == nil ? "playlistTrackColumns" : "libraryTrackColumns"
        _columns = AppStorage(key)
        _alwaysShowsArtwork = AppStorage(wrappedValue: false, key + ".alwaysShowsArtwork")
        _artworkSizeStep = AppStorage(wrappedValue: 0, key + ".artworkSizeStep")
    }
    @Environment(Library.self) private var library: Library?
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.showSongInLibrary) private var showSongInLibrary
    @Environment(\.showPlaybackSongLocation) private var showLocationRequest
    @LocalState private var selection = Set<RowID>()
    @LocalState private var handledReveal: UUID?
    @FocusState private var playlistListFocused: Bool
    @LocalState private var pendingPageAdvance: PageAdvance?
    @LocalState private var playbackRows: [UUID: RowID] = [:]
    @LocalState private var transientSort: [KeyPathComparator<Row>] = []
    @AppStorage("libraryTrackColumnWidths") private var songColumnWidths = Data()
    @AppStorage("libraryTrackSort") private var savedSort = ""
    @AppStorage("downloadedTrackSort") private var downloadedSort = ""
    @LocalState private var playlistAddition: PlaylistAddition?
    @LocalState private var playlistDestinations: (request: PlaylistDestinationRequest, result: Result<[MusicPlaylist], Error>)?
    @LocalState private var playlistDestinationRetry = 0
    @LocalState private var addingToPlaylist = false
    @LocalState private var personalOptionsExpanded = true
    @LocalState private var statisticsOptionsExpanded = true
    @LocalState private var fileOptionsExpanded = false

    private struct PlaylistAddition: Identifiable {
        let id = UUID()
        let songs: [Song]
    }
    private struct PlaylistDestinationRequest: Equatable {
        let session: UUID
        let revision: Int
        let retry: Int
    }
    @LocalState private var infoSongs: SongInfoSequence?
    @LocalState private var issue: String?

    private enum RowID: Hashable {
        case song(String)
        case position(Int)

        var position: Int? {
            if case .position(let index) = self { return index }
            return nil
        }
    }

    private struct TrackIdentity: Equatable {
        let songID: String
        let playlistTrack: QueueEntry.PlaylistTrack?
    }

    private struct PageAdvance {
        let id = UUID()
        let anchor: RowID
    }

    private struct Row: Identifiable {
        let id: RowID
        let song: Song
        let favorite: Bool
        let rating: Int
        let addedAt: Date?
        let lastPlayedAt: Date?
        var sortingAddedAt: Date { addedAt ?? .distantPast }
        var sortingLastPlayedAt: Date { lastPlayedAt ?? .distantPast }
        var title: String { song.title }
        var sortingTitle: String { song.sortingTitle }
        var artist: String { song.artist ?? "" }
        var album: String { song.album ?? "" }
        var genre: String { song.genre ?? "" }
        var albumArtist: String { song.displayAlbumArtist ?? "" }
        var composer: String { song.displayComposer ?? "" }
        var grouping: String { song.groupings?.joined(separator: ", ") ?? "" }
        var bpm: Int { song.bpm ?? 0 }
        var comment: String { song.comment ?? "" }
        var duration: Int { song.duration ?? -1 }
        var playCount: Int { song.playCount ?? -1 }
        var track: Int { song.track ?? 0 }
        var disc: Int { song.discNumber ?? 0 }
        var year: Int { song.year ?? 0 }
        var bitRate: Int { song.bitRate ?? 0 }
        var samplingRate: Int { song.samplingRate ?? 0 }
        var bitDepth: Int { song.bitDepth ?? 0 }
        var channelCount: Int { song.channelCount ?? 0 }
        var size: Int64 { song.size ?? 0 }
        var format: String { song.suffix?.uppercased() ?? "" }
    }

    private enum Column: String, CaseIterable, Identifiable {
        case title = "标题"
        case download = "下载状态"
        case duration = "时长"
        case artist = "艺人"
        case album = "专辑"
        case genre = "类型"
        case albumArtist = "专辑艺人"
        case composer = "作曲者"
        case grouping = "归类"
        case favorite = "喜爱"
        case rating = "评分"
        case playCount = "播放次数"
        case addedAt = "添加日期"
        case lastPlayedAt = "上次播放时间"
        case bpm = "每分钟拍数"
        case comment = "注释"
        case track = "音轨编号"
        case disc = "光盘编号"
        case year = "年份"
        case bitRate = "比特率"
        case samplingRate = "采样率"
        case bitDepth = "位深度"
        case channelCount = "声道"
        case size = "大小"
        case format = "种类"

        var id: String { String(describing: self) }
        var isFileInformation: Bool { [.bitRate, .samplingRate, .bitDepth, .channelCount, .size, .format].contains(self) }
        var visibleByDefault: Bool {
            [.download, .duration, .artist, .album, .genre, .favorite, .playCount].contains(self)
        }
    }

    private static let artworkColumnID = "albumArtwork"

    private var showsArtwork: Bool {
        columns[visibility: Self.artworkColumnID] == .visible
    }

    private var artworkSize: CGFloat {
        switch artworkSizeStep {
        case 1: 32
        case 2: 48
        default: 18
        }
    }

    @AppStorage("songTableDisplaySize") private var tableSize = MusicDisplaySize.medium
    @AppStorage("showsStarRatingsByDefault") private var showsStarRatingsByDefault = false
    @AppStorage("showsTrackStatusBar") private var showsTrackStatusBar = false

    var body: some View {
        let favorites = library?.favorites.map { Set($0.map(\.id)) }
        let rows = songs.enumerated().map { offset, entry in
            let song = playback.refreshedPlayStatistics(for: entry, using: client)
            return Row(id: tableHeader == nil ? .position(offset) : .song(song.id), song: song, favorite: favorites?.contains(song.id) ?? (song.starred?.isEmpty == false),
                rating: library?.rating(for: song) ?? song.userRating ?? 0,
                addedAt: song.addedAt, lastPlayedAt: song.lastPlayedAt)
        }
        let currentSort = sort
        let ordered = currentSort.isEmpty ? rows : rows.sorted(using: currentSort)
        let trackIdentities = songs.enumerated().map {
            TrackIdentity(songID: $0.element.id, playlistTrack: playlistTrack(for: .position($0.offset)))
        }
        let currentRowID = playingRow(in: ordered)
        let selectedRows = ordered.filter { selection.contains($0.id) }
        let selectedRow = selectedRows.count == 1 ? selectedRows.first : nil
        let selectedSong = selectedRow?.song
        let selectedSongs = selectedRows.map(\.song)
        let artworkRows = showsArtwork ? albumArtworkRows(in: ordered) : [:]
        let rowHeight = tableSize.tableHeight
        let pageAdvanceIndex = nextPageRow(in: ordered)
        let nativeReveal: TrackTableBottomInset.Reveal? = if playlistArtistWidth == nil, let reveal,
            handledReveal != reveal.id,
            let row = revealedRow(for: reveal, in: ordered),
            let index = ordered.firstIndex(where: { $0.id == row.id }) {
            .init(id: reveal.id, row: index, rowCount: ordered.count, takesKeyboardFocus: true, complete: {
                handledReveal = reveal.id
                selection = [row.id]
                onRevealHandled?(reveal.id)
            })
        } else if let pendingPageAdvance, let index = pageAdvanceIndex {
            .init(id: pendingPageAdvance.id, row: index, rowCount: ordered.count, isCurrent: {
                self.pendingPageAdvance?.id == pendingPageAdvance.id && selection == [pendingPageAdvance.anchor]
            }, complete: {
                self.pendingPageAdvance = nil
                selection = [ordered[index].id]
            })
        } else { nil }
        let table = ScrollViewReader { proxy in
            VStack(spacing: 0) {
                if let tableHeader {
                    tableHeader(showsTrackStatusBar ? AnyView(statusBar(selection: selectedSongs)) : nil)
                        .background(Color(nsColor: .textBackgroundColor))
                        .zIndex(1)
                }
                if let width = playlistArtistWidth {
                    playlistList(ordered, artistWidth: width, currentRowID: currentRowID)
                } else {
                    Table(ordered, selection: $selection, sortOrder: Binding(get: { sort }, set: { sort = $0 }), columnCustomization: $columns) {
                        artworkColumn(for: artworkRows)
                        coreColumns(currentRowID: currentRowID, ordered: ordered)
                        numberingColumns
                        metadataColumns
                        statisticsColumns
                        fileColumns
                        ratingColumn
                    }
                    .tableStyle(.bordered)
                    .clipped()
                    .background {
                        TrackTableBottomInset(bottom: PlayerBar.scrollClearance,
                                              keepsHeaderVisible: tableHeader != nil,
                                              songColumnWidths: tableHeader == nil ? nil : $songColumnWidths,
                                              loadMore: loadMore, reveal: nativeReveal,
                                              usesFixedRowHeight: tableHeader != nil && tableSize == .medium && !showsArtwork)
                    }
                    .environment(\.defaultMinListRowHeight, showsArtwork ? max(rowHeight, artworkSize + 4) : rowHeight)
                    .alternatingRowBackgrounds()
                    .font(tableSize.tableFont)
                    .contextMenu(forSelectionType: RowID.self) { selected in
                        trackActions(for: selected, in: ordered)
                    } primaryAction: { selected in
                        playSelection(selected, in: ordered)
                    }
                    .focusedValue(\.playSelectedTracks, isEnabled ? startSelectedTracks(in: ordered) : nil)
                    .focusedValue(\.clearTrackSelection, isEnabled ? clearTrackSelection : nil)
                    .onKeyPress(.downArrow, phases: [.down, .repeat]) { press in
                        guard press.modifiers.isEmpty else { return .ignored }
                        return requestPageAdvance(after: ordered.last?.id)
                    }
                    .onDeleteCommand(perform: playlistRemovalAction)
                    .onKeyPress(.delete, phases: .down, action: handlePlaylistDelete)
                }
            }
            .onChange(of: trackIdentities) { old, new in
                if pageAdvanceIndex == nil { pendingPageAdvance = nil }
                if tableHeader != nil {
                    let available = Set(new.map { RowID.song($0.songID) })
                    if !selection.isSubset(of: available) {
                        selection.formIntersection(available)
                    }
                    return
                }
                guard !new.starts(with: old) else { return }
                if playlistID != nil {
                    selection = Set(selection.compactMap { rowID in
                        guard let index = rowID.position, old.indices.contains(index),
                              old[index].playlistTrack != nil,
                              let updatedIndex = new.firstIndex(of: old[index]) else { return nil }
                        return .position(updatedIndex)
                    })
                    playbackRows.removeAll()
                    return
                }
                selection.removeAll()
                playbackRows.removeAll()
                if let reveal, let row = revealedRow(for: reveal, in: ordered) {
                    selection = [row.id]
                    proxy.scrollTo(row.id)
                }
            }
            .onChange(of: selection) {
                if let pendingPageAdvance, selection != [pendingPageAdvance.anchor] {
                    self.pendingPageAdvance = nil
                }
            }
            .onChange(of: currentSort) { pendingPageAdvance = nil }
            .onChange(of: playlistOrder) { transientSort = [] }
            .onChange(of: canAdvanceToNextPage) {
                if !canAdvanceToNextPage && pageAdvanceIndex == nil { pendingPageAdvance = nil }
            }
            .onChange(of: reveal?.id, initial: true) {
                pendingPageAdvance = nil
                guard tableHeader == nil, let reveal else { return }
                if let row = revealedRow(for: reveal, in: ordered) {
                    guard playlistArtistWidth != nil else { return }
                    selection = [row.id]
                    proxy.scrollTo(row.id)
                    playlistListFocused = true
                    handledReveal = reveal.id
                    onRevealHandled?(reveal.id)
                } else if reveal.playlistTrack?.playlistID == playlistID, playlistID != nil {
                    selection.removeAll()
                }
            }

        }
        let menuActions: LibrarySortMenuActions? = isEnabled && playlistArtistWidth == nil ? sortMenuActions : nil
        let menuRow = isEnabled ? selectedRow : nil
        let menuSongs = isEnabled ? selectedSongs : []
        let focusedTable = table
            .focusedSceneValue(\.trackViewOptions, isEnabled && playlistArtistWidth == nil ? optionsPresented ?? $localOptionsPresented : nil)
            .focusedSceneValue(\.librarySortMenu, menuActions)
        return focusedTable
        .focusedSceneValue(\.trackStatusBarAvailable, isEnabled && tableHeader != nil)
        .background {
            TrackOptionsPanel(isPresented: optionsPresented ?? $localOptionsPresented, content: viewOptions)
        }
        .focusedSceneValue(\.showSongInfo, menuRow.map { row in { showInfo(for: row, in: ordered) } })
        .focusedSceneValue(\.songLibrarySelection, menuRow.map { row in
            SongLibrarySelection(song: row.song, action: showSongInLibrary,
                                 playlistTrack: playlistTrack(for: row.id), locationRequest: showLocationRequest)
        })
        .focusedSceneValue(\.removePlaylistTracks, isEnabled ? playlistRemovalAction : nil)
        .onChange(of: removesDownloads ? songs.map(\.id) : []) { selection.removeAll() }
        .sheet(item: $infoSongs) { $0.view(using: client) }
        .focusedSceneValue(\.playlistDestinations, playlistDestinationMenu(for: menuSongs))
        .task(id: playlistDestinationRequest) {
            await loadPlaylistDestinations(playlistDestinationRequest)
        }
        .focusedSceneValue(\.trackSelectionActions, menuSongs.isEmpty ? nil : TrackSelectionActions(
            enqueue: { next in enqueueRows(selectedRows, next: next) },
            createStation: selectedSong.flatMap(stationAction),
            download: downloadAction(for: selectedSongs)
        ))
        .focusedSceneValue(\.createPlaylistFromSelection, createPlaylistAction(for: menuSongs))
        .sheet(item: $playlistAddition) { addition in
            PlaylistCreationSheet(client: client, songs: addition.songs)
        }
        .alert("无法更新歌曲", isPresented: Binding(
            get: { issue != nil },
            set: { if !$0 { issue = nil } }
        )) {
            Button("好", role: .cancel) {}
        } message: {
            Text(issue ?? "")
        }
    }

    private func statusBar(selection: [Song]) -> some View {
        let tracks = selection.isEmpty ? songs : selection
        let countLabel = selection.isEmpty
            ? (hasMoreTracks ? "已加载 \(tracks.count) 首歌曲" : "\(tracks.count) 首歌曲")
            : "已选中 \(tracks.count) 首歌曲"
        return LibraryStatusSummary(countLabel: countLabel,
                                    seconds: tracks.completeNonnegativeTotal(\.duration) ?? 0,
                                    bytes: tracks.isEmpty ? nil : tracks.completeNonnegativeTotal(\.size))
    }

    @ViewBuilder private func trackActions(for selected: Set<RowID>, in ordered: [Row]) -> some View {
        let selectedRows = ordered.filter { selected.contains($0.id) }
        let selectedTracks = selectedRows.map(\.song)
        if let row = selectedRows.first {
            Button("播放") { playSelection(selected, in: ordered) }
            Button("插播") { enqueueRows(selectedRows, next: true) }
            Button("添加到队列") { enqueueRows(selectedRows, next: false) }
            if selectedRows.count == 1, let createStation = stationAction(for: row.song) {
                Button("创建电台", systemImage: "dot.radiowaves.left.and.right", action: createStation)
            }
            Divider()
            Button("显示简介…") { showInfo(for: row, in: ordered) }
            if selectedRows.count == 1 {
                if let library {
                    Button(row.favorite ? "取消喜爱" : "喜爱",
                           systemImage: row.favorite ? "star.fill" : "star") {
                        toggleFavorite(row.song, in: library)
                    }
                    .disabled(!library.canEditFavorites)
                }
                SongPinButton(song: row.song)
                ShareLink(item: row.song.shareText) {
                    Label("分享", systemImage: "square.and.arrow.up")
                }
            }
            SongLibraryLinks(song: row.song, action: showSongInLibrary, playlistTrack: playlistTrack(for: row.id))
        }
        if !selectedTracks.isEmpty {
            if let download = downloadAction(for: selectedTracks) {
                Button("下载", systemImage: "arrow.down", action: download)
            }
            if let menu = playlistDestinationMenu(for: selectedTracks) {
                menu
            } else {
                Button("添加到播放列表") {}.disabled(true)
            }
        }
        if let removeTracks, !selected.isEmpty {
            Divider()
            Button(removesDownloads ? "移除下载" : "从播放列表移除", role: .destructive) {
                removeTracks(selected.compactMap(\.position).sorted(), true)
            }
        }
    }

    private func stationAction(for song: Song) -> (() -> Void)? {
        guard playback.canStartSongStation(song, using: client) else { return nil }
        return { playback.startSongStation(song, using: client) }
    }

    private var canEditSelectedPlaylists: Bool {
        library?.restoredOffline == false && library?.client?.sessionID == client.sessionID
    }

    private func createPlaylistAction(for songs: [Song]) -> (() -> Void)? {
        guard !songs.isEmpty, canEditSelectedPlaylists else { return nil }
        return {
            guard canEditSelectedPlaylists else { return }
            playlistAddition = PlaylistAddition(songs: songs)
        }
    }

    private var playlistDestinationRequest: PlaylistDestinationRequest? {
        guard !songs.isEmpty, canEditSelectedPlaylists, let library else { return nil }
        return PlaylistDestinationRequest(session: client.sessionID, revision: library.playlistRevision,
                                          retry: playlistDestinationRetry)
    }

    private func loadPlaylistDestinations(_ request: PlaylistDestinationRequest?) async {
        guard let request else { return }
        do {
            let playlists = try await client.editablePlaylists()
            try Task.checkCancellation()
            playlistDestinations = (request, .success(playlists))
        } catch {
            guard !Task.isCancelled else { return }
            playlistDestinations = (request, .failure(error))
        }
    }

    private func playlistDestinationMenu(for songs: [Song]) -> PlaylistDestinationMenu? {
        guard let request = playlistDestinationRequest,
              let create = createPlaylistAction(for: songs) else { return nil }
        let playlists = playlistDestinations?.request == request ? playlistDestinations?.result : nil
        return PlaylistDestinationMenu(playlists: playlists, create: create, add: { id in
            Task { await addTracks(songs, to: id) }
        }, retry: { playlistDestinationRetry += 1 }, isAvailable: !addingToPlaylist)
    }

    private func addTracks(_ songs: [Song], to playlistID: String) async {
        guard canEditSelectedPlaylists, !addingToPlaylist else { return }
        addingToPlaylist = true
        defer { addingToPlaylist = false }
        do {
            try await client.addToPlaylist(id: playlistID, songIDs: songs.map(\.id))
            if canEditSelectedPlaylists { library?.playlistRevision += 1 }
        } catch {
            if canEditSelectedPlaylists { issue = error.localizedDescription }
        }
    }

    private func downloadAction(for songs: [Song]) -> (() -> Void)? {
        guard !removesDownloads, let library, !downloadableSongs(songs, library: library).isEmpty else {
            return nil
        }
        return {
            library.startDownloads(downloadableSongs(songs, library: library), using: client)
        }
    }

    private func downloadableSongs(_ songs: [Song], library: Library) -> [Song] {
        guard !library.restoredOffline, library.client?.sessionID == client.sessionID else { return [] }
        _ = library.downloadRevision
        return songs.filter {
            !library.activeDownloadIDs.contains($0.id) && OfflineAudio.file(for: $0, using: client) == nil
        }
    }

    private func playlistList(_ rows: [Row], artistWidth: CGFloat, currentRowID: RowID?) -> some View {
        List(selection: $selection) {
            if let playlistHeader {
                playlistHeader
                    .listRowInsets(EdgeInsets())
                    .listRowSeparator(.hidden)
                    .selectionDisabled()
            }
            if !rows.isEmpty {
                PlaylistTrackColumnHeader(artistWidth: artistWidth)
                    .listRowInsets(EdgeInsets())
                    .listRowSeparator(.hidden)
                    .selectionDisabled()
            }

            ForEach(rows) { row in
                HStack(spacing: 5) {
                    playlistFavorite(row)
                    PlaylistTrackLabel(song: row.song, client: client, artistWidth: artistWidth,
                                       selected: selection.contains(row.id),
                                       playing: row.id == currentRowID && playback.playing && !playback.waiting)
                        .contentShape(Rectangle())
                        .simultaneousGesture(TapGesture(count: 2).onEnded { play(row, in: rows) })
                        .accessibilityAction(named: Text("播放")) { play(row, in: rows) }
                        .draggable(draggedTracks(from: row, in: rows))
                    Menu {
                        trackActions(for: [row.id], in: rows)
                    } label: {
                        Label("更多", systemImage: "ellipsis").labelStyle(.iconOnly)
                    }
                    .menuIndicator(.hidden)
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .frame(width: PlaylistTrackLabel.menuWidth)
                }
                .frame(height: PlaylistTrackLabel.rowHeight)
                .contentShape(Rectangle())
                .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
                .listRowSeparatorTint(.secondary.opacity(0.24))
                .alignmentGuide(.listRowSeparatorLeading) { _ in PlaylistTrackLabel.separatorLeading }
            }

            if !rows.isEmpty {
                PlaylistTrackSummary(songs: songs)
                    .padding(.leading, 34)
                    .listRowInsets(EdgeInsets())
                    .listRowSeparator(.hidden)
                    .selectionDisabled()
            }
            if let playlistFooter {
                playlistFooter
                    .listRowInsets(EdgeInsets())
                    .listRowSeparator(.hidden)
                    .selectionDisabled()
            }
        }
        .listStyle(.plain)
        .focused($playlistListFocused)
        .contextMenu(forSelectionType: RowID.self) { selected in
            trackActions(for: selected, in: rows)
        }
        .onKeyPress(.return) {
            playSelection(selection, in: rows) ? .handled : .ignored
        }
        .focusedValue(\.playSelectedTracks, isEnabled ? startSelectedTracks(in: rows) : nil)
        .focusedValue(\.clearTrackSelection, isEnabled ? clearTrackSelection : nil)
        .onDeleteCommand(perform: playlistRemovalAction)
        .onKeyPress(.delete, phases: .down, action: handlePlaylistDelete)
        .safeAreaPadding(.bottom, PlayerBar.scrollClearance)
    }

    private var clearTrackSelection: (() -> Void)? {
        selection.isEmpty ? nil : { selection.removeAll() }
    }

    private var playlistRemovalAction: (() -> Void)? {
        guard !removesDownloads, !selection.isEmpty, let removeTracks else { return nil }
        return { removeTracks(selection.compactMap(\.position).sorted(), true) }
    }

    private func handlePlaylistDelete(_ press: KeyPress) -> KeyPress.Result {
        guard press.modifiers == .command, !removesDownloads, !selection.isEmpty, let removeTracks else {
            return .ignored
        }
        removeTracks(selection.compactMap(\.position).sorted(), false)
        return .handled
    }

    @ViewBuilder private func playlistFavorite(_ row: Row) -> some View {
        if let library {
            Button {
                toggleFavorite(row.song, in: library)
            } label: {
                Image(systemName: row.favorite ? "star.fill" : "star")
                    .foregroundStyle(row.favorite ? Color.pulse : .secondary)
                    .frame(width: 27, height: 28)
            }
            .buttonStyle(.borderless)
            .disabled(!library.canEditFavorites)
            .opacity(row.favorite ? 1 : 0.55)
            .accessibilityLabel(row.favorite ? "取消喜爱" : "添加到喜爱歌曲")
        }
    }

    private func toggleFavorite(_ song: Song, in library: Library) {
        Task {
            do { try await library.toggleFavorite(song, using: client) }
            catch { issue = error.localizedDescription }
        }
    }

    private func artworkColumn(for artworkRows: [RowID: AlbumArtworkGroup])
        -> some TableColumnContent<Row, Never> {
        TableColumn("插图") { (row: Row) in
            if let group = artworkRows[row.id] {
                HStack(spacing: 6) {
                    if group.showCover, let coverArt = group.coverArt {
                        Artwork(client: client, id: coverArt, size: artworkSize, cornerRadius: 3,
                                showsPlaceholderIcon: false)
                    }
                    Text(row.album).lineLimit(1)
                }
            }
        }
        .width(min: 90, ideal: 140)
        .customizationID(Self.artworkColumnID)
        .defaultVisibility(.hidden)
    }

    private var ratingColumn: some TableColumnContent<Row, KeyPathComparator<Row>> {
        TableColumn("评分", value: \.rating) { row in
            if let library {
                SongRatingStars(rating: row.rating) { saveRating($0, for: row.song, library: library) }
                    .disabled(library.songRatingsSaving.contains(row.song.id))
                    .contextMenu {
                        Button("清除评分") { saveRating(0, for: row.song, library: library) }
                            .disabled(row.rating == 0 || library.songRatingsSaving.contains(row.song.id))
                    }
            }
        }
        .width(min: 90, ideal: 100)
        .customizationID(Column.rating.id)
        .defaultVisibility(showsStarRatingsByDefault ? .visible : .hidden)
    }

    private func saveRating(_ rating: Int, for song: Song, library: Library) {
        Task {
            do { try await library.setRating(rating, for: song, using: client) }
            catch { issue = error.localizedDescription }
        }
    }

    @TableColumnBuilder<Row, KeyPathComparator<Row>>
    private func coreColumns(currentRowID: RowID?, ordered: [Row]) -> some TableColumnContent<Row, KeyPathComparator<Row>> {
        TableColumn("") { row in
            if row.id == currentRowID {
                Image(systemName: "speaker.wave.2.fill")
                    .foregroundStyle(Color(nsColor: .systemBlue))
                    .offset(x: tableHeader == nil ? 0 : -2)
                    .accessibilityLabel("当前曲目")
            }
        }
        .width(tableHeader == nil ? 25 : 10)
        .customizationID("currentTrack")
        .disabledCustomizationBehavior(.all)
        TableColumn("标题", value: \.sortingTitle) { row in
            HStack(spacing: 4) {
                Text(row.title)
                    .lineLimit(1)
                    .draggable(draggedTracks(from: row, in: ordered))
                Spacer(minLength: 0)
                if selection.count == 1 && selection.contains(row.id) {
                    if tableHeader != nil {
                        LibraryToolbarMenu(title: "\(row.title)的更多操作", symbol: "ellipsis", hasGlass: false,
                                           emphasized: true, emphasisColor: .musicRed, size: 22, iconSize: 15) {
                            trackActions(for: [row.id], in: ordered)
                        }
                        .offset(x: 16, y: 1)
                    } else {
                        Menu {
                            trackActions(for: [row.id], in: ordered)
                        } label: {
                            Image(systemName: "ellipsis")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(Color.pulse)
                        }
                        .menuIndicator(.hidden)
                        .menuStyle(.borderlessButton)
                        .fixedSize()
                        .accessibilityLabel("\(row.title)的更多操作")
                    }
                }
            }
        }
            .width(min: 120, ideal: tableHeader == nil ? 200 : 175)
            .customizationID("title")
            .disabledCustomizationBehavior(.visibility)
        TableColumn("☁") { row in
            if let library {
                let _ = library.downloadRevision
                if library.activeDownloadIDs.contains(row.song.id) {
                    ProgressView().controlSize(.mini).accessibilityLabel("正在下载")
                } else if OfflineAudio.file(for: row.song, using: client) != nil {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.secondary)
                        .accessibilityLabel("已下载")
                } else if !library.restoredOffline {
                    Button {
                        library.startDownloads([row.song], using: client)
                    } label: {
                        Image(systemName: "arrow.down")
                            .foregroundStyle(tableHeader != nil && selection.contains(row.id) ? Color.musicRed : .secondary)
                    }
                    .buttonStyle(.plain)
                    .offset(x: tableHeader == nil ? 0 : 6.5, y: tableHeader == nil ? 0 : 1)
                    .accessibilityLabel("下载\(row.song.title)")
                }
            }
        }
        .width(tableHeader == nil ? 27 : 18)
        .customizationID(Column.download.id)
        TableColumn("时长", value: \.duration) { row in
            Text(row.duration < 0 ? "" : clockText(Double(row.duration)))
                .monospacedDigit()
                .frame(maxWidth: .infinity, alignment: .trailing)
                .offset(x: tableHeader == nil ? 0 : 4)
        }
        .width(min: 42, ideal: 59)
        .customizationID(Column.duration.id)
        TableColumn("艺人", value: \.artist).width(min: 65, ideal: 125)
            .customizationID(Column.artist.id)
        TableColumn("专辑", value: \.album).width(min: 75, ideal: 125)
            .customizationID(Column.album.id)
        TableColumn("类型", value: \.genre).width(min: 52, ideal: 80)
            .customizationID(Column.genre.id)
        TableColumn("☆") { row in
            if let library {
                Button {
                    toggleFavorite(row.song, in: library)
                } label: {
                    Image(systemName: row.favorite ? "star.fill" : "star")
                        .foregroundStyle(row.favorite ? Color.pulse : .secondary)
                }
                .buttonStyle(.plain)
                .disabled(!library.canEditFavorites)
                .accessibilityLabel(row.favorite ? "取消喜爱" : "添加到喜爱歌曲")
            }
        }
        .width(tableHeader == nil ? 27 : 18)
        .customizationID(Column.favorite.id)
        TableColumn("播放次数", value: \.playCount) { row in
            Text(row.playCount < 0 ? "" : String(row.playCount))
                .monospacedDigit()
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .width(min: 58, ideal: 91)
        .customizationID(Column.playCount.id)
    }

    @TableColumnBuilder<Row, KeyPathComparator<Row>>
    private var numberingColumns: some TableColumnContent<Row, KeyPathComparator<Row>> {
        TableColumn("音轨编号", value: \.track) { row in
            Text(row.track > 0 ? String(row.track) : "").monospacedDigit()
        }
        .width(min: 58, ideal: 76)
        .customizationID(Column.track.id)
        .defaultVisibility(.hidden)
        TableColumn("光盘编号", value: \.disc) { row in
            Text(row.disc > 0 ? String(row.disc) : "").monospacedDigit()
        }
        .width(min: 58, ideal: 76)
        .customizationID(Column.disc.id)
        .defaultVisibility(.hidden)
    }

    @TableColumnBuilder<Row, KeyPathComparator<Row>>
    private var fileColumns: some TableColumnContent<Row, KeyPathComparator<Row>> {
        TableColumn("年份", value: \.year) { row in
            Text(row.year > 0 ? String(row.year) : "").monospacedDigit()
        }
        .width(min: 50, ideal: 66)
        .customizationID(Column.year.id)
        .defaultVisibility(.hidden)
        TableColumn("比特率", value: \.bitRate) { row in
            Text(row.bitRate > 0 ? "\(row.bitRate) kbps" : "").monospacedDigit()
        }
        .width(min: 65, ideal: 90)
        .customizationID(Column.bitRate.id)
        .defaultVisibility(.hidden)
        TableColumn("采样率", value: \.samplingRate) { row in
            if row.samplingRate > 0 {
                Text("\((Double(row.samplingRate) / 1000).formatted()) kHz").monospacedDigit()
            }
        }
        .width(min: 65, ideal: 90)
        .customizationID(Column.samplingRate.id)
        .defaultVisibility(.hidden)
        TableColumn("位深度", value: \.bitDepth) { row in
            Text(row.bitDepth > 0 ? "\(row.bitDepth.formatted()) 位" : "").monospacedDigit()
        }
        .width(min: 54, ideal: 72)
        .customizationID(Column.bitDepth.id)
        .defaultVisibility(.hidden)
        TableColumn("声道", value: \.channelCount) { row in
            Text(row.channelCount > 0 ? row.channelCount.formatted() : "").monospacedDigit()
        }
        .width(min: 50, ideal: 65)
        .customizationID(Column.channelCount.id)
        .defaultVisibility(.hidden)
        TableColumn("大小", value: \.size) { row in
            Text(row.size > 0 ? row.size.formatted(.byteCount(style: .file)) : "").monospacedDigit()
        }
        .width(min: 60, ideal: 85)
        .customizationID(Column.size.id)
        .defaultVisibility(.hidden)
        TableColumn("种类", value: \.format)
            .width(min: 56, ideal: 75)
            .customizationID(Column.format.id)
            .defaultVisibility(.hidden)
    }

    @TableColumnBuilder<Row, KeyPathComparator<Row>>
    private var metadataColumns: some TableColumnContent<Row, KeyPathComparator<Row>> {
        TableColumn("专辑艺人", value: \.albumArtist)
            .width(min: 65, ideal: 105)
            .customizationID(Column.albumArtist.id)
            .defaultVisibility(.hidden)
        TableColumn("作曲者", value: \.composer)
            .width(min: 65, ideal: 105)
            .customizationID(Column.composer.id)
            .defaultVisibility(.hidden)
        TableColumn("归类", value: \.grouping)
            .width(min: 65, ideal: 105)
            .customizationID(Column.grouping.id)
            .defaultVisibility(.hidden)
    }

    @TableColumnBuilder<Row, KeyPathComparator<Row>>
    private var statisticsColumns: some TableColumnContent<Row, KeyPathComparator<Row>> {
        TableColumn("每分钟拍数", value: \.bpm) { row in
            Text(row.bpm > 0 ? row.bpm.formatted() : "").monospacedDigit()
        }
        .width(min: 68, ideal: 84)
        .customizationID(Column.bpm.id)
        .defaultVisibility(.hidden)
        TableColumn("注释", value: \.comment) { row in
            Text(row.comment).lineLimit(1)
        }
        .width(min: 80, ideal: 140)
        .customizationID(Column.comment.id)
        .defaultVisibility(.hidden)
        TableColumn("添加日期", value: \.sortingAddedAt) { row in
            timestamp(row.addedAt)
        }
        .width(min: 95, ideal: 146)
        .customizationID(Column.addedAt.id)
        .defaultVisibility(.hidden)
        TableColumn("上次播放时间", value: \.sortingLastPlayedAt) { row in
            timestamp(row.lastPlayedAt)
        }
        .width(min: 95, ideal: 146)
        .customizationID(Column.lastPlayedAt.id)
        .defaultVisibility(.hidden)
    }

    private func timestamp(_ date: Date?) -> some View {
        Text(date?.formatted(date: .numeric, time: .shortened) ?? "")
            .monospacedDigit()
    }

    private struct AlbumArtworkGroup {
        let coverArt: String?
        let showCover: Bool
    }

    private func albumArtworkRows(in rows: [Row]) -> [RowID: AlbumArtworkGroup] {
        var groups: [RowID: AlbumArtworkGroup] = [:]
        var start = 0
        while start < rows.count {
            let first = rows[start]
            var end = start + 1
            while end < rows.count, !first.album.isEmpty, sameAlbum(first, rows[end]) {
                end += 1
            }
            if !first.album.isEmpty || alwaysShowsArtwork {
                groups[first.id] = AlbumArtworkGroup(
                    coverArt: rows[start..<end].compactMap { $0.song.coverArt }.first,
                    showCover: alwaysShowsArtwork || end - start > 1
                )
            }
            start = end
        }
        return groups
    }

    private func sameAlbum(_ first: Row, _ second: Row) -> Bool {
        if let firstID = first.song.albumId, let secondID = second.song.albumId {
            return firstID == secondID
        }
        return first.album == second.album && first.artist == second.artist
    }

    private var sortFields: [(column: Column, comparator: KeyPathComparator<Row>)] {
        [
            (.title, KeyPathComparator(\.sortingTitle)),
            (.artist, KeyPathComparator(\.artist)),
            (.album, KeyPathComparator(\.album)),
            (.genre, KeyPathComparator(\.genre)),
            (.year, KeyPathComparator(\.year)),
            (.duration, KeyPathComparator(\.duration)),
            (.track, KeyPathComparator(\.track)),
            (.disc, KeyPathComparator(\.disc)),
            (.albumArtist, KeyPathComparator(\.albumArtist)),
            (.composer, KeyPathComparator(\.composer)),
            (.grouping, KeyPathComparator(\.grouping)),
            (.rating, KeyPathComparator(\.rating)),
            (.playCount, KeyPathComparator(\.playCount)),
            (.addedAt, KeyPathComparator(\.sortingAddedAt)),
            (.lastPlayedAt, KeyPathComparator(\.sortingLastPlayedAt)),
            (.bpm, KeyPathComparator(\.bpm)),
            (.comment, KeyPathComparator(\.comment)),
            (.bitRate, KeyPathComparator(\.bitRate)),
            (.samplingRate, KeyPathComparator(\.samplingRate)),
            (.bitDepth, KeyPathComparator(\.bitDepth)),
            (.channelCount, KeyPathComparator(\.channelCount)),
            (.size, KeyPathComparator(\.size)),
            (.format, KeyPathComparator(\.format)),
        ]
    }

    private var sort: [KeyPathComparator<Row>] {
        get {
            guard optionsPresented != nil else { return transientSort }
            let stored = removesDownloads ? downloadedSort : savedSort
            return stored.split(separator: ",").compactMap { token in
                let reversed = token.hasPrefix("-")
                let id = reversed ? token.dropFirst() : token
                guard var comparator = sortFields.first(where: { $0.column.id == id })?.comparator else {
                    return nil
                }
                comparator.order = reversed ? .reverse : .forward
                return comparator
            }
        }
        nonmutating set {
            guard optionsPresented != nil else {
                transientSort = newValue
                return
            }
            let stored = newValue.compactMap { comparator -> String? in
                guard let column = sortFields.first(where: { $0.comparator.keyPath == comparator.keyPath })?.column else {
                    return nil
                }
                return (comparator.order == .reverse ? "-" : "") + column.id
            }.joined(separator: ",")
            if removesDownloads {
                downloadedSort = stored
            } else {
                savedSort = stored
            }
        }
    }

    private var sortField: Binding<String> {
        Binding(
            get: { sortFields.first { $0.comparator.keyPath == sort.first?.keyPath }?.column.rawValue ?? "" },
            set: { field in
                if var comparator = sortFields.first(where: { $0.column.rawValue == field })?.comparator {
                    comparator.order = sort.first?.order ?? .forward
                    sort = [comparator]
                } else {
                    sort = []
                }
            }
        )
    }

    private var sortMenuActions: LibrarySortMenuActions {
        LibrarySortMenuActions(fields: sortFields.map(\.column.rawValue), primary: sortField,
                               ascending: Binding(
                                   get: { sort.first?.order != .reverse },
                                   set: { ascending in
                                       guard !sort.isEmpty else { return }
                                       sort[0].order = ascending ? .forward : .reverse
                                   }
                               ), offersDefaultOrder: true)
    }

    private var viewOptions: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                Picker("排序方式", selection: sortField) {
                    Text("默认顺序").tag("")
                    ForEach(sortFields.map(\.column)) { column in
                        Text(column.rawValue).tag(column.rawValue)
                    }
                }
                .frame(width: 192)
                .frame(maxWidth: .infinity)

                VStack(alignment: .leading, spacing: 5) {
                    Toggle("显示插图", isOn: Binding(
                        get: { showsArtwork },
                        set: { columns[visibility: Self.artworkColumnID] = $0 ? .visible : .hidden }
                    ))
                    Toggle("始终显示", isOn: $alwaysShowsArtwork)
                        .disabled(!showsArtwork)
                }
                .toggleStyle(.checkbox)
                .padding(.leading, 32)

                VStack(alignment: .leading, spacing: 4) {
                    Text("插图大小：")
                    Slider(value: $artworkSizeStep, in: 0...2, step: 1) {
                        Text("插图大小")
                    }
                    .labelsHidden()
                    .accessibilityValue(artworkSizeStep == 2 ? "大" : artworkSizeStep == 1 ? "中" : "小")
                }
                .disabled(!showsArtwork)
                Divider()
            }
            .padding([.top, .horizontal], 14)
            .padding(.bottom, 8)

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("音乐").fontWeight(.semibold)
                        columnOptions([.artist, .disc, .track, .download, .album, .genre,
                                       .albumArtist, .bpm, .year, .composer, .duration])
                    }
                    DisclosureGroup("个人", isExpanded: $personalOptionsExpanded) {
                        columnOptions([.grouping, .favorite, .comment, .rating])
                    }
                    DisclosureGroup("统计数据", isExpanded: $statisticsOptionsExpanded) {
                        columnOptions([.playCount, .addedAt, .lastPlayedAt])
                    }
                    DisclosureGroup("文件", isExpanded: $fileOptionsExpanded) {
                        columnOptions(Column.allCases.filter(\.isFileInformation))
                    }
                    Button("恢复默认") {
                        columns = TableColumnCustomization()
                        if tableHeader != nil { songColumnWidths = Data() }
                        alwaysShowsArtwork = false
                        artworkSizeStep = 0
                    }
                    .controlSize(.small)
                }
                .padding(.horizontal, 19)
                .padding(.bottom, 16)
            }
        }
        .font(MusicTypography.body)
        .tint(.pulse)
        .frame(width: 286, height: 622)
    }

    private func columnOptions(_ options: [Column]) -> some View {
        LazyVGrid(columns: [GridItem(.flexible(), alignment: .leading),
                           GridItem(.flexible(), alignment: .leading)], spacing: 2) {
            ForEach(options) { column in
                Toggle(column.rawValue, isOn: Binding(
                    get: {
                        let visibility = columns[visibility: column.id]
                        let defaultVisible = column == .rating ? showsStarRatingsByDefault : column.visibleByDefault
                        return visibility == .automatic ? defaultVisible : visibility == .visible
                    },
                    set: { columns[visibility: column.id] = $0 ? .visible : .hidden }
                ))
                .toggleStyle(.checkbox)
            }
        }
    }

    private func requestPageAdvance(after last: RowID?) -> KeyPress.Result {
        guard canAdvanceToNextPage, let last, selection == [last] else { return .ignored }
        if pendingPageAdvance == nil {
            pendingPageAdvance = PageAdvance(anchor: last)
            loadMore?()
        }
        return .handled
    }

    private func nextPageRow(in ordered: [Row]) -> Int? {
        guard let anchor = pendingPageAdvance?.anchor else { return nil }
        guard selection == [anchor], let index = ordered.firstIndex(where: { $0.id == anchor }),
              ordered.indices.contains(index + 1) else { return nil }
        return index + 1
    }

    private func play(_ row: Row, in ordered: [Row]) {
        guard let index = ordered.firstIndex(where: { $0.id == row.id }) else { return }
        playRows(ordered, startingAt: index)
    }

    private func showInfo(for row: Row, in ordered: [Row]) {
        guard let index = ordered.firstIndex(where: { $0.id == row.id }) else { return }
        infoSongs = SongInfoSequence(songs: ordered.map(\.song), index: index)
    }

    private func draggedTracks(from row: Row, in ordered: [Row]) -> QueueDrop {
        let rows = selection.count > 1 && selection.contains(row.id)
            ? ordered.filter { selection.contains($0.id) } : [row]
        let origins = rows.compactMap { playlistTrack(for: $0.id) }
        if origins.isEmpty, rows.count == 1 { return .song(row.song, using: client) }
        return .songs(rows.map(\.song), using: client, playlistTracks: origins.count == rows.count ? origins : nil)
    }

    private func startSelectedTracks(in ordered: [Row]) -> (() -> Void)? {
        guard ordered.contains(where: { selection.contains($0.id) }) else { return nil }
        if let playing = playingRow(in: ordered), selection.contains(playing) { return nil }
        return { _ = playSelection(selection, in: ordered) }
    }

    @discardableResult
    private func playSelection(_ selected: Set<RowID>, in ordered: [Row]) -> Bool {
        let rows = ordered.filter { selected.contains($0.id) }
        guard let first = rows.first else { return false }
        if rows.count == 1 {
            play(first, in: ordered)
        } else {
            playRows(rows, startingAt: 0)
        }
        return true
    }

    private func playRows(_ rows: [Row], startingAt index: Int) {
        let origins = rows.compactMap { playlistTrack(for: $0.id) }
        let entries = playback.play(rows.map(\.song), at: index, using: client, playlistTracks: origins)
        playbackRows = Dictionary(uniqueKeysWithValues: zip(entries, rows.map(\.id)))
    }

    private func enqueueRows(_ rows: [Row], next: Bool) {
        let origins = rows.compactMap { playlistTrack(for: $0.id) }
        playback.enqueue(rows.map(\.song), next: next, using: client, playlistTracks: origins)
    }

    private func playlistTrack(for rowID: RowID) -> QueueEntry.PlaylistTrack? {
        guard let index = rowID.position, playlistTracks.indices.contains(index) else { return nil }
        return playlistTracks[index]
    }

    private func revealedRow(for reveal: SongRevealRequest, in rows: [Row]) -> Row? {
        if let origin = reveal.playlistTrack, origin.playlistID == playlistID {
            return rows.first { $0.song.id == reveal.song.id && playlistTrack(for: $0.id) == origin }
        }
        return rows.first { $0.song.id == reveal.song.id }
    }

    private func playingRow(in ordered: [Row]) -> RowID? {
        guard let songID = playback.currentLibrarySongID(using: client) else { return nil }
        if playback.queueEntries.indices.contains(playback.index) {
            let entry = playback.queueEntries[playback.index]
            if let origin = entry.playlistTrack, origin.playlistID == playlistID {
                return ordered.first { $0.song.id == songID && playlistTrack(for: $0.id) == origin }?.id
            }
            if let rowID = playbackRows[entry.id], ordered.contains(where: { $0.id == rowID && $0.song.id == songID }) {
                return rowID
            }
        }
        return ordered.first { $0.song.id == songID }?.id
    }
}


private struct TrackOptionsPanel<Content: View>: NSViewRepresentable {
    @Binding var isPresented: Bool
    let content: Content

    func makeCoordinator() -> Coordinator { Coordinator(isPresented: $isPresented) }

    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ view: NSView, context: Context) {
        let coordinator = context.coordinator
        coordinator.isPresented = $isPresented
        if isPresented {
            coordinator.show(content, beside: view.window)
        } else {
            coordinator.hide()
        }
    }

    static func dismantleNSView(_ view: NSView, coordinator: Coordinator) {
        coordinator.hide()
    }

    @MainActor
    final class Coordinator: NSObject, NSWindowDelegate {
        var isPresented: Binding<Bool>
        private var panel: NSPanel?
        private var hosting: NSHostingController<Content>?

        init(isPresented: Binding<Bool>) {
            self.isPresented = isPresented
        }

        func show(_ content: Content, beside parent: NSWindow?) {
            if let hosting {
                hosting.rootView = content
                return
            }
            let hosting = NSHostingController(rootView: content)
            let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 286, height: 622),
                                styleMask: [.titled, .closable, .utilityWindow, .nonactivatingPanel],
                                backing: .buffered, defer: false)
            panel.title = "显示选项"
            panel.contentViewController = hosting
            panel.isReleasedWhenClosed = false
            panel.hidesOnDeactivate = true
            panel.becomesKeyOnlyIfNeeded = true
            panel.delegate = self
            if let parent, let screen = parent.screen {
                let bounds = screen.visibleFrame
                panel.setFrameTopLeftPoint(NSPoint(
                    x: min(parent.frame.maxX - panel.frame.width - 40, bounds.maxX - panel.frame.width),
                    y: min(parent.frame.maxY - 24, bounds.maxY)
                ))
            } else {
                panel.center()
            }
            self.hosting = hosting
            self.panel = panel
            panel.orderFront(nil)
        }

        func hide() {
            panel?.delegate = nil
            panel?.close()
            panel = nil
            hosting = nil
        }

        func windowWillClose(_ notification: Notification) {
            panel = nil
            hosting = nil
            isPresented.wrappedValue = false
        }
    }
}
