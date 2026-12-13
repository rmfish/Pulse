import SwiftUI

struct LibraryAlbumsPage: View {
    enum Mode: String {
        case catalog = "专辑"
        case recentlyAdded = "最近添加"
        case recentlyPlayed = "最近播放"
    }

    @Environment(Library.self) private var library
    let client: Navidrome
    let playback: Playback
    let openAlbum: (Album) -> Void
    let showAlbumInLibrary: (Album) -> Void
    let mode: Mode
    let back: (() -> Void)?
    private var isChronological: Bool { mode != .catalog }
    private var usesLibraryGrid: Bool { mode != .recentlyPlayed }
    var paginationEnabled = true

    let isPinned: (Album) -> Bool
    let togglePin: (Album) -> Void

    init(client: Navidrome, playback: Playback, openAlbum: @escaping (Album) -> Void,
         showAlbumInLibrary: @escaping (Album) -> Void, mode: Mode = .catalog,
         paginationEnabled: Bool = true, back: (() -> Void)? = nil,
         isPinned: @escaping (Album) -> Bool, togglePin: @escaping (Album) -> Void) {
        self.client = client
        self.playback = playback
        self.openAlbum = openAlbum
        self.showAlbumInLibrary = showAlbumInLibrary
        self.mode = mode
        self.back = back
        self.paginationEnabled = paginationEnabled
        self.isPinned = isPinned
        self.togglePin = togglePin
    }

    private enum SortField: String, CaseIterable {
        case title = "标题"
        case artist = "艺人"
        case genre = "类型"
        case year = "年份"
        case rating = "专辑评分"

        func compare(_ lhs: Album, _ rhs: Album) -> ComparisonResult {
            switch self {
            case .title:
                lhs.sortingTitle.localizedStandardCompare(rhs.sortingTitle)
            case .artist:
                (lhs.artist ?? "").localizedStandardCompare(rhs.artist ?? "")
            case .genre:
                (lhs.genre ?? "").localizedStandardCompare(rhs.genre ?? "")
            case .year:
                (lhs.year ?? 0).compare(to: rhs.year ?? 0)
            case .rating:
                (lhs.userRating ?? 0).compare(to: rhs.userRating ?? 0)
            }
        }
    }

    @AppStorage("albumSortPrimary") private var primary = SortField.artist
    @AppStorage("albumSortSecondary") private var secondary = SortField.title
    @AppStorage("albumSortAscending") private var ascending = true
    @State private var albums: [Album] = []
    @State private var offset = 0
    @State private var loadedHistoryRevision = 0
    @State private var filter = ""
    @State private var loading = true
    @State private var loadIssue: String?
    @State private var actionIssue: String?
    @State private var attempt = 0
    @State private var completedAttempt: Int?
    @State private var hasMore = true
    @State private var favoritesOnly = false
    @State private var albumAction: AlbumActionRequest?
    @State private var editablePlaylists: Result<[MusicPlaylist], Error>?
    @State private var playlistRetry = 0
    @State private var newPlaylistSongs: [Song] = []
    @State private var creatingPlaylist = false
    @State private var infoAlbum: Album?
    @State private var downloadedAlbums: [Album] = []
    @State private var visibleCount = 40
    @AppStorage("showsTrackStatusBar") private var showsStatusBar = false

    private static let visibleBatchSize = 40

    private struct AlbumActionRequest: Identifiable {
        enum Mode { case play, shuffle, playNext, createPlaylist, addToPlaylist(String) }

        let id = UUID()
        let album: Album
        let mode: Mode
        let playbackItemID: UUID
    }

    private var matchingAlbums: [Album] {
        let query = filter.trimmingCharacters(in: .whitespacesAndNewlines)
        let source = library.downloadedMusicOnly ? downloadedAlbums : albums
        let matching = source.filter {
            (!favoritesOnly || albumIsFavorite($0)) &&
                (query.isEmpty || $0.name.localizedStandardContains(query) ||
                    ($0.artist?.localizedStandardContains(query) ?? false))
        }
        if isChronological {
            guard library.downloadedMusicOnly else { return matching }
            return OfflineAudio.chronologicalAlbums(matching,
                by: { mode == .recentlyPlayed ? $0.lastPlayedAt : $0.addedAt },
                includesUndated: mode != .recentlyPlayed)
        }
        return matching.sorted { lhs, rhs in
            let first = primary.compare(lhs, rhs)
            let second = first == .orderedSame ? secondary.compare(lhs, rhs) : first
            if second == .orderedSame { return lhs.id < rhs.id }
            return second == (ascending ? .orderedAscending : .orderedDescending)
        }
    }

    var body: some View {
        let matching = matchingAlbums
        let usesLocalWindow = !isChronological || library.downloadedMusicOnly
        let visible = matching.prefix(usesLocalWindow ? visibleCount : matching.count)
        let awaitingMatches = !usesLocalWindow && paginationEnabled && matching.isEmpty && hasMore
        ScrollView {
            VStack(spacing: 16) {
                LazyVGrid(columns: columns,
                          alignment: .leading, spacing: 21) {
                    ForEach(visible, content: albumCell)
                }
                .padding(.horizontal, 34)
                .padding(.top, usesLibraryGrid ? 30 : 28)

                if let loadIssue, !library.downloadedMusicOnly {
                    Button("重试加载", systemImage: "arrow.clockwise") { attempt += 1 }
                        .buttonStyle(.glass)
                        .help(loadIssue)
                        .accessibilityHint(loadIssue)
                        .frame(minHeight: 36)
                } else if !library.downloadedMusicOnly && (loading || awaitingMatches) {
                    ProgressView()
                        .controlSize(.small)
                        .accessibilityLabel("正在加载专辑")
                        .frame(minHeight: 36)
                } else if matching.isEmpty {
                    ContentUnavailableView(emptyTitle, systemImage: favoritesOnly ? "star" : "square.stack")
                }
            }
            .padding(.bottom, PlayerBar.scrollClearance)
        }
        .modifier(ScrollPageTrigger(
            page: usesLocalWindow ? visibleCount : offset,
            enabled: paginationEnabled && (usesLocalWindow
                ? visibleCount < matching.count
                : canLoadNextChronologicalPage)
        ) {
            if usesLocalWindow {
                visibleCount += Self.visibleBatchSize
            } else {
                requestNextChronologicalPage()
            }
        })
        .libraryScrollToolbar { toolbar(matching) }
        .onChange(of: awaitingMatches && !loading && loadIssue == nil) { _, needsPage in
            if needsPage { requestNextChronologicalPage() }
        }
        .focusedSceneValue(\.trackStatusBarAvailable, mode == .catalog && paginationEnabled)
        .focusedSceneValue(\.librarySortMenu, mode == .catalog && paginationEnabled ? sortMenuActions : nil)
        .onChange(of: [filter, primary.rawValue, secondary.rawValue, String(ascending),
                       String(favoritesOnly), String(library.downloadedMusicOnly)]) {
            visibleCount = Self.visibleBatchSize
        }
        .task(id: catalogRequest) {
            guard !Task.isCancelled else { return }
            guard catalogRequest != nil, library.client?.sessionID == client.sessionID else {
                loading = false
                return
            }
            if mode == .recentlyPlayed, loadedHistoryRevision != playback.serverHistoryRevision {
                await refreshRecentlyPlayed(revision: playback.serverHistoryRevision, attempt: attempt)
            } else {
                await loadCatalog(attempt: attempt)
            }
        }
        .task(id: library.downloadedMusicOnly
              ? [library.downloadRevision, mode == .recentlyPlayed ? playback.downloadHistoryRevision : 0]
              : nil) {
            if library.downloadedMusicOnly {
                downloadedAlbums = OfflineAudio.albums(from: OfflineAudio.downloadedSongs(using: client))
            }
        }
        .task(id: [library.playlistRevision, playlistRetry]) {
            editablePlaylists = nil
            do {
                let playlists = try await client.editablePlaylists()
                try Task.checkCancellation()
                editablePlaylists = .success(playlists)
            } catch {
                if !Task.isCancelled { editablePlaylists = .failure(error) }
            }
        }
        .task(id: paginationEnabled ? albumAction?.id : nil) {
            guard paginationEnabled, let albumAction else { return }
            await runAlbumAction(albumAction)
        }
        .sheet(isPresented: $creatingPlaylist, onDismiss: { newPlaylistSongs = [] }) {
            PlaylistCreationSheet(client: client, songs: newPlaylistSongs)
        }
        .sheet(item: $infoAlbum) { album in
            AlbumInfoView(album: album, client: client)
        }
        .alert("无法完成专辑操作", isPresented: Binding(
            get: { actionIssue != nil },
            set: { if !$0 { actionIssue = nil } }
        )) {
            Button("好", role: .cancel) {}
        } message: {
            Text(actionIssue ?? "")
        }
    }

    private var catalogRequest: [Int]? {
        guard paginationEnabled, !library.downloadedMusicOnly else { return nil }
        return [attempt, mode == .recentlyPlayed ? playback.serverHistoryRevision : 0]
    }

    private var columns: [GridItem] {
        if !usesLibraryGrid {
            return [GridItem(.adaptive(minimum: 158, maximum: 190), spacing: 18)]
        }
        return Array(repeating: GridItem(.flexible(minimum: 0), spacing: 20), count: 4)
    }

    private var canLoadNextChronologicalPage: Bool {
        paginationEnabled && !library.downloadedMusicOnly && hasMore && completedAttempt == attempt &&
            !loading && loadIssue == nil && (mode != .recentlyPlayed || loadedHistoryRevision == playback.serverHistoryRevision)
    }

    private func requestNextChronologicalPage() {
        guard canLoadNextChronologicalPage else { return }
        loading = true
        attempt += 1
    }

    private var emptyTitle: String {
        if favoritesOnly {
            return filter.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? "暂无喜爱的专辑" : "未找到匹配的喜爱专辑"
        }
        if library.downloadedMusicOnly { return "暂无匹配的已下载专辑" }
        if !filter.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "未找到专辑" }
        return mode == .recentlyPlayed ? "暂无播放记录" : "还没有专辑"
    }

    private var sortMenuActions: LibrarySortMenuActions {
        LibrarySortMenuActions(fields: SortField.allCases.map(\.rawValue),
                               primary: Binding(
                                   get: { primary.rawValue },
                                   set: {
                                       guard let field = SortField(rawValue: $0), field != primary else { return }
                                       if field == secondary { secondary = primary }
                                       primary = field
                                   }
                               ), secondary: Binding(
                                   get: { secondary.rawValue },
                                   set: {
                                       guard let field = SortField(rawValue: $0), field != primary else { return }
                                       secondary = field
                                   }
                               ), ascending: $ascending)
    }

    private func statusSummary(_ matching: [Album]) -> LibraryStatusSummary {
        let incomplete = !library.downloadedMusicOnly && (loading || hasMore)
        let count = matching.count
        let label = incomplete ? "已加载 \(count) 个项目" : count == 0 ? "没有项目" : "\(count) 个项目"
        return LibraryStatusSummary(countLabel: label,
                                    seconds: matching.completeNonnegativeTotal(\.summaryDuration) ?? 0,
                                    bytes: Album.summarySize(of: matching))
    }

    private func toolbar(_ matching: [Album]) -> some View {
        LibraryTopBar(leadingInset: back == nil ? 20 : LibraryBackButton.leadingInset) {
            if let back { LibraryBackButton(action: back) }
            VStack(alignment: .leading, spacing: 0) {
                Text(mode.rawValue).font(MusicTypography.itemTitle).foregroundStyle(.secondary)
                if mode == .catalog && showsStatusBar {
                    statusSummary(matching)
                }
            }
        } trailing: {
            if isChronological {
                LibraryToolbarMenu(title: "筛选\(mode.rawValue)", symbol: "line.3.horizontal.decrease",
                                   emphasized: favoritesOnly) {
                    Picker("筛选专辑", selection: $favoritesOnly) {
                        Text("所有专辑").tag(false)
                        Text("仅喜爱").tag(true)
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                }
                .accessibilityValue(favoritesOnly ? "仅喜爱" : "所有专辑")
                LibraryFindField(prompt: "在\(mode.rawValue)中查找", text: $filter)
            } else {
                let sort = sortMenuActions
                LibraryToolbarMenu(title: "排序专辑", symbol: "line.3.horizontal.decrease") {
                    Picker("排序依据", selection: sort.primary) {
                        ForEach(sort.fields, id: \.self) { Text($0).tag($0) }
                    }
                    if let secondary = sort.secondary {
                        Picker("次要排序依据", selection: secondary) {
                            ForEach(sort.fields, id: \.self) {
                                Text($0).tag($0).disabled($0 == sort.primary.wrappedValue)
                            }
                        }
                    }
                    Divider()
                    Picker("排序方向", selection: sort.ascending) {
                        Text("升序").tag(true)
                        Text("降序").tag(false)
                    }
                    .pickerStyle(.inline)
                }
                LibraryFindField(prompt: "在专辑中查找", text: $filter)
            }
        }
    }

    private func albumCell(_ album: Album) -> some View {
        let favorite = albumIsFavorite(album)
        return VStack(alignment: .leading, spacing: 2) {
            Button { openAlbum(album) } label: {
                VStack(alignment: .leading, spacing: 4) {
                    Artwork(client: client, id: album.coverArt, cornerRadius: usesLibraryGrid ? 8 : nil)
                        .draggable(QueueDrop.album(album, using: client))
                    Text(album.name).font(MusicTypography.itemTitle).lineLimit(1)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(album.name)
            .accessibilityHint("拖移到播放器以加入待播清单")
            Text(album.artist ?? "未知艺人").font(MusicTypography.metadata)
                .foregroundStyle(.secondary).lineLimit(1)
        }
        .contextMenu {
            Button("播放", systemImage: "play.fill") { requestAction(album, mode: .play) }
                .disabled(albumAction != nil)
            Button("随机播放", systemImage: "shuffle") { requestAction(album, mode: .shuffle) }
                .disabled(albumAction != nil)
            Divider()
            let pinned = isPinned(album)
            Button(pinned ? "取消置顶专辑" : "置顶专辑", systemImage: pinned ? "pin.slash" : "pin") {
                togglePin(album)
            }
            PlaylistDestinationMenu(playlists: editablePlaylists,
                                    create: { requestAction(album, mode: .createPlaylist) },
                                    add: { requestAction(album, mode: .addToPlaylist($0)) },
                                    retry: { playlistRetry += 1 })
                .disabled(albumAction != nil)
            Divider()
            Button("插播", systemImage: "text.line.first.and.arrowtriangle.forward") {
                requestAction(album, mode: .playNext)
            }
            .disabled(albumAction != nil)
            Divider()
            Button("显示简介") { infoAlbum = album }
            if isChronological {
                Button("在资料库中显示专辑") { showAlbumInLibrary(album) }
            }
            Divider()
            Button(favorite ? "取消喜爱" : "喜爱", systemImage: favorite ? "star.fill" : "star") {
                toggleFavorite(album)
            }
            .disabled(library.albumFavoritesSaving.contains(album.id))
        }
    }

    private func albumIsFavorite(_ album: Album) -> Bool {
        let metadata = library.downloadedMusicOnly ? albums.first { $0.id == album.id } ?? album : album
        return library.isAlbumFavorite(metadata)
    }

    private func requestAction(_ album: Album, mode: AlbumActionRequest.Mode) {
        guard albumAction == nil else { return }
        albumAction = AlbumActionRequest(album: album, mode: mode, playbackItemID: playback.itemID)
    }

    private func runAlbumAction(_ request: AlbumActionRequest) async {
        defer { albumAction = nil }
        do {
            let downloadsOnly = library.downloadedMusicOnly
            let tracks: [Song]
            if downloadsOnly, let local = request.album.song { tracks = local }
            else { tracks = try await client.album(id: request.album.id).song ?? [] }
            let indices: [Int]
            switch request.mode {
            case .play, .shuffle, .playNext: indices = library.scopedSongIndices(tracks, using: client)
            case .createPlaylist, .addToPlaylist: indices = Array(tracks.indices)
            }
            let songs = indices.map { tracks[$0] }
            let albumOrigins = QueueEntry.AlbumTrack.origins(albumID: request.album.id, songs: tracks)
            let origins = downloadsOnly ? nil : indices.map { albumOrigins[$0] }
            try Task.checkCancellation()
            guard library.client?.sessionID == client.sessionID, downloadsOnly == library.downloadedMusicOnly else { return }
            guard !songs.isEmpty else {
                actionIssue = "这张专辑暂无曲目。"
                return
            }
            switch request.mode {
            case .play:
                guard playback.itemID == request.playbackItemID else { return }
                playback.play(songs, using: client, albumTracks: origins)
            case .shuffle:
                guard playback.itemID == request.playbackItemID else { return }
                playback.playShuffled(songs, using: client, albumTracks: origins)
            case .playNext:
                guard playback.itemID == request.playbackItemID else { return }
                playback.enqueue(songs, next: true, using: client, albumTracks: origins)
            case .createPlaylist:
                newPlaylistSongs = songs
                creatingPlaylist = true
            case .addToPlaylist(let id):
                guard library.client?.sessionID == client.sessionID else { return }
                try await client.addToPlaylist(id: id, songIDs: songs.map(\.id))
                if library.client?.sessionID == client.sessionID { library.playlistRevision += 1 }
            }
        } catch {
            if !Task.isCancelled { actionIssue = error.localizedDescription }
        }
    }

    private func refreshRecentlyPlayed(revision: Int, attempt: Int) async {
        loading = true
        loadIssue = nil
        defer { if !Task.isCancelled { loading = false } }
        let pageSize = Self.visibleBatchSize
        let targetCount = max(albums.count, pageSize)
        let pageLimit = (targetCount + pageSize - 1) / pageSize + 3
        var refreshed: [Album] = []
        var seen = Set<String>()
        var nextOffset = 0
        var more = true
        do {
            for _ in 0..<pageLimit {
                let batch = try await client.recentAlbums(offset: nextOffset, count: pageSize)
                try Task.checkCancellation()
                refreshed.append(contentsOf: batch.filter { seen.insert($0.id).inserted })
                nextOffset += batch.count
                more = batch.count == pageSize
                if !more || refreshed.count >= targetCount { break }
            }
            guard !library.downloadedMusicOnly, library.client?.sessionID == client.sessionID,
                  revision == playback.serverHistoryRevision else { return }
            guard !more || refreshed.count >= targetCount else {
                loadIssue = "暂时无法完整刷新最近播放。可重试。"
                return
            }
            albums = refreshed
            offset = nextOffset
            hasMore = more
            loadedHistoryRevision = revision
            completedAttempt = attempt
        } catch {
            if !Task.isCancelled { loadIssue = error.localizedDescription }
        }
    }

    private func loadCatalog(attempt: Int) async {
        guard completedAttempt != attempt else {
            loading = false
            return
        }
        loading = true
        loadIssue = nil
        defer {
            if !Task.isCancelled {
                loading = false
                completedAttempt = attempt
            }
        }
        guard hasMore else { return }
        var known = Set(albums.map(\.id))
        var consecutiveDuplicatePages = 0
        do {
            while true {
                let count = isChronological || offset == 0 ? Self.visibleBatchSize : 250
                let batch: [Album]
                switch mode {
                case .recentlyAdded:
                    batch = try await client.albums(offset: offset)
                case .recentlyPlayed:
                    batch = try await client.recentAlbums(offset: offset, count: count)
                case .catalog:
                    batch = try await client.catalogAlbums(offset: offset, count: count)
                }
                try Task.checkCancellation()
                guard !library.downloadedMusicOnly, library.client?.sessionID == client.sessionID else { return }
                let additions = batch.filter { known.insert($0.id).inserted }
                albums.append(contentsOf: additions)
                offset += batch.count
                hasMore = batch.count == count
                if !hasMore { break }
                if additions.isEmpty {
                    consecutiveDuplicatePages += 1
                    if consecutiveDuplicatePages == 3 {
                        loadIssue = "连续几页没有新专辑。可重试以继续加载。"
                        break
                    }
                } else {
                    consecutiveDuplicatePages = 0
                    if isChronological { break }
                }
            }
        } catch {
            if !Task.isCancelled { loadIssue = error.localizedDescription }
        }
    }

    private func toggleFavorite(_ album: Album) {
        Task {
            do {
                try await library.toggleAlbumFavorite(album, using: client)
            } catch {
                actionIssue = error.localizedDescription
            }
        }
    }
}

private extension Int {
    func compare(to other: Int) -> ComparisonResult {
        if self < other { return .orderedAscending }
        if self > other { return .orderedDescending }
        return .orderedSame
    }
}
