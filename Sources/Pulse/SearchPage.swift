import SwiftUI

private let searchResultInset: CGFloat = 34

private func uniqueSearchItems<Item: Identifiable>(_ items: [Item]) -> [Item] {
    var seen = Set<Item.ID>()
    return items.filter { seen.insert($0.id).inserted }
}

struct SearchPage: View {
    @Binding var draft: String
    @Binding var submitted: String
    @Binding var genre: MusicGenre?
    let client: Navidrome
    let playback: Playback
    let playlists: [MusicPlaylist]
    let openAlbum: (Album) -> Void
    let openArtist: (Artist) -> Void
    let openPlaylist: (MusicPlaylist) -> Void
    var isVisible = true
    @Binding var focusRequested: Bool
    @Environment(Library.self) private var library: Library?
    @Environment(\.colorScheme) private var colorScheme

    @State private var fieldFocused = false
    @State private var resultsScrollWidth: CGFloat = 0
    @State private var resultsViewportWidth: CGFloat = 0
    @State private var browseScrollWidth: CGFloat = 0
    @State private var browseViewportWidth: CGFloat = 0
    @State private var suggestions: SearchResults?
    @State private var suggestionQuery = ""
    @State private var suggestionScope: Int?
    @State private var selectedSuggestion: String?
    @State private var result: SearchResults?
    @State private var resultQuery = ""
    @State private var resultScope: Int?
    @State private var issue: String?
    @State private var retry = 0
    @State private var additionalSongs: [Song] = []
    @State private var nextSongOffset: Int?
    @State private var songPageRequest: SongPageRequest?
    @State private var songPageIssue: String?
    @State private var resultSection: ResultSection?
    @State private var artistPages = SearchShelfPages<Artist>()
    @State private var albumPages = SearchShelfPages<Album>()
    @State private var infoSongs: SongInfoSequence?
    @State private var newPlaylist: NewPlaylist?
    private struct NewPlaylist: Identifiable {
        let id = UUID()
        let songs: [Song]
    }
    @State private var editablePlaylists: Result<[MusicPlaylist], Error>?
    @State private var playlistRetry = 0
    @State private var addingToPlaylist = false
    @State private var playlistIssue: String?
    @State private var downloadedPlaylists: (revision: Int, items: [MusicPlaylist])?
    @State private var standaloneStations: (session: UUID, stations: [RadioStation])?
    @State private var favoriteIssue: String?
    @State private var albumAction: AlbumAction?
    @State private var albumActionIssue: String?

    private struct AlbumAction: Identifiable {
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
        let search: Request
    }

    private enum ResultSection: String {
        case bestResults = "最佳结果"
        case albums = "专辑"
        case songs = "歌曲"
    }

    private var query: String { draft.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var suggesting: Bool { isVisible && fieldFocused && !query.isEmpty && query != submitted }
    private var visibleSuggestions: SearchResults? {
        suggestionQuery == query && suggestionScope == downloadedScope ? suggestions : nil
    }
    private var suggestionHits: [SearchHit] {
        visibleSuggestions.map { topHits(in: $0, matching: query, limit: 24) } ?? []
    }
    private var downloadedScope: Int? {
        library?.restoredOffline == true ? library?.downloadRevision : nil
    }

    private var resultsScrollerInset: CGFloat {
        guard resultsViewportWidth > 0 else { return 0 }
        return min(17, max(0, resultsScrollWidth - resultsViewportWidth))
    }

    private func shelfDimension(from narrow: CGFloat, to wide: CGFloat) -> CGFloat {
        let width = resultsScrollWidth > 0 ? resultsScrollWidth : 1000
        let progress = min(1, max(0, (width - 742) / (1000 - 742)))
        return (narrow + (wide - narrow) * progress).rounded()
    }
    private struct Request: Hashable {
        let query: String
        let retry: Int
        let scope: Int?
    }

    private var submittedRequest: Request {
        Request(query: submitted, retry: retry, scope: downloadedScope)
    }

    private struct SongPageRequest: Equatable {
        let id = UUID()
        let query: String
        let offset: Int
    }

    var body: some View {
        GeometryReader { geometry in
            let showsBack = isVisible && (genre != nil || resultSection != nil)
            let inset: CGFloat = showsBack ? LibraryBackButton.leadingInset + 44 : 16
            let fieldWidth = min(394, max(0, geometry.size.width - 2 * inset))
            let headerHeight = Self.windowDragStripHeight + Self.toolbarHeight
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .safeAreaBar(edge: .top, spacing: 0) {
                    // Reserve scroll space without putting the field editor in the bar.
                    Color.clear.frame(height: headerHeight).allowsHitTesting(false)
                }
                .scrollEdgeEffectStyle(.soft, for: .top)
                .overlay(alignment: .top) {
                    if suggesting && !suggestionHits.isEmpty {
                        suggestionPanel(maxHeight: max(26, min(506, geometry.size.height - headerHeight - 38)))
                            .frame(width: fieldWidth)
                            .padding(.top, headerHeight)
                    }
                }
                .overlay(alignment: .top) {
                    VStack(spacing: 0) {
                        WindowDragRegion().frame(height: Self.windowDragStripHeight)
                        toolbar(fieldWidth: fieldWidth, showsBack: showsBack)
                    }
                    .background(.regularMaterial)
                }
        }
        .onChange(of: isVisible, initial: true) {
            fieldFocused = isVisible && submitted.isEmpty && genre == nil
        }
        .onChange(of: focusRequested, initial: true) {
            guard focusRequested, isVisible else { return }
            fieldFocused = true
            focusRequested = false
        }
        .onExitCommand { fieldFocused = false }
        .onChange(of: suggesting) {
            if !suggesting { selectedSuggestion = nil }
        }
        .onChange(of: query) { selectedSuggestion = nil }
        .onChange(of: downloadedScope) { selectedSuggestion = nil }
        .onChange(of: downloadedScope != nil) { genre = nil }
        .task(id: downloadedScope) {
            if let revision = downloadedScope {
                downloadedPlaylists = (revision, OfflineAudio.playlistSnapshots(using: client))
            } else {
                downloadedPlaylists = nil
            }
        }
        .task(id: isVisible && downloadedScope == nil ? client.sessionID : nil) {
            guard isVisible, downloadedScope == nil else { return }
            if let library {
                _ = try? await library.loadRadioDirectory(using: client)
            } else if standaloneStations?.session != client.sessionID,
                      let stations = try? await client.radioStations(), !Task.isCancelled {
                standaloneStations = (client.sessionID, stations)
            }
        }
        .sheet(item: $infoSongs) { $0.view(using: client) }
        .sheet(item: $newPlaylist) { PlaylistCreationSheet(client: client, songs: $0.songs) }
        .task(id: canEditSearchPlaylists && isVisible && !submitted.isEmpty
              ? [library?.playlistRevision ?? 0, playlistRetry] : nil) {
            guard canEditSearchPlaylists, isVisible, !submitted.isEmpty else { return }
            editablePlaylists = nil
            do {
                let playlists = try await client.editablePlaylists()
                try Task.checkCancellation()
                guard canEditSearchPlaylists else { return }
                editablePlaylists = .success(playlists)
            } catch {
                if !Task.isCancelled, canEditSearchPlaylists { editablePlaylists = .failure(error) }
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
        .task(id: Request(query: suggesting ? query : "", retry: 0, scope: downloadedScope)) {
            guard suggesting else { return }
            let requested = query
            let scope = downloadedScope
            suggestions = nil
            suggestionQuery = requested
            suggestionScope = scope
            do {
                try await Task.sleep(for: .milliseconds(250))
                let found = try await search(requested, scope: scope)
                try Task.checkCancellation()
                guard suggesting, query == requested, downloadedScope == scope else { return }
                suggestions = found
            } catch {
                // Enter submits the query and provides a retryable error.
            }
        }
        .task(id: isVisible ? albumAction?.id : nil) {
            guard isVisible, let albumAction else { return }
            await runAlbumAction(albumAction)
        }
        .alert("无法播放专辑", isPresented: Binding(get: { albumActionIssue != nil },
                                                     set: { if !$0 { albumActionIssue = nil } })) {
            Button("好", role: .cancel) { albumActionIssue = nil }
        } message: { Text(albumActionIssue ?? "") }
        .task(id: submittedRequest) { [request = submittedRequest] in
            await loadSubmittedResults(request)
        }
    }

    private func loadSubmittedResults(_ request: Request) async {
        guard !Task.isCancelled, request == submittedRequest else { return }
        let requested = request.query
        let scope = request.scope
        resultQuery = requested
        resultScope = scope
        issue = nil
        result = nil
        artistPages = SearchShelfPages()
        albumPages = SearchShelfPages()
        additionalSongs = []
        nextSongOffset = nil
        songPageRequest = nil
        songPageIssue = nil
        resultSection = nil
        guard !requested.isEmpty else {
            resultQuery = ""
            return
        }
        do {
            if suggestionQuery == requested, suggestionScope == scope, let suggestions {
                result = suggestions
            } else {
                let found = try await search(requested, scope: scope)
                try Task.checkCancellation()
                guard request == submittedRequest else { return }
                result = found
            }
            let initialSongCount = result?.song?.count ?? 0
            nextSongOffset = scope == nil && initialSongCount == Navidrome.searchSongLimit ? initialSongCount : nil
            resultQuery = requested
            resultScope = scope
        } catch {
            if !Task.isCancelled, request == submittedRequest {
                issue = error.localizedDescription
            }
        }
    }

    private func search(_ query: String, scope: Int?) async throws -> SearchResults {
        if scope != nil { return OfflineAudio.search(query, using: client) }
        return try await client.search(query)
    }

    private static let windowDragStripHeight: CGFloat = 32
    private static let toolbarHeight: CGFloat = 52

    private func toolbar(fieldWidth: CGFloat, showsBack: Bool) -> some View {
        GlassEffectContainer(spacing: 4) {
            ZStack {
                searchField
                    .frame(width: fieldWidth)
                if showsBack {
                    HStack {
                        LibraryBackButton {
                            genre = nil
                            resultSection = nil
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.leading, LibraryBackButton.leadingInset)
                }
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: Self.toolbarHeight)
    }

    private var searchField: some View {
        HStack(spacing: 7) {
            Button("搜索", systemImage: "magnifyingglass") { fieldFocused = true }
                .buttonStyle(.plain)
                .labelStyle(.iconOnly)
                .foregroundStyle(.secondary)
            NativeLibrarySearchField(prompt: "搜索", text: $draft, focused: $fieldFocused,
                                     onSubmit: submitSuggestion,
                                     onMove: moveSuggestion,
                                     onCancel: { fieldFocused = false })
                .frame(height: 20)
                .reservesPlaybackKeys(while: fieldFocused)
                .onChange(of: draft) {
                    selectedSuggestion = nil
                    if query.isEmpty { submitted = "" }
                }
            if !draft.isEmpty {
                LibraryFindClearButton {
                    draft = ""
                    submitted = ""
                    fieldFocused = true
                }
            }
        }
        .font(MusicTypography.body)
        .padding(.horizontal, 12)
        .frame(maxWidth: 394)
        .frame(height: 36)
        .glassEffect(.regular, in: Capsule())
        .overlay {
            if fieldFocused {
                Capsule(style: .circular)
                    .strokeBorder(colorScheme == .dark ? Color.musicRed :
                                  Color(.sRGB, red: 250 / 255, green: 152 / 255, blue: 150 / 255),
                                  lineWidth: 3)
                    .padding(-3)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }

    private func suggestionPanel(maxHeight: CGFloat) -> some View {
        let presentedQuery = query
        let presentedScope = downloadedScope
        let hits = suggestionHits
        return ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    suggestionRow(presentedQuery, subtitle: nil, symbol: "magnifyingglass", id: "query") {
                        guard query == presentedQuery, downloadedScope == presentedScope else { return }
                        submit()
                    }
                    .id("query")
                    if let suggestions = visibleSuggestions {
                        ForEach(hits) { hit in
                            suggestionRow(hit.title, subtitle: hit.subtitle, symbol: hit.symbol,
                                          artwork: hit.artwork, id: hit.id) {
                                guard query == presentedQuery, downloadedScope == presentedScope,
                                      suggestionHits.contains(where: { $0.id == hit.id }) else { return }
                                submit(hit: hit, suggestions: suggestions)
                            }
                            .overlay(alignment: .top) {
                                Divider().padding(.leading, 62).padding(.trailing, 8)
                            }
                            .id(hit.id)
                        }
                    }
                }
            }
            .frame(height: min(maxHeight, CGFloat(26 + hits.count * 62)))
            .scrollBounceBehavior(.basedOnSize)
            .scrollIndicators(26 + hits.count * 62 > Int(maxHeight) ? .automatic : .hidden)
            .onChange(of: selectedSuggestion) { _, selection in
                if let selection { proxy.scrollTo(selection) }
            }
            .onChange(of: maxHeight) {
                if let selectedSuggestion { proxy.scrollTo(selectedSuggestion) }
            }
            .onChange(of: presentedQuery) { proxy.scrollTo("query", anchor: .top) }
        }
        .padding(7)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 18))
    }

    private func suggestionRow(_ title: String, subtitle: String?, symbol: String,
                               artwork: String? = nil, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if let artwork {
                    Artwork(client: client, id: artwork, size: 46, cornerRadius: 6, placeholderSymbol: symbol)
                } else {
                    Image(systemName: symbol).frame(width: subtitle == nil ? 20 : 46)
                        .foregroundStyle(.secondary)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(MusicTypography.itemTitle)
                    if let subtitle {
                        Text(subtitle).font(MusicTypography.metadata).foregroundStyle(.secondary)
                    }
                }
                .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .frame(height: subtitle == nil ? 26 : 62)
            .background(selectedSuggestion == id ? Color.primary.opacity(0.10) : Color.clear,
                        in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selectedSuggestion == id ? .isSelected : [])
    }

    private func moveSuggestion(by direction: Int) -> Bool {
        guard suggesting, !suggestionHits.isEmpty else { return false }
        let options = ["query"] + suggestionHits.map(\.id)
        let current = selectedSuggestion.flatMap { options.firstIndex(of: $0) }
        let next = current.map { min(options.count - 1, max(0, $0 + direction)) }
            ?? (direction > 0 ? 0 : options.count - 1)
        selectedSuggestion = options[next]
        return true
    }

    private func submitSuggestion() {
        guard suggesting, let selectedSuggestion, let results = visibleSuggestions,
              let hit = suggestionHits.first(where: { $0.id == selectedSuggestion }) else {
            submit()
            return
        }
        submit(hit: hit, suggestions: results)
    }

    private func submit(hit: SearchHit, suggestions: SearchResults) {
        submit()
        activate(hit, in: suggestions)
    }

    @ViewBuilder private var content: some View {
        if submitted.isEmpty {
            let localOnly = downloadedScope != nil
            LibraryResource(empty: localOnly ? "已下载音乐暂无类型" : "曲库暂无音乐类型",
                            icon: "square.grid.2x2", load: { [client] in
                if localOnly { return OfflineAudio.genres(from: OfflineAudio.downloadedSongs(using: client)) }
                return try await client.genres()
            }) { genres in
                let scrollerInset = browseViewportWidth > 0 ? min(17, max(0, browseScrollWidth - browseViewportWidth)) : 0
                let spacing = (16 + 4 * min(1, max(0, (browseScrollWidth - 742) / 258))).rounded()
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("类别浏览").font(MusicTypography.sectionTitle)
                            .padding(.leading, 8)
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 146), spacing: spacing)], spacing: 16) {
                            ForEach(genres.sorted { $0.value.localizedStandardCompare($1.value) == .orderedAscending }) { item in
                                Button {
                                    fieldFocused = false
                                    self.genre = item
                                } label: {
                                    SearchGenreTile(genre: item, client: client, color: genreColor(item.value),
                                                    localOnly: localOnly)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.trailing, -scrollerInset)
                    }
                    .padding(.horizontal, 34)
                    .padding(.top, 16)
                    .padding(.bottom, 20)
                }
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { browseScrollWidth = $0 }
                .onScrollGeometryChange(for: CGFloat.self) { $0.contentSize.width } action: { _, width in
                    browseViewportWidth = width
                }
            }
            .id(downloadedScope)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .opacity(genre == nil ? 1 : 0)
            .disabled(genre != nil)
            .allowsHitTesting(genre == nil)
            .accessibilityHidden(genre != nil)
            .overlay {
                if let genre {
                    GenreSearchPage(genre: genre, client: client, openAlbum: openAlbum,
                                    paginationEnabled: isVisible, playback: playback,
                                    downloadedTracks: localOnly
                                        ? OfflineAudio.downloadedSongs(using: client).filter(genre.contains) : nil)
                        .id(genre.id)
                }
            }
        } else if resultQuery == submitted, resultScope == downloadedScope, let issue {
            ContentUnavailableView {
                Label("搜索失败", systemImage: "wifi.exclamationmark")
            } description: {
                Text(issue)
            } actions: {
                Button("重试") { retry += 1 }
            }
        } else if resultQuery == submitted, resultScope == downloadedScope, let result {
            resultsPage(result)
        } else {
            ProgressView().controlSize(.small)
        }
    }

    private func genreColor(_ name: String) -> Color {
        let palette: [Color] = [.indigo, .purple, .teal, .pink, .blue, .brown]
        let index = name.utf8.reduce(0) { ($0 + Int($1)) % palette.count }
        return palette[index]
    }

    @ViewBuilder private func resultsPage(_ result: SearchResults) -> some View {
        let request = submittedRequest
        let requestedQuery = resultQuery
        let hits = topHits(in: result, matching: requestedQuery)
        let artists = result.artist ?? []
        let albums = result.album ?? []
        let songs = uniqueSearchItems((result.song ?? []) + additionalSongs)
        let foundPlaylists = matchingPlaylists(requestedQuery)
        let artistSize = shelfDimension(from: 119, to: 135)
        if hits.isEmpty {
            ContentUnavailableView("未找到结果", systemImage: "magnifyingglass",
                                   description: Text("试试其他歌曲、专辑或艺人名称。"))
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    VStack(alignment: .leading, spacing: 12) {
                        SearchSectionButton(title: ResultSection.bestResults.rawValue) { resultSection = .bestResults }
                            .padding(.leading, 8)
                        bestResultsGrid(hits, for: request, rowLimit: 2)
                            .padding(.trailing, -resultsScrollerInset)
                    }
                    if !artists.isEmpty {
                        SearchResultShelf(title: "艺人", initial: artists, pageSize: Navidrome.searchArtistLimit, pages: $artistPages,
                                          horizontalSpacing: shelfDimension(from: 16, to: 20),
                                          paginationEnabled: downloadedScope == nil && isVisible && resultSection == nil) {
                            try await client.searchArtists(requestedQuery, offset: $0)
                        } cell: { artist in
                            Button { openArtist(artist) } label: {
                                VStack(spacing: 6) {
                                    Artwork(client: client, id: artist.coverArt, size: artistSize)
                                        .clipShape(Circle())
                                    Text(artist.name).font(MusicTypography.body)
                                        .multilineTextAlignment(.center)
                                        .lineLimit(2, reservesSpace: true)
                                }
                                .frame(width: artistSize)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    if !albums.isEmpty {
                        albumResults(albums, expanded: false)
                    }
                    if !foundPlaylists.isEmpty {
                        playlistResults(foundPlaylists)
                    }
                    if !songs.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            SearchSectionButton(title: "歌曲") { resultSection = .songs }
                            songResults(songs, for: request)
                        }
                    }
                }
                .padding(.horizontal, searchResultInset)
                .padding(.top, 16)
                .padding(.bottom, 20)
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { resultsScrollWidth = $0 }
            .onScrollGeometryChange(for: CGFloat.self) { $0.contentSize.width } action: { _, width in
                resultsViewportWidth = width
            }
            .modifier(songPageTrigger(enabled: resultSection == nil))
            .opacity(resultSection == nil ? 1 : 0)
            .disabled(resultSection != nil)
            .allowsHitTesting(resultSection == nil)
            .accessibilityHidden(resultSection != nil)
            .overlay {
                switch resultSection {
                case .bestResults:
                    ScrollView {
                        VStack(alignment: .leading, spacing: 16) {
                            Text(ResultSection.bestResults.rawValue).font(MusicTypography.pageTitle)
                            bestResultsGrid(hits, for: request)
                        }
                        .padding(20)
                    }
                case .albums:
                    albumResults(albums, expanded: true)
                case .songs:
                    ScrollView {
                        VStack(alignment: .leading, spacing: 16) {
                            Text("歌曲").font(MusicTypography.pageTitle)
                            songResults(songs, for: request)
                        }
                        .padding(20)
                    }
                    .modifier(songPageTrigger(enabled: true))
                case nil:
                    EmptyView()
                }
            }
            .task(id: songPageRequest) { [songPageRequest] in
                if let songPageRequest { await loadMoreSongs(songPageRequest) }
            }
            .id(Request(query: submitted, retry: 0, scope: downloadedScope))
        }
    }

    private func bestResultsGrid(_ hits: [SearchHit], for request: Request, rowLimit: Int? = nil) -> some View {
        SearchBestResultsGrid(hits: hits, rowLimit: rowLimit) { hit in
            bestResultCard(hit, for: request)
        }
    }

    private func bestResultCard(_ hit: SearchHit, for request: Request) -> some View {
        let card = Button { activateResult(hit, for: request) } label: {
            HStack(spacing: 12) {
                Artwork(client: client, id: hit.artwork, size: 42, cornerRadius: 5, placeholderSymbol: hit.symbol)
                    .clipShape(hit.isArtist ? AnyShape(Circle()) : AnyShape(RoundedRectangle(cornerRadius: 5)))
                VStack(alignment: .leading, spacing: 2) {
                    Text(hit.title).font(.system(size: 15))
                    Text(hit.subtitle).font(.system(size: 12)).foregroundStyle(.secondary)
                }
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                if hit.opensDetail {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        return HStack(spacing: 6) {
            switch hit {
            case .song(let song):
                card.draggable(QueueDrop.song(song, using: client))
                searchSongMenu(song) { activateResult(hit, for: request) }
            case .album(let album):
                card.draggable(QueueDrop.album(album, using: client))
                    .contextMenu { albumPlaybackMenu(album, search: request) }
            case .station(let station):
                card
                searchStationMenu(station)
            default:
                card
            }
        }
        .padding(.leading, 14)
        .padding(.trailing, 10)
        .frame(height: 80)
        .background(Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.12),
                    in: RoundedRectangle(cornerRadius: 10))
    }

    private func songPageTrigger(enabled: Bool) -> ScrollPageTrigger {
        ScrollPageTrigger(page: nextSongOffset ?? 0,
                          enabled: downloadedScope == nil && isVisible && enabled && nextSongOffset != nil &&
                            songPageRequest == nil && songPageIssue == nil,
                          load: requestMoreSongs)
    }

    @ViewBuilder private func songResults(_ songs: [Song], for request: Request) -> some View {
        LazyVStack(spacing: 0) {
            ForEach(Array(songs.enumerated()), id: \.element.id) { index, song in
                let play: () -> Void = { activateResult(.song(song), for: request) }
                HStack(spacing: 10) {
                    Button(action: play) {
                        HStack(spacing: 10) {
                            Artwork(client: client, id: song.coverArt, size: 36, cornerRadius: 5)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(song.title).font(MusicTypography.itemTitle)
                                Text(song.artist ?? "未知艺人").font(MusicTypography.metadata).foregroundStyle(.secondary)
                            }
                            .lineLimit(1)
                            Spacer(minLength: 0)
                            Color.clear.frame(width: 15, height: 16)
                                .overlay {
                                    if song.id == playback.currentLibrarySongID(using: client) && playback.playing && !playback.waiting {
                                        TrackPlaybackIndicator()
                                    }
                                }
                                .accessibilityHidden(true)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .draggable(QueueDrop.song(song, using: client))
                    Text(song.duration.map { clockText(Double($0)) } ?? "—")
                        .font(MusicTypography.metadata.monospacedDigit())
                        .foregroundStyle(.secondary)
                    searchSongMenu(song, songs: songs, index: index, play: play)
                }
                .padding(.horizontal, 8)
                .frame(height: 48)
                .background(Color.primary.opacity(index.isMultiple(of: 2) ? 0.04 : 0),
                            in: RoundedRectangle(cornerRadius: 6))
            }
        }
        if let songPageIssue {
            Text(songPageIssue).foregroundStyle(.secondary)
            Button("重试") { requestMoreSongs() }
        } else if songPageRequest != nil {
            ProgressView().controlSize(.small).frame(maxWidth: .infinity)
        }
    }

    private func searchSongMenu(_ song: Song, songs: [Song]? = nil, index: Int = 0,
                                play: @escaping () -> Void) -> some View {
        Menu {
            Button("播放", action: play)
            TrackMenuItems(song: song, client: client, playback: playback,
                           showInfo: { infoSongs = SongInfoSequence(songs: songs ?? [song], index: index) },
                           reportError: { favoriteIssue = $0 },
                           playlistDestination: PlaylistDestinationMenu(
                               playlists: editablePlaylists,
                               create: {
                                   if canEditSearchPlaylists && !addingToPlaylist { newPlaylist = NewPlaylist(songs: [song]) }
                               },
                               add: { id in Task { await addSearchSongs([song], to: id) } },
                               retry: { playlistRetry += 1 }
                           ))
        } label: {
            Label("更多", systemImage: "ellipsis").labelStyle(.iconOnly)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
    }

    private func searchStationMenu(_ station: RadioStation) -> some View {
        let presentation = RadioStationPresentation(station, playback: playback)
        return Menu {
            Button(presentation.actionTitle) { playback.toggleRadioStation(station) }
            if presentation.isCurrent && playback.canResumeMusic(using: client) {
                Button("继续播放原队列", systemImage: "list.bullet") {
                    playback.resumeMusic(using: client)
                }
            }
            if let website = station.homePageURL {
                Link("打开电台网站", destination: website)
            }
        } label: {
            Label("更多电台操作", systemImage: "ellipsis").labelStyle(.iconOnly)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
    }

    private var canEditSearchPlaylists: Bool {
        guard let library else { return false }
        return !library.restoredOffline && library.client?.sessionID == client.sessionID
    }

    private func addSearchSongs(_ songs: [Song], to playlistID: String) async {
        guard canEditSearchPlaylists, !addingToPlaylist else { return }
        addingToPlaylist = true
        defer { addingToPlaylist = false }
        do {
            try await client.addToPlaylist(id: playlistID, songIDs: songs.map(\.id))
            if canEditSearchPlaylists { library?.playlistRevision += 1 }
        } catch {
            if canEditSearchPlaylists { playlistIssue = error.localizedDescription }
        }
    }

    private func albumResults(_ albums: [Album], expanded: Bool) -> some View {
        let requestedQuery = resultQuery
        let request = submittedRequest
        let coverSize = shelfDimension(from: 152, to: 166)
        return SearchResultShelf(title: "专辑", initial: albums, pageSize: Navidrome.searchAlbumLimit, pages: $albumPages,
                          axis: expanded ? .vertical : .horizontal,
                          horizontalSpacing: shelfDimension(from: 16, to: 20),
                          paginationEnabled: downloadedScope == nil && isVisible && (expanded || resultSection == nil),
                          loadsPages: !expanded,
                          openSection: expanded ? nil : { resultSection = .albums }) {
            try await client.searchAlbums(requestedQuery, offset: $0)
        } cell: { album in
            Button { openAlbum(album) } label: {
                VStack(alignment: .leading, spacing: 5) {
                    Artwork(client: client, id: album.coverArt, size: expanded ? nil : coverSize, cornerRadius: 7)
                    Text(album.name).font(MusicTypography.body).lineLimit(2)
                    Text(album.artist ?? "未知艺人")
                        .font(MusicTypography.metadata).foregroundStyle(.secondary).lineLimit(1)
                }
                .frame(maxWidth: expanded ? .infinity : coverSize, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .draggable(QueueDrop.album(album, using: client))
            .contextMenu { albumPlaybackMenu(album, search: request) }
        }
    }

    @ViewBuilder private func albumPlaybackMenu(_ album: Album, search: Request) -> some View {
        Button("播放", systemImage: "play.fill") { requestAlbumAction(album, mode: .play, search: search) }
        Button("随机播放", systemImage: "shuffle") { requestAlbumAction(album, mode: .shuffle, search: search) }
        Button("插播") { requestAlbumAction(album, mode: .next, search: search) }
        Divider()
        PlaylistDestinationMenu(playlists: editablePlaylists, create: {
            requestAlbumAction(album, mode: .createPlaylist, search: search)
        }, add: { id in
            requestAlbumAction(album, mode: .addToPlaylist(id), search: search)
        }, retry: {
            playlistRetry += 1
        }, isAvailable: canEditSearchPlaylists && !addingToPlaylist)
        if let library {
            Divider()
            let favorite = library.isAlbumFavorite(album)
            Button(favorite ? "取消喜爱" : "喜爱", systemImage: favorite ? "star.slash" : "star") {
                Task { await toggleSearchAlbumFavorite(album, search: search) }
            }
            .disabled(!canEditSearchPlaylists || library.albumFavoritesSaving.contains(album.id))
        }
    }

    private func toggleSearchAlbumFavorite(_ album: Album, search: Request) async {
        guard isVisible, search == submittedRequest, canEditSearchPlaylists, let library else { return }
        do {
            try await library.toggleAlbumFavorite(album, using: client)
        } catch {
            if isVisible, search == submittedRequest, canEditSearchPlaylists {
                favoriteIssue = error.localizedDescription
            }
        }
    }

    private func requestAlbumAction(_ album: Album, mode: AlbumAction.Mode, search: Request) {
        guard isVisible, search == submittedRequest, !addingToPlaylist,
              !mode.editsPlaylists || canEditSearchPlaylists else { return }
        albumActionIssue = nil
        albumAction = AlbumAction(album: album, mode: mode, playbackItemID: playback.itemID, search: search)
    }

    private func runAlbumAction(_ request: AlbumAction) async {
        defer { if albumAction?.id == request.id { albumAction = nil } }
        do {
            let editsPlaylists = request.mode.editsPlaylists
            let downloadsOnly = !editsPlaylists && request.search.scope != nil
            let tracks = try await QueueDrop.album(request.album, using: client)
                .songs(using: client, downloadedOnly: downloadsOnly)
            try Task.checkCancellation()
            guard albumAction?.id == request.id, isVisible, request.search == submittedRequest,
                  library == nil || library?.client?.sessionID == client.sessionID,
                  editsPlaylists ? canEditSearchPlaylists : playback.itemID == request.playbackItemID else { return }
            if editsPlaylists {
                guard !tracks.isEmpty else { throw PulseError(message: "这张专辑暂无曲目。") }
                switch request.mode {
                case .createPlaylist: newPlaylist = NewPlaylist(songs: tracks)
                case .addToPlaylist(let id): await addSearchSongs(tracks, to: id)
                default: break
                }
                return
            }
            let indices = library?.scopedSongIndices(tracks, using: client) ?? Array(tracks.indices)
            guard !indices.isEmpty else { throw PulseError(message: "这张专辑暂无可用的曲目。") }
            let songs = indices.map { tracks[$0] }
            let origins = QueueEntry.AlbumTrack.origins(albumID: request.album.id, songs: tracks)
            let albumTracks = downloadsOnly ? nil : indices.map { origins[$0] }
            switch request.mode {
            case .play: playback.play(songs, using: client, albumTracks: albumTracks)
            case .shuffle: playback.playShuffled(songs, using: client, albumTracks: albumTracks)
            case .next: playback.enqueue(songs, next: true, using: client, albumTracks: albumTracks)
            case .createPlaylist, .addToPlaylist: break
            }
        } catch {
            if !Task.isCancelled, albumAction?.id == request.id, request.search == submittedRequest {
                if request.mode.editsPlaylists { playlistIssue = error.localizedDescription }
                else { albumActionIssue = error.localizedDescription }
            }
        }
    }

    private func playlistResults(_ playlists: [MusicPlaylist]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("播放列表").font(MusicTypography.sectionTitle)
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 20) {
                    ForEach(playlists) { playlist in
                        Button { openPlaylist(playlist) } label: {
                            VStack(alignment: .leading, spacing: 5) {
                                Artwork(client: client, id: playlist.coverArt, size: 166, cornerRadius: 7)
                                Text(playlist.name).font(MusicTypography.body).lineLimit(2)
                                if let owner = playlist.owner {
                                    Text(owner).font(MusicTypography.metadata).foregroundStyle(.secondary).lineLimit(1)
                                }
                            }
                            .frame(width: 166, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .scrollIndicators(.never)
        }
    }

    private func requestMoreSongs() {
        guard downloadedScope == nil, submitted == resultQuery, resultScope == nil,
              songPageRequest == nil, let nextSongOffset else { return }
        songPageIssue = nil
        songPageRequest = SongPageRequest(query: submitted, offset: nextSongOffset)
    }

    private func loadMoreSongs(_ request: SongPageRequest) async {
        defer {
            if songPageRequest == request { songPageRequest = nil }
        }
        var offset = request.offset
        do {
            var known = Set(((result?.song ?? []) + additionalSongs).map(\.id))
            for _ in 0..<3 {
                let page = try await client.songs(offset: offset, count: Navidrome.searchSongLimit, query: request.query)
                try Task.checkCancellation()
                guard songPageRequest == request, submitted == request.query, downloadedScope == nil else { return }
                let additions = page.filter { known.insert($0.id).inserted }
                additionalSongs += additions
                offset += page.count
                nextSongOffset = page.count == Navidrome.searchSongLimit ? offset : nil
                if !additions.isEmpty || nextSongOffset == nil { return }
            }
            songPageIssue = "连续几页没有新歌曲。可重试以继续加载。"
        } catch {
            if !Task.isCancelled, songPageRequest == request, submitted == request.query, downloadedScope == nil {
                songPageIssue = error.localizedDescription
            }
        }
    }

    private func submit() {
        guard !query.isEmpty else { return }
        if submitted == query && issue != nil { retry += 1 }
        draft = query
        genre = nil
        resultSection = nil
        submitted = query
        selectedSuggestion = nil
        fieldFocused = false
    }

    private func activateResult(_ hit: SearchHit, for request: Request) {
        guard isVisible, request == submittedRequest, resultQuery == request.query,
              resultScope == request.scope, issue == nil, let result,
              library.map({ $0.client?.sessionID == client.sessionID }) ?? true else { return }
        activate(hit, in: result, additionalSongs: additionalSongs)
    }

    private func activate(_ hit: SearchHit, in result: SearchResults, additionalSongs: [Song] = []) {
        switch hit {
        case .artist(let artist): openArtist(artist)
        case .album(let album): openAlbum(album)
        case .playlist(let playlist): openPlaylist(playlist)
        case .station(let station): playback.toggleRadioStation(station)
        case .song(let song):
            let found = uniqueSearchItems((result.song ?? []) + additionalSongs)
            let songs = library?.scopedSongs(found, using: client) ?? found
            if let index = songs.firstIndex(where: { $0.id == song.id }) {
                playback.play(songs, at: index, using: client)
            }
        }
    }

    private func matchingPlaylists(_ query: String) -> [MusicPlaylist] {
        guard !query.isEmpty else { return [] }
        let available: [MusicPlaylist]
        if let revision = downloadedScope {
            available = downloadedPlaylists?.revision == revision ? downloadedPlaylists?.items ?? [] : []
        } else {
            available = playlists
        }
        return uniqueSearchItems(available.filter { $0.name.localizedStandardContains(query) })
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private func topHits(in result: SearchResults, matching query: String, limit: Int? = nil) -> [SearchHit] {
        let stations = downloadedScope == nil && !query.isEmpty
            ? uniqueSearchItems((library?.radioDirectory(using: client) ??
                (standaloneStations?.session == client.sessionID ? standaloneStations?.stations : nil) ?? [])
                .filter { $0.streamURL != nil && $0.name.localizedStandardContains(query) }) : []
        let groups = [
            uniqueSearchItems(result.artist ?? []).map(SearchHit.artist),
            uniqueSearchItems(result.album ?? []).map(SearchHit.album),
            uniqueSearchItems(result.song ?? []).map(SearchHit.song),
            matchingPlaylists(query).map(SearchHit.playlist),
            stations.map(SearchHit.station)
        ]
        let rowCount = groups.map(\.count).max() ?? 0
        let hitCount = limit ?? groups.reduce(0) { $0 + $1.count }
        return (0..<min(rowCount, hitCount)).flatMap { index in
            groups.compactMap { $0.indices.contains(index) ? $0[index] : nil }
        }.prefix(hitCount).map { $0 }
    }
}

private struct SearchBestResultsGrid<Content: View>: View {
    let hits: [SearchHit]
    let rowLimit: Int?
    @ViewBuilder let content: (SearchHit) -> Content
    @State private var width: CGFloat = 932

    var body: some View {
        let gap: CGFloat = width < 800 ? 16 : 20
        let minimum: CGFloat = 194
        let columns = max(1, Int((width + gap) / (minimum + gap)))
        let visible = hits.prefix(rowLimit.map { $0 * columns } ?? hits.count)
        LazyVGrid(columns: [GridItem(.adaptive(minimum: minimum), spacing: gap)], spacing: gap) {
            ForEach(visible, content: content)
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    }
}

private struct SearchGenreTile: View {
    let genre: MusicGenre
    let client: Navidrome
    let color: Color
    let localOnly: Bool
    @Environment(Library.self) private var library: Library?
    @State private var cover: NSImage?

    var body: some View {
        RoundedRectangle(cornerRadius: 10)
            .fill(color.gradient)
            .aspectRatio(16.0 / 9, contentMode: .fit)
            .overlay {
                if let cover {
                    GeometryReader { geometry in
                        Image(nsImage: cover)
                            .resizable()
                            .scaledToFill()
                            .frame(width: geometry.size.width, height: geometry.size.height)
                            .clipped()
                            .saturation(0)
                            .opacity(0.68)
                            .blendMode(.multiply)
                    }
                    LinearGradient(colors: [.clear, .black.opacity(0.35)], startPoint: .center, endPoint: .bottom)
                }
            }
            .overlay(alignment: .bottomLeading) {
                Text(genre.value)
                    .font(MusicTypography.itemTitle)
                    .foregroundStyle(.white)
                    .lineLimit(2)
                    .padding(12)
            }
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .accessibilityLabel(genre.value)
            .task(id: genre) {
                if localOnly {
                    cover = genre.localCoverArt
                        .flatMap { OfflineAudio.artworkData(id: $0, using: client) }
                        .flatMap { NSImage(data: $0) }
                    return
                }
                let knownCover = library?.albums.first {
                    $0.genre?.caseInsensitiveCompare(genre.value) == .orderedSame && $0.coverArt != nil
                }?.coverArt
                let coverID: String?
                if let knownCover {
                    coverID = knownCover
                } else {
                    let albums = try? await client.albums(in: genre, offset: 0, count: 4)
                    coverID = albums?.compactMap(\.coverArt).first
                }
                guard let coverID, !Task.isCancelled else { return }
                let image = await ArtworkImages.load(id: coverID, size: 448, using: client)
                if !Task.isCancelled { cover = image }
            }
    }
}

struct SearchSectionButton: View {
    let title: String
    var titleFont = MusicTypography.sectionTitle
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            HStack(spacing: 5) {
                Text(title).font(titleFont)
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
        }
        .buttonStyle(.plain)
    }
}

private struct SearchShelfPageRequest: Equatable {
    let id = UUID()
    let offset: Int
}

private struct SearchShelfPages<Item> {
    var additions: [Item] = []
    var nextOffset: Int?
    var request: SearchShelfPageRequest?
    var reachedEnd = false
    var issue: String?
}

private struct SearchResultShelf<Item: Identifiable, Cell: View>: View {
    let title: String
    let initial: [Item]
    let pageSize: Int
    @Binding var pages: SearchShelfPages<Item>
    var axis: Axis = .horizontal
    var horizontalSpacing: CGFloat = 20
    var paginationEnabled = true
    // The overview remains mounted while the expanded albums grid is visible.
    var loadsPages = true
    var openSection: (() -> Void)?
    let load: (Int) async throws -> [Item]
    @ViewBuilder let cell: (Item) -> Cell

    private var offset: Int { pages.nextOffset ?? initial.count }
    private var hasMore: Bool { initial.count == pageSize && !pages.reachedEnd }

    var body: some View {
        Group {
            if axis == .vertical {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        Text(title).font(MusicTypography.pageTitle)
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 152), spacing: 18)], spacing: 20) {
                            ForEach(uniqueSearchItems(initial + pages.additions), content: cell)
                        }
                        pageStatus
                    }
                    .padding(20)
                }
                .modifier(pageTrigger)
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    if let openSection {
                        SearchSectionButton(title: title, open: openSection)
                    } else {
                        Text(title).font(MusicTypography.sectionTitle)
                    }
                    ScrollView(.horizontal) {
                        LazyHStack(alignment: .top, spacing: horizontalSpacing) {
                            ForEach(uniqueSearchItems(initial + pages.additions), content: cell)
                            pageStatus
                        }
                    }
                    .contentMargins(.trailing, searchResultInset, for: .scrollContent)
                    .scrollIndicators(.never)
                    .modifier(pageTrigger)
                    .padding(.trailing, -searchResultInset)
                }
            }
        }
        .task(id: pages.request) { [request = pages.request] in
            if loadsPages, let request { await loadPage(request) }
        }
    }

    private var pageTrigger: ScrollPageTrigger {
        ScrollPageTrigger(page: offset, enabled: paginationEnabled && hasMore && pages.request == nil && pages.issue == nil,
                          axis: axis, load: requestPage)
    }

    @ViewBuilder private var pageStatus: some View {
        if pages.request != nil {
            ProgressView().controlSize(.small)
                .frame(width: axis == .horizontal ? 36 : nil, height: axis == .horizontal ? 132 : nil)
        } else if let issue = pages.issue {
            VStack(alignment: .leading, spacing: 6) {
                Text(issue).font(MusicTypography.metadata).foregroundStyle(.secondary)
                Button("重试", action: requestPage)
            }
            .frame(width: axis == .horizontal ? 150 : nil, alignment: .leading)
        }
    }

    private func requestPage() {
        guard paginationEnabled, hasMore, pages.request == nil else { return }
        pages.issue = nil
        pages.request = SearchShelfPageRequest(offset: offset)
    }

    private func loadPage(_ request: SearchShelfPageRequest) async {
        defer {
            if pages.request == request { pages.request = nil }
        }
        var nextOffset = request.offset
        do {
            var seen = Set((initial + pages.additions).map(\.id))
            for _ in 0..<3 {
                let items = try await load(nextOffset)
                try Task.checkCancellation()
                guard pages.request == request else { return }
                let unique = items.filter { seen.insert($0.id).inserted }
                pages.additions += unique
                nextOffset += items.count
                pages.nextOffset = nextOffset
                pages.reachedEnd = items.count != pageSize
                if !unique.isEmpty || pages.reachedEnd { return }
            }
            pages.issue = "连续几页没有新结果。可重试以继续加载。"
        } catch {
            if !Task.isCancelled, pages.request == request { pages.issue = error.localizedDescription }
        }
    }
}

private enum SearchHit: Identifiable {
    case artist(Artist), album(Album), song(Song), playlist(MusicPlaylist), station(RadioStation)

    var id: String {
        switch self {
        case .artist(let item): "artist:" + item.id
        case .album(let item): "album:" + item.id
        case .song(let item): "song:" + item.id
        case .playlist(let item): "playlist:" + item.id
        case .station(let item): "station:" + item.id
        }
    }

    var title: String {
        switch self {
        case .artist(let item): item.name
        case .album(let item): item.name
        case .song(let item): item.title
        case .playlist(let item): item.name
        case .station(let item): item.name
        }
    }

    var subtitle: String {
        switch self {
        case .artist: "艺人"
        case .album(let item): ["专辑", item.artist].compactMap { $0 }.joined(separator: " · ")
        case .song(let item): ["歌曲", item.artist].compactMap { $0 }.joined(separator: " · ")
        case .playlist(let item): ["播放列表", item.owner].compactMap { $0 }.joined(separator: " · ")
        case .station: "直播电台"
        }
    }

    var artwork: String? {
        switch self {
        case .artist(let item): item.coverArt
        case .album(let item): item.coverArt
        case .song(let item): item.coverArt
        case .playlist(let item): item.coverArt
        case .station(let item): item.coverArt
        }
    }

    var symbol: String {
        switch self {
        case .artist: "person.crop.circle"
        case .album: "square.stack"
        case .song: "music.note"
        case .playlist: "music.note.list"
        case .station: "dot.radiowaves.left.and.right"
        }
    }

    var isArtist: Bool {
        if case .artist = self { return true }
        return false
    }

    var opensDetail: Bool {
        switch self {
        case .artist, .album, .playlist: true
        case .song, .station: false
        }
    }
}

struct LibraryGenresPage: View {
    @Environment(Library.self) private var library
    let client: Navidrome
    let playback: Playback
    let openAlbum: (Album) -> Void
    let isVisible: Bool

    @LocalState private var selection: String?
    @LocalState private var filter = ""
    @LocalState private var ascending = true

    var body: some View {
        let localTracks = library.downloadedMusicOnly ? OfflineAudio.downloadedSongs(using: client) : nil
        VStack(spacing: 0) {
            LibraryTopBar("类型") {
                LibraryNameSortMenu(ascending: $ascending)
                LibraryFindField(prompt: "在类型中查找", text: $filter)
            }
            LibraryResource(empty: "曲库暂无音乐类型", icon: "guitars", load: { () async throws -> [MusicGenre] in
                if let songs = localTracks {
                    return OfflineAudio.genres(from: songs)
                }
                return try await client.genres()
            }) { genres in
                let query = filter.trimmingCharacters(in: .whitespacesAndNewlines)
                let visible = genres.filter { query.isEmpty || $0.value.localizedStandardContains(query) }
                    .sorted {
                        $0.value.localizedStandardCompare($1.value) == (ascending ? .orderedAscending : .orderedDescending)
                    }
                HSplitView {
                    List(selection: $selection) {
                        ForEach(visible) { genre in
                            Text(genre.value)
                                .font(MusicTypography.body)
                                .frame(height: 42)
                                .tag(genre.id)
                        }
                    }
                    .listStyle(.plain)
                    .frame(minWidth: 150, idealWidth: 300, maxWidth: 300)
                    Group {
                        if let genre = visible.first(where: { $0.id == selection }) {
                            GenreSearchPage(genre: genre, client: client, openAlbum: openAlbum,
                                            paginationEnabled: isVisible, playback: playback,
                                            downloadedTracks: localTracks?.filter(genre.contains))
                                .id(genre.id)
                        } else {
                            Text("选择类型").font(MusicTypography.sectionTitle)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                    }
                    .frame(minWidth: 220)
                }
            }
            .id(library.downloadedMusicOnly ? library.downloadRevision : nil)
        }
    }
}

private struct GenreSearchPage: View {
    let genre: MusicGenre
    let client: Navidrome
    let openAlbum: (Album) -> Void
    var paginationEnabled = true
    let playback: Playback
    var downloadedTracks: [Song]?
    @Environment(Library.self) private var library: Library?
    @State private var albums: [Album] = []
    @State private var offset = 0
    @State private var hasMore = true
    @State private var loading = true
    @State private var error: String?
    @State private var request = 0
    @State private var actionRequest: GenreAction?
    @State private var actionIssue: String?
    @State private var editablePlaylists: Result<[MusicPlaylist], Error>?
    @State private var playlistRetry = 0
    @State private var newPlaylistSongs: [Song] = []
    @State private var creatingPlaylist = false
    @State private var selectedTrack: AlbumTrackSelection?
    private let pageSize = 100

    private enum GenreAction: Equatable {
        case play, shuffle, playNext, createPlaylist, addToPlaylist(String)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Text(genre.value).font(MusicTypography.detailTitle)
                    Spacer()
                    if actionRequest != nil { ProgressView().controlSize(.small) }
                    Group {
                        LibraryToolbarButton(title: "播放类型", symbol: "play.fill") { actionRequest = .play }
                        LibraryToolbarButton(title: "随机播放类型", symbol: "shuffle") { actionRequest = .shuffle }
                        LibraryToolbarMenu(title: "更多类型操作", symbol: "ellipsis") {
                            if library?.restoredOffline != true {
                                PlaylistDestinationMenu(playlists: editablePlaylists,
                                                        create: { actionRequest = .createPlaylist },
                                                        add: { actionRequest = .addToPlaylist($0) },
                                                        retry: { playlistRetry += 1 })
                                Divider()
                            }
                            Button("插播", systemImage: "text.line.first.and.arrowtriangle.forward") {
                                actionRequest = .playNext
                            }
                        }
                    }
                    .disabled(actionRequest != nil || genre.songCount == 0)
                }
                Divider()
                let counts = [genre.albumCount.map { "\($0) 张专辑" }, genre.songCount.map { "\($0) 首歌曲" }]
                    .compactMap { $0 }.joined(separator: ", ")
                if !counts.isEmpty {
                    Text(counts).font(MusicTypography.metadata).foregroundStyle(.secondary)
                }
                LazyVStack(alignment: .leading, spacing: 24) {
                    ForEach(downloadedTracks.map(OfflineAudio.albums(from:)) ?? albums) { album in
                        ArtistAlbumSection(album: album, client: client, playback: playback, genre: genre,
                                           selectedTrack: $selectedTrack, openAlbum: openAlbum)
                    }
                }
                if let error {
                    Text(error).foregroundStyle(.secondary)
                    Button("重试") { request += 1 }
                } else if loading && downloadedTracks == nil {
                    ProgressView().controlSize(.small)
                } else if !hasMore && albums.isEmpty {
                    Text("此类型暂无专辑。").foregroundStyle(.secondary)
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .modifier(ScrollPageTrigger(page: offset, enabled: downloadedTracks == nil && paginationEnabled && hasMore && !loading && error == nil) {
            loading = true
            request += 1
        })
        .task(id: request) {
            guard downloadedTracks == nil else { return }
            loading = true
            error = nil
            defer { loading = false }
            do {
                let page = try await client.albums(in: genre, offset: offset, count: pageSize)
                try Task.checkCancellation()
                var known = Set(albums.map(\.id))
                let additions = page.filter { known.insert($0.id).inserted }
                albums += additions
                offset += page.count
                hasMore = page.count == pageSize && !additions.isEmpty
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
        .task(id: [library?.playlistRevision ?? 0, playlistRetry, library?.restoredOffline == true ? 1 : 0]) {
            editablePlaylists = nil
            guard library?.restoredOffline != true else { return }
            do {
                let playlists = try await client.editablePlaylists()
                try Task.checkCancellation()
                editablePlaylists = .success(playlists)
            } catch {
                if !Task.isCancelled { editablePlaylists = .failure(error) }
            }
        }
        .task(id: paginationEnabled ? actionRequest : nil) {
            guard paginationEnabled, let actionRequest else { return }
            let itemID = playback.itemID
            defer { self.actionRequest = nil }
            do {
                let tracks: [Song]
                if let downloadedTracks { tracks = downloadedTracks }
                else { tracks = try await client.songs(in: genre) }
                let songs = library?.scopedSongs(tracks, using: client) ?? tracks
                try Task.checkCancellation()
                guard !songs.isEmpty else {
                    actionIssue = "此类型暂无歌曲。"
                    return
                }
                switch actionRequest {
                case .play, .shuffle:
                    guard playback.itemID == itemID else { return }
                    if actionRequest == .shuffle { playback.playShuffled(songs, using: client) }
                    else { playback.play(songs, using: client) }
                case .playNext:
                    guard playback.itemID == itemID else { return }
                    playback.enqueue(songs, next: true, using: client)
                case .createPlaylist:
                    newPlaylistSongs = songs
                    creatingPlaylist = true
                case .addToPlaylist(let id):
                    guard library?.client?.sessionID == client.sessionID else { return }
                    try await client.addToPlaylist(id: id, songIDs: songs.map(\.id))
                    if library?.client?.sessionID == client.sessionID { library?.playlistRevision += 1 }
                }
            } catch {
                if !Task.isCancelled { actionIssue = error.localizedDescription }
            }
        }
        .sheet(isPresented: $creatingPlaylist, onDismiss: { newPlaylistSongs = [] }) {
            PlaylistCreationSheet(client: client, songs: newPlaylistSongs)
        }
        .modifier(SelectedTrackCommands(song: paginationEnabled ? selectedTrack?.song : nil, client: client, playback: playback,
                                        infoTracks: selectedTrack?.songs ?? [], infoIndex: selectedTrack?.index,
                                        albumOrigin: selectedTrack?.albumOrigin))
        .alert("无法完成类型操作", isPresented: Binding(
            get: { actionIssue != nil }, set: { if !$0 { actionIssue = nil } }
        )) {
            Button("好", role: .cancel) { actionIssue = nil }
        } message: {
            Text(actionIssue ?? "")
        }
    }
}
