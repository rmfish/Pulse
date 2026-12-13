import SwiftUI

struct LibraryResource<Value: Collection & Sendable, Content: View>: View {
    let empty: String?
    let icon: String
    let load: @Sendable () async throws -> Value
    var reloadRevision = 0
    var resourceName = "资料库"
    var cachedValue: Value?
    @ViewBuilder let content: (Value) -> Content

    @LocalState private var result: Result<Value, Error>?
    @LocalState private var attempt = 0
    @LocalState private var refreshIssue: String?

    private var visibleResult: Result<Value, Error>? {
        result ?? cachedValue.map(Result.success)
    }

    var body: some View {
        Group {
            switch visibleResult {
            case .none:
                ProgressView().controlSize(.small)
            case .success(let items):
                if items.isEmpty, let empty {
                    ContentUnavailableView(empty, systemImage: icon)
                } else {
                    content(items)
                }
            case .failure(let error):
                ContentUnavailableView {
                    Label("无法加载\(resourceName)", systemImage: "exclamationmark.circle")
                } description: {
                    Text(error.localizedDescription)
                } actions: {
                    Button("重试") { attempt += 1 }
                }
            }
        }
        .task(id: [attempt, reloadRevision]) {
            if case .failure = result { result = nil }
            refreshIssue = nil
            do {
                let items = try await load()
                try Task.checkCancellation()
                result = .success(items)
            } catch {
                guard !Task.isCancelled else { return }
                if case .success = visibleResult { refreshIssue = error.localizedDescription }
                else { result = .failure(error) }
            }
        }
        .alert("无法刷新\(resourceName)", isPresented: Binding(
            get: { refreshIssue != nil },
            set: { if !$0 { refreshIssue = nil } }
        )) {
            Button("重试") { attempt += 1 }
            Button("关闭", role: .cancel) {}
        } message: {
            Text(refreshIssue ?? "")
        }
    }
}

struct SongRevealRequest: Identifiable {
    let id = UUID()
    let song: Song
    var hasLoadedAlbum = false
    var playlistTrack: QueueEntry.PlaylistTrack? = nil
    var albumTrack: QueueEntry.AlbumTrack? = nil
    var sessionID: UUID? = nil
}

struct DownloadedSongsPage: View {
    let client: Navidrome
    let playback: Playback
    @Environment(Library.self) private var library
    @LocalState private var songs: [Song] = []
    @LocalState private var query = ""
    @LocalState private var showsOptions = false
    @LocalState private var pendingRemoval: [Song] = []
    @LocalState private var removalIssue: String?

    var body: some View {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let matches = songs.filter {
            text.isEmpty || [$0.title, $0.artist, $0.album].compactMap { $0 }
                .contains { $0.localizedStandardContains(text) }
        }
        VStack(spacing: 0) {
            LibraryTopBar("已下载") {
                if library.restoredOffline {
                    Label("离线", systemImage: "wifi.slash")
                        .font(MusicTypography.metadata).foregroundStyle(.secondary)
                        .help(library.issue ?? "Navidrome 当前不可用")
                    Button("重新连接") { library.selectMusicScope(downloadedOnly: false) }
                        .disabled(library.busy)
                }
                LibraryToolbarButton(title: "显示选项", symbol: "line.3.horizontal.decrease") {
                    showsOptions.toggle()
                }
                LibraryFindField(prompt: "在已下载中查找", text: $query)
            }
            TrackTable(songs: matches, client: client, playback: playback, optionsPresented: $showsOptions,
                       removeTracks: { indices, _ in
                           pendingRemoval = indices.compactMap { matches.indices.contains($0) ? matches[$0] : nil }
                       }, removesDownloads: true)
                .overlay {
                    if matches.isEmpty {
                        ContentUnavailableView(text.isEmpty ? "暂无下载歌曲" : "未找到歌曲",
                                               systemImage: "arrow.down.circle")
                    }
                }
        }
        .task(id: library.downloadRevision) {
            songs = OfflineAudio.downloadedSongs(using: client)
        }
        .alert("移除下载", isPresented: Binding(
            get: { !pendingRemoval.isEmpty }, set: { if !$0 { pendingRemoval = [] } }
        ), presenting: pendingRemoval) { selected in
            Button("移除下载", role: .destructive) { removeDownloads(selected) }
            Button("取消", role: .cancel) {}
        } message: { selected in
            Text("移除 \(selected.count) 首歌曲的本地副本？")
        }
        .alert("无法移除下载", isPresented: Binding(
            get: { removalIssue != nil }, set: { if !$0 { removalIssue = nil } }
        )) {
            Button("好", role: .cancel) {}
        } message: {
            Text(removalIssue ?? "")
        }
    }

    private func removeDownloads(_ songs: [Song]) {
        var failures = 0
        for song in songs {
            do { try OfflineAudio.remove(song, using: client) }
            catch { failures += 1 }
        }
        library.downloadRevision += 1
        if failures > 0 { removalIssue = "有 \(failures) 首歌曲的本地副本未能移除。" }
    }
}

struct LibrarySongsPage: View {
    let client: Navidrome
    let playback: Playback
    var reveal: SongRevealRequest? = nil
    var paginationEnabled = true
    @Environment(Library.self) private var library
    @LocalState private var showsViewOptions = false
    @LocalState private var activeReveal: SongRevealRequest?
    @LocalState private var songs: [Song] = []
    @LocalState private var filter = ""
    @LocalState private var loadedQuery: String?
    @LocalState private var offset = 0
    @LocalState private var hasMore = true
    @LocalState private var loading = false
    @LocalState private var issue: String?
    @LocalState private var request = 0
    @LocalState private var completedRevision: Int?
    @LocalState private var downloadedSongs: [Song] = []
    private let pageSize = 100

    private struct Request: Equatable {
        let query: String
        let revision: Int
        let downloadsOnly: Bool
        let isVisible: Bool
    }

    var body: some View {
        let query = filter.trimmingCharacters(in: .whitespacesAndNewlines)
        let local = downloadedSongs.filter {
            query.isEmpty || [$0.title, $0.artist, $0.album].compactMap { $0 }
                .contains { $0.localizedStandardContains(query) }
        }
        let onlyDownloads = library.downloadedMusicOnly
        let displayedSongs = onlyDownloads ? local : tableSongs(query: query)
        let pageRequest = Request(query: query, revision: request, downloadsOnly: onlyDownloads,
                                  isVisible: paginationEnabled)
        VStack(spacing: 0) {
            TrackTable(songs: displayedSongs, client: client, playback: playback,
                       reveal: query.isEmpty ? activeReveal : nil, optionsPresented: $showsViewOptions,
                       loadMore: paginationEnabled && !onlyDownloads && canLoadMore(query: query) ? { requestNextPage(query: query) } : nil,
                       hasMoreTracks: !onlyDownloads && (loadedQuery != query || hasMore || loading),
                       canAdvanceToNextPage: paginationEnabled && !onlyDownloads && loadedQuery == query &&
                           hasMore && issue == nil,
                       tableHeader: { summary in
                           AnyView(LibraryTopBar {
                               HStack(spacing: 10) {
                                   VStack(alignment: .leading, spacing: 0) {
                                       Text("歌曲").font(MusicTypography.itemTitle).foregroundStyle(.secondary)
                                       summary
                                   }
                                   if !onlyDownloads && loadedQuery == query && !displayedSongs.isEmpty {
                                       pageStatus
                                   }
                               }
                           } trailing: {
                               LibraryToolbarButton(title: "显示选项", symbol: "line.3.horizontal.decrease", iconSize: 16.5) {
                                   showsViewOptions.toggle()
                               }
                               LibraryFindField(prompt: "在歌曲中查找", text: $filter)
                                   .id(reveal?.id)
                           })
                       })
                .overlay {
                    if onlyDownloads {
                        if local.isEmpty { ContentUnavailableView("暂无匹配的已下载歌曲", systemImage: "arrow.down.circle") }
                    } else if displayedSongs.isEmpty {
                        if loadedQuery != query || loading {
                            ProgressView("正在加载歌曲…").controlSize(.small)
                        } else if let issue {
                            ContentUnavailableView {
                                Label("无法加载歌曲", systemImage: "exclamationmark.circle")
                            } description: {
                                Text(issue)
                            } actions: {
                                Button("重试") { request += 1 }
                                    .buttonStyle(.glass)
                            }
                        } else if !hasMore {
                            ContentUnavailableView(query.isEmpty ? "还没有歌曲" : "未找到歌曲",
                                                   systemImage: "music.note")
                        }
                    }
                }
        }
        .onChange(of: reveal?.id, initial: true) {
            guard let reveal else { return }
            filter = ""
            activeReveal = reveal
        }
        .onChange(of: filter) {
            if !query.isEmpty { activeReveal = nil }
        }
        .task(id: pageRequest) {
            guard !Task.isCancelled else { return }
            if pageRequest.isVisible && !pageRequest.downloadsOnly {
                await loadPage(pageRequest)
            } else {
                loading = false
            }
        }
        .task(id: onlyDownloads ? library.downloadRevision : nil) {
            if onlyDownloads { downloadedSongs = OfflineAudio.downloadedSongs(using: client) }
        }
    }

    @ViewBuilder private var pageStatus: some View {
        if let issue {
            Button { request += 1 } label: {
                Label("重试", systemImage: "arrow.clockwise")
            }
            .buttonStyle(.glass)
            .controlSize(.small)
            .help(issue)
            .accessibilityHint(issue)
        } else if loading {
            ProgressView()
                .controlSize(.small)
                .accessibilityLabel("正在加载歌曲")
        }
    }

    private func canLoadMore(query: String) -> Bool {
        loadedQuery == query && completedRevision == request && hasMore && !loading && issue == nil && !songs.isEmpty
    }

    private func requestNextPage(query: String) {
        guard paginationEnabled, !library.downloadedMusicOnly,
              query == filter.trimmingCharacters(in: .whitespacesAndNewlines),
              canLoadMore(query: query) else { return }
        loading = true
        request += 1
    }

    private func tableSongs(query: String) -> [Song] {
        let loaded = loadedQuery == query ? songs : []
        guard query.isEmpty, let revealedSong = activeReveal?.song,
              !loaded.contains(where: { $0.id == revealedSong.id }) else { return loaded }
        return [revealedSong] + loaded
    }

    private func isCurrent(_ page: Request) -> Bool {
        !Task.isCancelled && page.isVisible && library.client?.sessionID == client.sessionID &&
            page.revision == request && !library.downloadedMusicOnly &&
            page.query == filter.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func loadPage(_ pageRequest: Request) async {
        guard isCurrent(pageRequest) else { return }
        let query = pageRequest.query
        if loadedQuery == query, completedRevision == pageRequest.revision {
            loading = false
            return
        }
        loading = true
        defer {
            if isCurrent(pageRequest) { loading = false }
        }
        do {
            if loadedQuery != query {
                try await Task.sleep(for: .milliseconds(query.isEmpty ? 0 : 250))
                guard isCurrent(pageRequest) else { return }
                songs = []
                offset = 0
                hasMore = true
                loadedQuery = query
                completedRevision = nil
            }
            issue = nil
            var seen = Set(songs.map(\.id))
            // Library edits can shift offset pages while the user is browsing.
            for _ in 0..<3 {
                let page = try await client.songs(offset: offset, count: pageSize, query: query)
                guard isCurrent(pageRequest) else { return }
                let additions = page.filter { seen.insert($0.id).inserted }
                songs += additions
                offset += page.count
                hasMore = page.count == pageSize
                if !additions.isEmpty || !hasMore {
                    completedRevision = pageRequest.revision
                    return
                }
            }
            issue = "连续几页没有新歌曲。可重试以继续加载。"
            completedRevision = pageRequest.revision
        } catch {
            if isCurrent(pageRequest) {
                issue = error.localizedDescription
                completedRevision = pageRequest.revision
            }
        }
    }
}

struct FavoritesPage: View {
    let library: Library
    let client: Navidrome
    let playback: Playback
    var back: (() -> Void)? = nil
    let openArtist: (Artist) -> Void
    @LocalState private var query = ""
    @LocalState private var sort = PlaylistTrackSort.defaultOrder
    @LocalState private var ascending = true
    @LocalState private var selectedSongID: String?
    @LocalState private var contentWidth: CGFloat = 742
    @LocalState private var artistCatalog: [String: Artist] = [:]
    @LocalState private var suggestedArtists: [Artist] = []

    var body: some View {
        let songs = library.favorites.map { library.scopedSongs($0, using: client) }
        let seeds = recommendationSeeds(from: songs ?? [])
        let entries = songs ?? []
        let ordered = sort.indices(in: entries, ascending: ascending).map { entries[$0] }
        let search = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let matches = ordered.filter { song in
            search.isEmpty || [song.title, song.artist, song.album].compactMap { $0 }
                .contains { $0.localizedStandardContains(search) }
        }
        let _ = library.downloadRevision
        let remaining = ordered.filter { OfflineAudio.file(for: $0, using: client) == nil }
        VStack(spacing: 0) {
            LibraryTopBar(leadingInset: back == nil ? 20 : LibraryBackButton.leadingInset) {
                if let back { LibraryBackButton(action: back) }
            } trailing: {
                LibraryToolbarMenuGroup {
                    LibraryToolbarMenu(title: "更多", symbol: "ellipsis", hasGlass: false) {
                        Button("播放", systemImage: "play.fill") { playback.play(ordered, using: client) }
                            .disabled(ordered.isEmpty)
                        Button("随机播放", systemImage: "shuffle") { playback.playShuffled(ordered, using: client) }
                            .disabled(ordered.isEmpty)
                        Button("下载", systemImage: "arrow.down") {
                            library.startDownloads(remaining, using: client)
                        }
                        .disabled(library.restoredOffline || !remaining.contains {
                            !library.activeDownloadIDs.contains($0.id)
                        })
                        Divider()
                        Button("插播") { playback.enqueue(ordered, next: true, using: client) }
                            .disabled(ordered.isEmpty)
                        Button("添加到队列") { playback.enqueue(ordered, next: false, using: client) }
                            .disabled(ordered.isEmpty)
                        if let issue = library.favoriteIssue, !library.restoredOffline {
                            Divider()
                            Button("重新加载喜爱歌曲") { Task { await library.loadFavorites(using: client) } }
                                .disabled(library.favoritesBusy)
                                .help(issue)
                        }
                    }
                    LibraryToolbarMenu(title: "排序选项", symbol: "line.3.horizontal.decrease", hasGlass: false) {
                        PlaylistTrackSortOptions(sort: $sort, ascending: $ascending)
                    }
                }
                LibraryFindField(prompt: "在播放列表中查找", text: $query)
            }
            if let issue = library.favoriteIssue, songs == nil {
                ContentUnavailableView {
                    Label("无法加载喜爱歌曲", systemImage: "star")
                } description: {
                    Text(issue)
                } actions: {
                    Button("重试") { Task { await library.loadFavorites(using: client) } }
                }
            } else if songs != nil {
                ScrollViewReader { scroll in
                    ScrollView {
                        VStack(spacing: 0) {
                            VStack(alignment: .leading, spacing: 44) {
                                hero(ordered, remaining: remaining)
                                    .padding(.leading, 40)
                                    .padding(.trailing, 20)
                                if matches.isEmpty {
                                    ContentUnavailableView(
                                        search.isEmpty
                                            ? (library.downloadedMusicOnly ? "没有已下载的喜爱歌曲" : "还没有喜爱歌曲")
                                            : "没有匹配的歌曲",
                                        systemImage: search.isEmpty ? "star" : "magnifyingglass"
                                    )
                                } else {
                                    VStack(spacing: 0) {
                                        SongList(songs: matches, playback: playback, client: client,
                                                 showsFavoriteButtons: true,
                                                 playlistArtistWidth: min(200, max(90, contentWidth * 0.27)),
                                                 identifiesRowsBySong: true,
                                                 selectedIndex: matches.firstIndex { $0.id == selectedSongID },
                                                 onSelect: { selectedSongID = matches[$0].id },
                                                 scrollToPlaylistTrack: { scroll.scrollTo(SongList.RowID.song(matches[$0].id)) }) { index in
                                            playback.play(matches, at: index, using: client)
                                        }
                                        PlaylistTrackSummary(songs: matches).padding(.leading, 34)
                                    }
                                    .padding(.top, 4)
                                    .padding(.leading, 14)
                                    .padding(.trailing, max(18, min(50, (contentWidth - 420) / 5)))
                                }
                            }
                            if search.isEmpty {
                                relatedArtistShelf(ordered)
                            }
                        }
                        .padding(.bottom, 80)
                    }
                }
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { contentWidth = $0 }
        .onChange(of: selectedFavoriteExists) { _, exists in
            if exists == false { selectedSongID = nil }
        }
        .modifier(SelectedTrackCommands(song: matches.first { $0.id == selectedSongID }, client: client,
                                        playback: playback, infoTracks: matches))
        .task(id: library.downloadedMusicOnly) {
            artistCatalog = [:]
            guard !library.downloadedMusicOnly, let artists = try? await client.artists(),
                  !Task.isCancelled else { return }
            artistCatalog = Dictionary(artists.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        }
        .task(id: seeds) {
            suggestedArtists = []
            guard !seeds.isEmpty else { return }
            let suggestions = await withTaskGroup(of: (Int, [Artist]).self) { group in
                for (index, seed) in seeds.enumerated() {
                    group.addTask {
                        (index, (try? await client.similarArtists(to: seed)) ?? [])
                    }
                }
                var results: [(Int, [Artist])] = []
                for await result in group { results.append(result) }
                return results.sorted { $0.0 < $1.0 }.flatMap { $0.1 }
            }
            guard !Task.isCancelled else { return }
            suggestedArtists = suggestions
        }
    }

    private var selectedFavoriteExists: Bool? {
        guard !library.favoritesBusy, let selectedSongID else { return nil }
        return library.favorites?.contains { $0.id == selectedSongID }
    }

    @ViewBuilder private func relatedArtistShelf(_ songs: [Song]) -> some View {
        let artists = relatedArtists(from: songs)
        if !artists.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                Text("相关艺人")
                    .font(MusicTypography.sectionTitle)
                    .accessibilityAddTraits(.isHeader)
                    .padding(.horizontal, 40)
                ScrollView(.horizontal) {
                    LazyHStack(alignment: .top, spacing: 20) {
                        ForEach(artists) { artist in
                            Button { openArtist(artist) } label: {
                                VStack(spacing: 5) {
                                    Artwork(client: client, id: artist.coverArt, size: 134)
                                        .clipShape(Circle())
                                    Text(artist.name).font(MusicTypography.itemTitle).lineLimit(1)
                                }
                                .frame(width: 134)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 40)
                }
            }
            .padding(.top, 20)
            .padding(.bottom, 34)
            .background(.primary.opacity(0.055))
        }
    }

    private func relatedArtists(from songs: [Song]) -> [Artist] {
        var seen = Set<String>()
        let contributors = songs.compactMap { song -> Artist? in
            guard let name = song.artist, !name.isEmpty,
                  let id = song.artistId ?? (library.downloadedMusicOnly ? "local-artist:" + name : nil),
                  !id.isEmpty, seen.insert(id).inserted else { return nil }
            guard !library.downloadedMusicOnly, let artist = artistCatalog[id] else {
                return Artist(id: id, name: name, coverArt: song.coverArt, albumCount: nil, album: nil)
            }
            return Artist(id: artist.id, name: artist.name, coverArt: artist.coverArt ?? song.coverArt,
                          albumCount: artist.albumCount, album: artist.album, starred: artist.starred)
        }
        guard !library.downloadedMusicOnly else { return contributors }
        let suggestions = suggestedArtists.compactMap { artist -> Artist? in
            guard !artist.id.isEmpty, seen.insert(artist.id).inserted else { return nil }
            return artistCatalog[artist.id] ?? artist
        }
        return contributors + suggestions
    }

    private func recommendationSeeds(from songs: [Song]) -> [String] {
        guard !library.downloadedMusicOnly else { return [] }
        var seen = Set<String>()
        var seeds: [String] = []
        for song in songs {
            guard let id = song.artistId, !id.isEmpty, seen.insert(id).inserted else { continue }
            seeds.append(id)
            if seeds.count == 4 { break }
        }
        return seeds
    }

    private func hero(_ songs: [Song], remaining: [Song]) -> some View {
        let size = min(270, max(112, (contentWidth - 90) * 0.48))
        let compact = contentWidth < 510
        let downloading = songs.contains { library.activeDownloadIDs.contains($0.id) }
        let transportFont = Font.system(size: 15, weight: .semibold)
        let downloaded = !songs.isEmpty && remaining.isEmpty
        return HStack(alignment: .top, spacing: compact ? 18 : 32) {
            FavoritesCover(size: size, cornerRadius: 12)
                .background {
                    RoundedRectangle(cornerRadius: 12)
                        .fill(Color(nsColor: .textBackgroundColor))
                        .shadow(color: .black.opacity(0.10), radius: 16, x: 4, y: 10)
                }
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 5) {
                    Text("喜爱歌曲").font(MusicTypography.detailTitle).accessibilityAddTraits(.isHeader)
                    Image(systemName: "star.fill").font(.system(size: 14)).foregroundStyle(Color.musicRed)
                        .offset(y: 2)
                        .accessibilityHidden(true)
                }
                .padding(.top, size * 0.38)
                Spacer(minLength: 8)
                HStack(spacing: 8) {
                    PlaylistTransportButton(title: "随机播放", symbol: "shuffle", font: transportFont, foreground: .musicRed) { playback.playShuffled(songs, using: client) }
                        .disabled(songs.isEmpty)
                    PlaylistTransportButton(title: "播放", symbol: "play.fill", showsTitle: !compact, font: transportFont, foreground: .musicRed) { playback.play(songs, using: client) }
                        .disabled(songs.isEmpty)
                    PlaylistTransportButton(title: downloading ? "正在下载" : downloaded ? "已下载" : "下载",
                              symbol: downloading ? "arrow.down.circle" : downloaded ? "checkmark" : "arrow.down", font: transportFont, foreground: .musicRed) {
                        library.startDownloads(remaining, using: client)
                    }
                    .disabled(library.restoredOffline || downloading || remaining.isEmpty)
                }
            }
            .frame(height: size)
            Spacer(minLength: 0)
        }
    }

}

struct FavoritesCover: View {
    let size: CGFloat
    let cornerRadius: CGFloat
    var featured = false
    @Environment(\.colorScheme) private var colorScheme

    private var backgroundColor: Color {
        if featured || (size > 20 && colorScheme == .light) {
            return Color(.sRGB, red: 237.0 / 255, green: 238.0 / 255, blue: 240.0 / 255)
        }
        return size <= 20 ? Color(nsColor: .textBackgroundColor).opacity(0.65) : .primary.opacity(0.075)
    }

    var body: some View {
        Image(systemName: "star.fill")
            .font(.system(size: size * (featured ? 0.484 : 0.49), weight: .medium))
            .foregroundStyle(Color.musicRed)
            .offset(y: featured ? -1 : 0)
            .frame(width: size, height: size)
            .background(backgroundColor, in: RoundedRectangle(cornerRadius: cornerRadius))
            .overlay {
                if !featured {
                    RoundedRectangle(cornerRadius: cornerRadius).strokeBorder(.primary.opacity(0.10))
                }
            }
            .accessibilityHidden(true)
    }
}

struct PlaylistTransportButton: View {
    let title: String
    let symbol: String
    var showsTitle = false
    var font = Font.system(size: 15, weight: .semibold)
    var foreground = Color.musicRed
    let action: () -> Void
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: symbol)
                    .foregroundStyle(foreground)
                if showsTitle {
                    Text(title).foregroundStyle(isEnabled ? foreground : Color.secondary)
                }
            }
            .font(font)
            .frame(width: showsTitle ? 130 : 36, height: 36)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .background {
            if !isEnabled {
                Capsule().fill(colorScheme == .dark ? Color.primary.opacity(0.07)
                               : Color(.sRGB, white: 245 / 255, opacity: 1))
            }
        }
        .glassEffect(isEnabled ? .regular.interactive() : .identity, in: Capsule())
        .accessibilityLabel(title)
        .help(title)
    }
}

struct DiscoveryPage<Header: View>: View {
    let client: Navidrome
    let playback: Playback
    let isVisible: Bool
    let lyricsOverlayWidth: CGFloat
    @Binding var showsSongShelf: Bool
    let openAlbum: (Album) -> Void
    let showAlbumInLibrary: (Album) -> Void
    let isPinned: (Album) -> Bool
    let togglePin: (Album) -> Void
    @ViewBuilder let header: Header
    @Environment(Library.self) private var library

    @LocalState private var featured: [Album] = []
    @LocalState private var newSongs: [Song] = []
    @LocalState private var featuredIssue: String?
    @LocalState private var newSongsIssue: String?
    @LocalState private var featuredAttempt = 0
    @LocalState private var newSongsAttempt = 0
    @LocalState private var newSongsNextOffset: Int? = 0
    @LocalState private var loadingNewSongs = true
    @LocalState private var albums: [Album] = []
    @LocalState private var offset = 0
    @LocalState private var hasMore = true
    @LocalState private var loading = true
    @LocalState private var attempt = 0
    @LocalState private var issue: String?
    @LocalState private var downloadedSongs: [Song] = []
    @LocalState private var downloadedAlbums: [Album] = []

    @LocalState private var albumPlayback: AlbumPlayback?
    @LocalState private var albumPlaybackIssue: String?
    @LocalState private var infoSong: Song?
    @LocalState private var infoAlbum: Album?
    @LocalState private var newPlaylistSongs: [Song] = []
    @LocalState private var creatingPlaylist = false
    @LocalState private var editablePlaylists: Result<[MusicPlaylist], Error>?
    @LocalState private var playlistRetry = 0
    @LocalState private var addingToPlaylist = false
    @LocalState private var playlistIssue: String?
    @LocalState private var favoriteIssue: String?
    @LocalState private var songShelfFilter = ""

    private struct AlbumPlayback: Identifiable {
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
    }

    private let pageSize = 40
    private let contentInset: CGFloat = 34

    var body: some View {
        let downloadsOnly = library.downloadedMusicOnly
        let shownAlbums = downloadsOnly ? downloadedAlbums : albums
        let picks = downloadsOnly ? shownAlbums : discoveryPicks()
        let shownSongs = downloadsOnly ? downloadedSongs : newSongs
        let overview = ScrollView {
            Text("新发现")
                .font(MusicTypography.pageTitle)
                .accessibilityAddTraits(.isHeader)
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: 58)
                .padding(.horizontal, contentInset)
            VStack(alignment: .leading, spacing: 24) {
                if !picks.isEmpty {
                    featuredShelf(Array(picks.prefix(8)))
                    if picks.count > 8 {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("曲库精选").font(MusicTypography.shelfTitle)
                            picksShelf(Array(picks.dropFirst(8)), paginatesCatalog: !downloadsOnly)
                        }
                    }
                }
                if !downloadsOnly, let featuredIssue {
                    shelfRetry("专辑推荐加载失败", issue: featuredIssue) { featuredAttempt += 1 }
                }
                if !shownSongs.isEmpty {
                    VStack(alignment: .leading, spacing: downloadsOnly ? 10 : 9.5) {
                        SearchSectionButton(title: downloadsOnly ? "已下载歌曲" : "新歌精选", titleFont: MusicTypography.shelfTitle) {
                            songShelfFilter = ""
                            showsSongShelf = true
                        }
                        songShelf(downloadsOnly ? shownSongs : Array(shownSongs.prefix(12)))
                    }
                    .padding(.top, !downloadsOnly && picks.count > 8 ? 3.5 : 0)
                }
                if !downloadsOnly, shownSongs.isEmpty, let newSongsIssue {
                    shelfRetry("新歌精选加载失败", issue: newSongsIssue, retry: requestNewSongs)
                }
                if !shownAlbums.isEmpty {
                    Text(downloadsOnly ? "已下载专辑" : "探索你的曲库").font(MusicTypography.shelfTitle)
                    AlbumGrid(albums: shownAlbums, client: client, open: openAlbum)
                        .padding(.trailing, lyricsOverlayWidth)
                }
                if !downloadsOnly && loading {
                    ProgressView().controlSize(.small)
                        .frame(maxWidth: .infinity).padding(.vertical, 12)
                        .padding(.trailing, lyricsOverlayWidth)
                } else if !downloadsOnly, let issue {
                    VStack(spacing: 8) {
                        Text(issue).font(MusicTypography.body).foregroundStyle(.secondary)
                        Button("重试", action: requestPage)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.trailing, lyricsOverlayWidth)
                } else if picks.isEmpty && shownSongs.isEmpty &&
                            (downloadsOnly || (featuredIssue == nil && newSongsIssue == nil)) {
                    ContentUnavailableView(downloadsOnly ? "暂无已下载的音乐" : "曲库暂无可发现的专辑",
                                           systemImage: "square.grid.2x2")
                        .padding(.trailing, lyricsOverlayWidth)
                }
            }
            .padding(.horizontal, contentInset)
            .padding(.top, 10)
            .padding(.bottom, PlayerBar.scrollClearance)
        }
        .contentMargins(.trailing, lyricsOverlayWidth, for: .scrollIndicators)
        .padding(.trailing, -lyricsOverlayWidth)
        .modifier(ScrollPageTrigger(page: offset, enabled: !downloadsOnly && isVisible && !showsSongShelf && hasMore && !loading && issue == nil,
                                    load: requestPage))
        overview
        .safeAreaBar(edge: .top, spacing: 0) { header }
        .scrollEdgeEffectHidden(true, for: .top)
        .opacity(showsSongShelf ? 0 : 1)
        .disabled(showsSongShelf)
        .accessibilityHidden(showsSongShelf)
        .overlay {
            if showsSongShelf {
                discoverySongList(shownSongs, title: downloadsOnly ? "已下载歌曲" : "新歌精选")
            }
        }
        .task(id: downloadsOnly ? nil : attempt) {
            if !downloadsOnly && loading { await loadPage() }
        }
        .task(id: downloadsOnly ? nil : featuredAttempt) {
            guard !downloadsOnly else { return }
            featuredIssue = nil
            do {
                let results = try await client.discoveryAlbums()
                guard discoveryRequestIsCurrent else { return }
                var seen = Set<String>()
                featured = results.filter { seen.insert($0.id).inserted }
            } catch {
                if discoveryRequestIsCurrent { featuredIssue = error.localizedDescription }
            }
        }
        .task(id: downloadsOnly ? nil : newSongsAttempt) {
            if !downloadsOnly && loadingNewSongs { await loadNewSongs() }
        }
        .task(id: isVisible ? albumPlayback?.id : nil) {
            guard isVisible, let request = albumPlayback else { return }
            defer { if albumPlayback?.id == request.id { albumPlayback = nil } }
            let editsPlaylists = request.mode.editsPlaylists
            guard !editsPlaylists || canEditPlaylists else { return }
            do {
                let downloadsOnly = library.downloadedMusicOnly
                let tracks = try await QueueDrop.album(request.album, using: client)
                    .songs(using: client, downloadedOnly: !editsPlaylists && downloadsOnly)
                try Task.checkCancellation()
                guard editsPlaylists || downloadsOnly == library.downloadedMusicOnly else { return }
                guard library.client?.sessionID == client.sessionID else { return }
                guard editsPlaylists ? canEditPlaylists : playback.itemID == request.playbackItemID else { return }
                let indices = editsPlaylists ? Array(tracks.indices) : library.scopedSongIndices(tracks, using: client)
                let songs = indices.map { tracks[$0] }
                let albumOrigins = QueueEntry.AlbumTrack.origins(albumID: request.album.id, songs: tracks)
                let origins = downloadsOnly ? nil : indices.map { albumOrigins[$0] }
                guard !songs.isEmpty else { throw PulseError(message: "这张专辑暂无可用的曲目。") }
                switch request.mode {
                case .play: playback.play(songs, using: client, albumTracks: origins)
                case .shuffle: playback.playShuffled(songs, using: client, albumTracks: origins)
                case .next: playback.enqueue(songs, next: true, using: client, albumTracks: origins)
                case .createPlaylist: createPlaylist(with: songs)
                case .addToPlaylist(let id): await add(songs, to: id)
                }
            } catch {
                guard !Task.isCancelled, library.client?.sessionID == client.sessionID else { return }
                if editsPlaylists {
                    if canEditPlaylists { playlistIssue = error.localizedDescription }
                } else {
                    albumPlaybackIssue = error.localizedDescription
                }
            }
        }
        .alert("无法播放专辑", isPresented: Binding(
            get: { albumPlaybackIssue != nil }, set: { if !$0 { albumPlaybackIssue = nil } }
        )) {
            Button("好", role: .cancel) {}
        } message: {
            Text(albumPlaybackIssue ?? "")
        }
        .sheet(item: $infoSong) { SongInfoView(song: $0, client: client) }
        .sheet(item: $infoAlbum) { AlbumInfoView(album: $0, client: client) }
        .sheet(isPresented: $creatingPlaylist, onDismiss: { newPlaylistSongs = [] }) {
            PlaylistCreationSheet(client: client, songs: newPlaylistSongs)
        }
        .task(id: !library.restoredOffline && isVisible ? [library.playlistRevision, playlistRetry] : nil) {
            guard !library.restoredOffline, isVisible else { return }
            editablePlaylists = nil
            do {
                let lists = try await client.editablePlaylists()
                guard !Task.isCancelled, canEditPlaylists else { return }
                editablePlaylists = .success(lists)
            } catch {
                if !Task.isCancelled && canEditPlaylists { editablePlaylists = .failure(error) }
            }
        }
        .alert("无法添加到播放列表", isPresented: Binding(
            get: { playlistIssue != nil },
            set: { if !$0 { playlistIssue = nil } }
        )) {
            Button("好", role: .cancel) {}
        } message: {
            Text(playlistIssue ?? "")
        }
        .alert("无法更新喜爱状态", isPresented: Binding(
            get: { favoriteIssue != nil },
            set: { if !$0 { favoriteIssue = nil } }
        )) {
            Button("好", role: .cancel) {}
        } message: {
            Text(favoriteIssue ?? "")
        }
        .task(id: downloadsOnly ? library.downloadRevision : nil) {
            guard downloadsOnly else { return }
            let songs = OfflineAudio.downloadedSongs(using: client)
            downloadedSongs = songs
            downloadedAlbums = OfflineAudio.albums(from: songs)
        }
    }

    private func discoveryPicks() -> [Album] {
        var seen = Set<String>()
        return (featured + albums).filter { seen.insert($0.id).inserted }
    }

    private var discoveryRequestIsCurrent: Bool {
        !Task.isCancelled && !library.downloadedMusicOnly && library.client?.sessionID == client.sessionID
    }

    private func discoverySongList(_ songs: [Song], title: String) -> some View {
        let query = songShelfFilter.trimmingCharacters(in: .whitespacesAndNewlines)
        let downloadsOnly = library.downloadedMusicOnly
        let hasMoreMatchesToCheck = !downloadsOnly && !query.isEmpty && newSongsNextOffset != nil
        let canPage = isVisible && !library.downloadedMusicOnly && query.isEmpty &&
            newSongsIssue == nil && newSongsNextOffset != nil
        let loadMore: (() -> Void)? = canPage && !loadingNewSongs ? { requestNewSongs() } : nil
        let matches = songs.filter { song in
            query.isEmpty || [song.title, song.artist, song.album].compactMap { $0 }
                .contains { $0.localizedStandardContains(query) }
        }
        return VStack(spacing: 0) {
            LibraryTopBar(leadingInset: LibraryBackButton.leadingInset) {
                LibraryBackButton { showsSongShelf = false }
                Text(title).font(MusicTypography.itemTitle).foregroundStyle(.secondary)
            } trailing: {
                LibraryFindField(prompt: "在\(title)中查找", text: $songShelfFilter)
            }
            TrackTable(songs: matches, client: client, playback: playback,
                       loadMore: loadMore, canAdvanceToNextPage: canPage)
                .id(query)
                .overlay {
                    if matches.isEmpty && (downloadsOnly || (!loadingNewSongs && newSongsIssue == nil)) {
                        ContentUnavailableView(
                            query.isEmpty ? "暂无歌曲" :
                                hasMoreMatchesToCheck ? "已加载的歌曲中没有匹配项" : "未找到匹配的歌曲",
                            systemImage: query.isEmpty ? "music.note" : "magnifyingglass"
                        )
                    }
                }
            discoverySongFooter(query: query, hasMatches: !matches.isEmpty)
        }
    }

    @ViewBuilder private func discoverySongFooter(query: String, hasMatches: Bool) -> some View {
        if !library.downloadedMusicOnly {
            if loadingNewSongs {
                ProgressView().controlSize(.small).padding(8)
            } else if let newSongsIssue {
                shelfRetry("新歌精选加载失败", issue: newSongsIssue, retry: requestNewSongs).padding(8)
            } else if !query.isEmpty && newSongsNextOffset != nil {
                Button(hasMatches ? "加载更多歌曲" : "继续查找", action: requestNewSongs)
                    .buttonStyle(.glass)
                    .padding(8)
            }
        }
    }

    private func requestNewSongs() {
        guard isVisible, !library.downloadedMusicOnly, newSongsNextOffset != nil, !loadingNewSongs else { return }
        newSongsIssue = nil
        loadingNewSongs = true
        newSongsAttempt += 1
    }

    private func loadNewSongs() async {
        guard discoveryRequestIsCurrent else { return }
        defer { if discoveryRequestIsCurrent { loadingNewSongs = false } }
        var seen = Set(newSongs.map(\.id))
        do {
            for _ in 0..<3 {
                guard let offset = newSongsNextOffset else { return }
                let page = try await client.discoverySongs(offset: offset)
                guard discoveryRequestIsCurrent else { return }
                let additions = page.songs.filter { seen.insert($0.id).inserted }
                newSongs.append(contentsOf: additions)
                newSongsNextOffset = page.nextOffset
                if !additions.isEmpty || page.nextOffset == nil { return }
            }
            newSongsIssue = "连续几页没有新歌曲。可重试以继续加载。"
        } catch {
            if discoveryRequestIsCurrent { newSongsIssue = error.localizedDescription }
        }
    }

    private func shelfRetry(_ title: String, issue: String, retry: @escaping () -> Void) -> some View {
        HStack(spacing: 10) {
            Label(title, systemImage: "exclamationmark.circle")
                .foregroundStyle(.secondary)
            Button("重试", action: retry).buttonStyle(.glass)
                .help(issue)
                .accessibilityHint(issue)
        }
        .font(MusicTypography.body)
    }

    private func featuredShelf(_ picks: [Album]) -> some View {
        ScrollView(.horizontal) {
            LazyHStack(alignment: .top, spacing: 16) {
                ForEach(picks) { album in
                    Button { openAlbum(album) } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("专辑推荐").font(MusicTypography.metadata).foregroundStyle(.secondary)
                            Text(album.name).font(MusicTypography.itemTitle).lineLimit(1)
                            Text(album.artist ?? "未知艺人").font(MusicTypography.body).foregroundStyle(.secondary).lineLimit(1)
                            Artwork(client: client, id: album.coverArt, size: 320, cornerRadius: 0)
                                .frame(height: 214, alignment: .center)
                                .clipped()
                                .clipShape(RoundedRectangle(cornerRadius: 8))
                                .padding(.top, 2)
                        }
                        .frame(width: 320, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .draggable(QueueDrop.album(album, using: client))
                    .contextMenu { albumPlaybackMenu(album) }
                }
            }
        }
        .contentMargins(.leading, contentInset, for: .scrollContent)
        .contentMargins(.trailing, contentInset + lyricsOverlayWidth, for: .scrollContent)
        .scrollIndicators(.never)
        .padding(.horizontal, -contentInset)
    }

    private func picksShelf(_ picks: [Album], paginatesCatalog: Bool) -> some View {
        ScrollView(.horizontal) {
            LazyHStack(alignment: .top, spacing: 16) {
                ForEach(picks) { album in
                    Button { openAlbum(album) } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Artwork(client: client, id: album.coverArt, size: 152, cornerRadius: 8)
                            Text(album.name).font(MusicTypography.itemTitle).lineLimit(1)
                            Text(album.artist ?? "未知艺人").font(MusicTypography.metadata).foregroundStyle(.secondary).lineLimit(1)
                        }
                        .frame(width: 152, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .draggable(QueueDrop.album(album, using: client))
                    .contextMenu { albumPlaybackMenu(album) }
                }
                if paginatesCatalog && loading {
                    ProgressView()
                        .controlSize(.small)
                        .frame(width: 152, height: 152)
                        .accessibilityLabel("正在加载专辑")
                } else if paginatesCatalog, let issue {
                    Button("重试加载", systemImage: "arrow.clockwise", action: requestPage)
                        .buttonStyle(.glass)
                        .frame(width: 152, height: 152)
                        .help(issue)
                }
            }
        }
        .modifier(ScrollPageTrigger(page: offset,
                                    enabled: paginatesCatalog && isVisible && !showsSongShelf && hasMore && !loading && issue == nil,
                                    axis: .horizontal, requiresHorizontalScroll: true, load: requestPage))
        .contentMargins(.leading, contentInset, for: .scrollContent)
        .contentMargins(.trailing, contentInset + lyricsOverlayWidth, for: .scrollContent)
        .scrollIndicators(.never)
        .padding(.horizontal, -contentInset)
    }

    @ViewBuilder private func albumPlaybackMenu(_ album: Album) -> some View {
        Button("播放", systemImage: "play.fill") { requestAlbumPlayback(album, mode: .play) }
            .disabled(albumPlayback != nil)
        Button("随机播放", systemImage: "shuffle") { requestAlbumPlayback(album, mode: .shuffle) }
            .disabled(albumPlayback != nil)
        Divider()
        let pinned = isPinned(album)
        Button(pinned ? "取消置顶专辑" : "置顶专辑", systemImage: pinned ? "pin.slash" : "pin") {
            togglePin(album)
        }
        PlaylistDestinationMenu(
            playlists: editablePlaylists,
            create: { requestAlbumPlayback(album, mode: .createPlaylist) },
            add: { requestAlbumPlayback(album, mode: .addToPlaylist($0)) },
            retry: { playlistRetry += 1 }
        )
        .disabled(!canEditPlaylists || albumPlayback != nil || addingToPlaylist)
        Divider()
        Button("插播") { requestAlbumPlayback(album, mode: .next) }
            .disabled(albumPlayback != nil)
        Divider()
        Button("显示简介") { infoAlbum = album }
        Button("在资料库中显示专辑") { showAlbumInLibrary(album) }
        Divider()
        let metadata = library.downloadedMusicOnly ? albums.first { $0.id == album.id } ?? album : album
        let favorite = library.isAlbumFavorite(metadata)
        Button(favorite ? "取消喜爱" : "喜爱", systemImage: favorite ? "star.fill" : "star") {
            Task {
                do { try await library.toggleAlbumFavorite(metadata, using: client) }
                catch {
                    if library.client?.sessionID == client.sessionID { favoriteIssue = error.localizedDescription }
                }
            }
        }
        .disabled(library.restoredOffline || library.albumFavoritesSaving.contains(album.id))
    }

    private func requestAlbumPlayback(_ album: Album, mode: AlbumPlayback.Mode) {
        guard albumPlayback == nil else { return }
        albumPlayback = AlbumPlayback(album: album, mode: mode, playbackItemID: playback.itemID)
    }

    private func requestPage() {
        guard !library.downloadedMusicOnly, !loading, hasMore else { return }
        issue = nil
        loading = true
        attempt += 1
    }

    private func songShelf(_ songs: [Song]) -> some View {
        ScrollView(.horizontal) {
            LazyHStack(alignment: .top, spacing: 16) {
                ForEach(Array(stride(from: 0, to: songs.count, by: 3)), id: \.self) { start in
                    VStack(spacing: 0) {
                        ForEach(start..<min(start + 3, songs.count), id: \.self) { index in
                            if index != start { Divider().padding(.leading, 60) }
                            discoverySongRow(songs[index], index: index, songs: songs)
                        }
                    }
                    .frame(width: 320)
                }
            }
        }
        .contentMargins(.leading, contentInset, for: .scrollContent)
        .contentMargins(.trailing, contentInset + lyricsOverlayWidth, for: .scrollContent)
        .scrollIndicators(.never)
        .padding(.horizontal, -contentInset)
    }

    private func discoverySongRow(_ song: Song, index: Int, songs: [Song]) -> some View {
        let isCurrent = playback.currentLibrarySongID(using: client) == song.id
        let isPlaying = isCurrent && (playback.playing || playback.waiting)
        return HStack(spacing: 8) {
            Button {
                if isCurrent { playback.toggle() }
                else { playback.play(songs, at: index, using: client) }
            } label: {
                HStack(spacing: 12) {
                    Artwork(client: client, id: song.coverArt, size: 48, cornerRadius: 6)
                        .overlay {
                            if isCurrent {
                                RoundedRectangle(cornerRadius: 6).fill(.black.opacity(0.38))
                                Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(.white)
                            }
                        }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(song.title).font(MusicTypography.body).lineLimit(1)
                        Text(song.artist ?? "未知艺人")
                            .font(MusicTypography.body).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(song.title)
            .accessibilityHint(isPlaying ? "暂停" : "播放")
            .accessibilityAddTraits(isCurrent ? .isSelected : [])
            .draggable(QueueDrop.song(song, using: client))
            Menu {
                Button("播放") { playback.play(songs, at: index, using: client) }
                TrackMenuItems(song: song, client: client, playback: playback,
                               showInfo: { infoSong = song },
                               reportError: { favoriteIssue = $0 },
                               playlistDestination: PlaylistDestinationMenu(
                                   playlists: editablePlaylists,
                                   create: { createPlaylist(with: [song]) },
                                   add: { id in Task { await add([song], to: id) } },
                                   retry: { playlistRetry += 1 }
                               ))
            } label: {
                Label("更多", systemImage: "ellipsis")
                    .labelStyle(.iconOnly)
                    .foregroundStyle(Color.primary)
            }
            .menuIndicator(.hidden)
            .menuStyle(.borderlessButton)
            .fixedSize()
            .frame(width: 28)
            .tint(Color.primary)
            .padding(.trailing, 6)
            .offset(y: -1)
        }
        .frame(height: 55)
    }

    private var canEditPlaylists: Bool {
        !library.restoredOffline && library.client?.sessionID == client.sessionID
    }

    private func createPlaylist(with songs: [Song]) {
        guard canEditPlaylists, !addingToPlaylist, !creatingPlaylist else { return }
        newPlaylistSongs = songs
        creatingPlaylist = true
    }

    private func add(_ songs: [Song], to playlistID: String) async {
        guard canEditPlaylists, !addingToPlaylist else { return }
        addingToPlaylist = true
        defer { addingToPlaylist = false }
        do {
            try await client.addToPlaylist(id: playlistID, songIDs: songs.map(\.id))
            if canEditPlaylists { library.playlistRevision += 1 }
        } catch {
            if canEditPlaylists { playlistIssue = error.localizedDescription }
        }
    }

    private func loadPage() async {
        guard discoveryRequestIsCurrent else { return }
        defer { if !Task.isCancelled && !library.downloadedMusicOnly { loading = false } }
        do {
            var seen = Set(albums.map(\.id))
            for _ in 0..<3 {
                let page = try await client.catalogAlbums(offset: offset, count: pageSize)
                guard discoveryRequestIsCurrent else { return }
                let additions = page.filter { seen.insert($0.id).inserted }
                albums.append(contentsOf: additions)
                offset += page.count
                hasMore = page.count == pageSize
                if !additions.isEmpty || !hasMore { return }
            }
            issue = "连续几页没有新专辑。可重试以继续加载。"
        } catch {
            if discoveryRequestIsCurrent { issue = error.localizedDescription }
        }
    }
}

@MainActor
struct RadioStationPresentation {
    enum State {
        case unavailable, idle, connecting, playing, paused, failed
    }

    let state: State
    let program: String?

    init(_ station: RadioStation, playback: Playback) {
        if station.streamURL == nil {
            state = .unavailable
        } else if !playback.isCurrentRadioStation(station) {
            state = .idle
        } else if playback.issue != nil {
            state = .failed
        } else if playback.waiting {
            state = .connecting
        } else {
            state = playback.playing ? .playing : .paused
        }
        program = switch state {
        case .connecting, .playing, .paused: playback.radioProgramTitle
        default: nil
        }
    }

    var isCurrent: Bool { state != .idle && state != .unavailable }

    var status: String {
        switch state {
        case .unavailable: "直播地址不可用"
        case .idle: "直播电台"
        case .connecting: "正在连接"
        case .playing: "正在直播"
        case .paused: "已暂停"
        case .failed: "连接失败"
        }
    }

    var subtitle: String {
        guard let program else { return status }
        return state == .playing ? program : "\(status) · \(program)"
    }

    var actionTitle: String {
        switch state {
        case .failed: "重新连接电台"
        case .playing, .connecting: "暂停电台"
        default: "播放电台"
        }
    }

    var actionSymbol: String {
        switch state {
        case .unavailable: "exclamationmark.circle"
        case .failed: "arrow.clockwise"
        case .playing, .connecting: "pause.fill"
        default: "play.fill"
        }
    }
}

struct RadioPage: View {
    @Environment(Library.self) private var library
    let client: Navidrome
    let playback: Playback
    let lyricsOverlayWidth: CGFloat
    @LocalState private var reloadRevision = 0

    private let contentInset: CGFloat = 34
    private let palette: [Color] = [.red, .blue, .orange, .pink, .purple, .cyan]

    var body: some View {
        LibraryResource(empty: nil, icon: "dot.radiowaves.left.and.right",
                        load: { try await library.loadRadioDirectory(using: client, refresh: true) },
                        reloadRevision: reloadRevision,
                        resourceName: "电台目录",
                        cachedValue: library.radioDirectory(using: client)) { stations in
            let active = playback.isDirectStream ? nil : playback.station
            if stations.isEmpty && active == nil {
                emptyDirectory
            } else {
                directory(stations, active: active)
            }
        }
    }

    private func directory(_ stations: [RadioStation], active: RadioStation?) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                let playable = stations.filter { $0.streamURL != nil }
                if !playable.isEmpty {
                    featuredStations(Array(playable.prefix(12)))
                }
                if let active {
                    currentStation(active)
                        .padding(.trailing, lyricsOverlayWidth)
                }
                if stations.isEmpty {
                    emptyDirectory.padding(.trailing, lyricsOverlayWidth)
                } else {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("直播电台").font(MusicTypography.shelfTitle)
                        stationDirectory(stations)
                    }
                }
            }
            .padding(.horizontal, contentInset)
            .padding(.top, 19)
            .padding(.bottom, PlayerBar.scrollClearance)
        }
        .contentMargins(.trailing, lyricsOverlayWidth, for: .scrollIndicators)
        .padding(.trailing, -lyricsOverlayWidth)
    }

    private var emptyDirectory: some View {
        ContentUnavailableView {
            Label("暂无电台", systemImage: "dot.radiowaves.left.and.right")
        } description: {
            Text("Navidrome 暂未配置电台。")
        } actions: {
            Button("重新加载电台") { reloadRevision += 1 }
                .buttonStyle(.glass)
        }
    }

    private func currentStation(_ station: RadioStation) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("现在收听")
                .font(MusicTypography.shelfTitle)
                .accessibilityAddTraits(.isHeader)
            stationButton(station) {
                HStack(spacing: 12) {
                    Artwork(client: client, id: station.coverArt.flatMap { $0.isEmpty ? nil : $0 },
                            size: 48, cornerRadius: 6, placeholderSymbol: "dot.radiowaves.left.and.right")
                    VStack(alignment: .leading, spacing: 4) {
                        Text(station.name).font(MusicTypography.itemTitle).lineLimit(1)
                        Text(stationSubtitle(station))
                            .lineLimit(1)
                            .font(MusicTypography.metadata)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    if playback.waiting {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: stationActionSymbol(station))
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(Color.pulse)
                    }
                }
                .padding(12)
                .frame(width: 260, height: 84)
                .background(.primary.opacity(0.055), in: .rect(cornerRadius: 8))
                .contentShape(.rect(cornerRadius: 8))
            }
            if playback.canResumeMusic(using: client) {
                Button("继续播放原队列", systemImage: "list.bullet") {
                    playback.resumeMusic(using: client)
                }
                .buttonStyle(.glass)
            }
            if let issue = playback.issue {
                Label(issue, systemImage: "exclamationmark.circle")
                    .font(MusicTypography.body)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func featuredStations(_ stations: [RadioStation]) -> some View {
        ScrollView(.horizontal) {
            LazyHStack(alignment: .top, spacing: 16) {
                ForEach(Array(stations.enumerated()), id: \.element.id) { index, station in
                    stationButton(station) {
                        if let coverArt = station.coverArt, !coverArt.isEmpty {
                            Artwork(client: client, id: coverArt, size: 100, cornerRadius: 20,
                                    placeholderSymbol: "dot.radiowaves.left.and.right")
                                .overlay(alignment: .bottomTrailing) {
                                    if isCurrent(station) {
                                        Group {
                                            if playback.waiting {
                                                ProgressView().controlSize(.mini)
                                            } else {
                                                Image(systemName: stationActionSymbol(station))
                                                    .font(.system(size: 11, weight: .semibold))
                                            }
                                        }
                                            .frame(width: 14, height: 14)
                                            .padding(7)
                                            .glassEffect(.regular, in: Circle())
                                            .padding(5)
                                            .accessibilityHidden(true)
                                    }
                                }
                        } else {
                            VStack(spacing: 5) {
                                Text(station.name)
                                    .font(.system(size: 21, weight: .heavy))
                                    .foregroundStyle(tint(index))
                                    .lineLimit(2)
                                    .minimumScaleFactor(0.62)
                                    .multilineTextAlignment(.center)
                                    .frame(maxHeight: .infinity)
                                HStack(spacing: 4) {
                                    if isCurrent(station) && playback.waiting {
                                        ProgressView().controlSize(.mini)
                                    } else {
                                        Image(systemName: stationActionSymbol(station))
                                    }
                                    Text(isCurrent(station) ? status(for: station) : "直播")
                                }
                                .font(MusicTypography.metadata.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                            }
                            .padding(10)
                            .frame(width: 100, height: 100)
                            .background(.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 20))
                            .overlay {
                                RoundedRectangle(cornerRadius: 20).strokeBorder(
                                    isCurrent(station) ? tint(index).opacity(0.65) : Color.primary.opacity(0.08)
                                )
                            }
                            .contentShape(RoundedRectangle(cornerRadius: 20))
                        }
                    }
                }
            }
        }
        .contentMargins(.leading, contentInset, for: .scrollContent)
        .contentMargins(.trailing, contentInset + lyricsOverlayWidth, for: .scrollContent)
        .scrollIndicators(.never)
        .padding(.horizontal, -contentInset)
    }

    private func stationDirectory(_ stations: [RadioStation]) -> some View {
        ScrollView(.horizontal) {
            LazyHStack(alignment: .top, spacing: 24) {
                ForEach(Array(stride(from: 0, to: stations.count, by: 3)), id: \.self) { start in
                    VStack(spacing: 16) {
                        ForEach(start..<min(start + 3, stations.count), id: \.self) { index in
                            stationRow(stations[index], tint: tint(index))
                        }
                    }
                    .frame(width: 312)
                }
            }
        }
        .contentMargins(.leading, contentInset, for: .scrollContent)
        .contentMargins(.trailing, contentInset + lyricsOverlayWidth, for: .scrollContent)
        .scrollIndicators(.never)
        .padding(.horizontal, -contentInset)
    }

    private func stationRow(_ station: RadioStation, tint: Color) -> some View {
        HStack(spacing: 8) {
            stationButton(station) {
                HStack(spacing: 11) {
                    if let coverArt = station.coverArt, !coverArt.isEmpty {
                        Artwork(client: client, id: coverArt, size: 102, cornerRadius: 7,
                                placeholderSymbol: "dot.radiowaves.left.and.right")
                    } else {
                        Image(systemName: "dot.radiowaves.left.and.right")
                            .font(.system(size: 32, weight: .semibold))
                            .foregroundStyle(tint)
                            .frame(width: 102, height: 102)
                            .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 7))
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        Text(station.name).font(MusicTypography.metadata).lineLimit(2)
                        if isCurrent(station) || station.streamURL == nil {
                            Text(status(for: station))
                                .font(MusicTypography.metadata).foregroundStyle(.secondary)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            Menu {
                Button(stationActionTitle(station)) {
                    playback.toggleRadioStation(station)
                }
                .disabled(station.streamURL == nil)
                if isCurrent(station), playback.canResumeMusic(using: client) {
                    Button("继续播放原队列", systemImage: "list.bullet") {
                        playback.resumeMusic(using: client)
                    }
                }
                if let homePageURL = station.homePageURL {
                    Link("打开电台网站", destination: homePageURL)
                }
            } label: {
                Label("更多操作", systemImage: "ellipsis")
                    .labelStyle(.iconOnly)
                    .foregroundStyle(Color.primary)
            }
            .menuIndicator(.hidden)
            .menuStyle(.borderlessButton)
            .tint(Color.primary)
            .frame(width: 24)
            .accessibilityLabel("\(station.name)的更多操作")
        }
    }

    private func stationButton<Label: View>(_ station: RadioStation, @ViewBuilder label: () -> Label) -> some View {
        Button {
            playback.toggleRadioStation(station)
        } label: {
            label()
        }
        .buttonStyle(.plain)
        .disabled(station.streamURL == nil)
        .help(stationActionTitle(station))
        .accessibilityLabel(station.name)
        .accessibilityValue(stationSubtitle(station))
        .accessibilityAddTraits(isCurrent(station) ? .isSelected : [])
    }

    private func isCurrent(_ station: RadioStation) -> Bool {
        playback.isCurrentRadioStation(station)
    }

    private func stationActionTitle(_ station: RadioStation) -> String {
        RadioStationPresentation(station, playback: playback).actionTitle
    }

    private func status(for station: RadioStation) -> String {
        RadioStationPresentation(station, playback: playback).status
    }

    private func stationSubtitle(_ station: RadioStation) -> String {
        RadioStationPresentation(station, playback: playback).subtitle
    }

    private func stationActionSymbol(_ station: RadioStation) -> String {
        RadioStationPresentation(station, playback: playback).actionSymbol
    }

    private func tint(_ index: Int) -> Color {
        palette[index % palette.count]
    }
}

struct ScrollPageTrigger: ViewModifier {
    let page: Int
    let enabled: Bool
    var axis: Axis = .vertical
    var requiresHorizontalScroll = false
    let load: () -> Void
    @LocalState private var nearEnd = false

    func body(content: Content) -> some View {
        content
            .onScrollGeometryChange(for: Bool.self) { geometry in
                if axis == .horizontal {
                    (!requiresHorizontalScroll || geometry.visibleRect.minX > 1) &&
                        geometry.visibleRect.maxX >= geometry.contentSize.width - 160
                } else {
                    geometry.visibleRect.maxY >= geometry.contentSize.height - 160
                }
            } action: { _, value in
                nearEnd = value
            }
            .onChange(of: enabled && nearEnd ? page : nil, initial: true) {
                if enabled && nearEnd { load() }
            }
    }
}
