import SwiftUI
import AVFoundation
import UniformTypeIdentifiers
import ImageIO

struct PlaylistReveal: Identifiable {
    let id = UUID()
    let playlist: MusicPlaylist
    let song: SongRevealRequest?
}

private struct OpenCreatedPlaylistKey: EnvironmentKey {
    static var defaultValue: ((MusicPlaylist, Song?) -> Void)? { nil }
}

extension EnvironmentValues {
    var openCreatedPlaylist: ((MusicPlaylist, Song?) -> Void)? {
        get { self[OpenCreatedPlaylistKey.self] }
        set { self[OpenCreatedPlaylistKey.self] = newValue }
    }
}

private struct CreateEmptyPlaylistKey: EnvironmentKey {
    static var defaultValue: (() -> Void)? { nil }
}

private struct CreateEmptyPlaylistFocusKey: FocusedValueKey {
    typealias Value = () -> Void
}

extension EnvironmentValues {
    var createEmptyPlaylist: (() -> Void)? {
        get { self[CreateEmptyPlaylistKey.self] }
        set { self[CreateEmptyPlaylistKey.self] = newValue }
    }
}

extension FocusedValues {
    var createEmptyPlaylist: (() -> Void)? {
        get { self[CreateEmptyPlaylistFocusKey.self] }
        set { self[CreateEmptyPlaylistFocusKey.self] = newValue }
    }
}

struct NewPlaylistRequest: Identifiable {
    let client: Navidrome
    var songs: [Song] = []
    var id: UUID { client.sessionID }
}

struct PlaylistCreationSheet: View {
    let client: Navidrome
    let songs: [Song]
    @Environment(Library.self) private var library: Library?
    @Environment(\.openCreatedPlaylist) private var openCreatedPlaylist
    @LocalState private var createdPlaylist: MusicPlaylist?
    @LocalState private var creationAccepted = false
    @LocalState private var artwork: PlaylistArtworkEdit?

    var body: some View {
        PlaylistNameSheet(title: songs.isEmpty ? "新建播放列表" : "用所选歌曲新建播放列表",
                          name: "", comment: "", isPublic: false, saveTitle: creationAccepted ? "保存" : "创建",
                          artwork: $artwork) { name, comment, isPublic in
            try checkSession()
            if !creationAccepted {
                createdPlaylist = try await client.createPlaylist(name: name, songs: songs)
                creationAccepted = true
                try checkSession()
                library?.playlistRevision += 1
            }
            guard let playlist = createdPlaylist else {
                throw PulseError(message: "服务器已接受创建请求，但未返回列表编号。请在播放列表中查看结果。")
            }
            try await client.updatePlaylistInfo(id: playlist.id, name: name, comment: comment, isPublic: isPublic)
            try checkSession()
            if case .replace(let selection) = artwork {
                try await client.uploadPlaylistArtwork(id: playlist.id, data: selection.data, isPNG: selection.isPNG)
                try checkSession()
            }
            let updated = try await client.playlist(id: playlist.id)
            try checkSession()
            library?.playlistRevision += 1
            guard updated.name == name,
                  comment.map({ (updated.comment ?? "") == $0 }) ?? true,
                  isPublic.map({ (updated.isPublic ?? false) == $0 }) ?? true else {
                throw PulseError(message: "播放列表已创建，但服务器上的名称、描述或可见性与输入不一致。请检查后再保存。")
            }
            guard (updated.entry ?? []).map(\.id) == songs.map(\.id) else {
                throw PulseError(message: "播放列表已创建，但服务器上的歌曲或顺序与选择不一致。请在列表中检查曲目。")
            }
            openCreatedPlaylist?(updated, songs.first)
        }
    }

    private func checkSession() throws {
        if let library, library.restoredOffline || library.client?.sessionID != client.sessionID {
            throw PulseError(message: "当前连接已变更或离线，请重新打开播放列表编辑窗口。")
        }
    }
}

struct PlaylistDestinationMenu: View {
    let playlists: Result<[MusicPlaylist], Error>?
    let create: () -> Void
    let add: (String) -> Void
    let retry: () -> Void
    var isAvailable = true

    var body: some View {
        Menu("添加到播放列表") {
            Button("新建播放列表…", action: create)
            Divider()
            switch playlists {
            case .success(let entries):
                ForEach(entries) { playlist in
                    Button(playlist.name) { add(playlist.id) }
                }
                if entries.isEmpty { Text("没有可编辑的播放列表") }
            case .failure:
                Button("重新加载播放列表", action: retry)
            case nil:
                Text("正在加载播放列表…")
            }
        }
        .disabled(!isAvailable)
    }
}

struct PlaylistsPage<PlaylistActions: View>: View {
    let client: Navidrome
    let playback: Playback
    let openFavorites: () -> Void
    var reveal: PlaylistReveal? = nil
    @LocalState private var activeReveal: SongRevealRequest?
    @Environment(Library.self) private var library: Library?
    @Binding var selection: MusicPlaylist?
    let playlistActions: (MusicPlaylist) -> PlaylistActions
    @Environment(\.createEmptyPlaylist) private var createEmptyPlaylist
    @LocalState private var revision = 0
    @LocalState private var filter = ""
    @LocalState private var ascending = true

    @LocalState private var playlists: [MusicPlaylist] = []
    @LocalState private var playlistIssue: String?
    @LocalState private var loading = false

    private struct CatalogRequest: Equatable {
        let session: UUID
        let revision: Int
        let playlistRevision: Int
        let offlineRevision: Int?
    }

    var body: some View {
        let offline = library?.restoredOffline == true
        ZStack {
            overview(offline: offline)
            .libraryScrollToolbar {
                LibraryTopBar("所有播放列表") {
                    LibraryToolbarButton(title: "新建播放列表", symbol: "plus") { createEmptyPlaylist?() }
                        .disabled(createEmptyPlaylist == nil || offline)
                    LibraryNameSortMenu(ascending: $ascending)
                    LibraryFindField(prompt: "在所有播放列表中查找", text: $filter)
                }
            }
            .opacity(selection == nil ? 1 : 0)
            .disabled(selection != nil)
            .allowsHitTesting(selection == nil)
            .accessibilityHidden(selection != nil)
            .task(id: CatalogRequest(session: client.sessionID, revision: revision,
                                     playlistRevision: library?.playlistRevision ?? 0,
                                     offlineRevision: offline ? library?.downloadRevision : nil)) {
                loading = true
                playlistIssue = nil
                do {
                    let items = offline ? OfflineAudio.playlistSnapshots(using: client)
                        : try await client.playlists()
                    try Task.checkCancellation()
                    playlists = items
                } catch {
                    if !Task.isCancelled { playlistIssue = error.localizedDescription }
                }
                if !Task.isCancelled { loading = false }
            }
            if let selection {
                PlaylistDetail(client: client, playback: playback, playlistID: selection.id, reveal: activeReveal,
                               back: {
                    self.selection = nil
                    activeReveal = nil
                }) {
                    if self.selection?.id == selection.id {
                        self.selection = nil
                        activeReveal = nil
                    }
                    revision += 1
                }
                .id(selection.id)
            }
        }
        .onChange(of: reveal?.id, initial: true) {
            activeReveal = reveal?.song
        }
        .onChange(of: selection?.id) {
            if selection?.id != reveal?.playlist.id { activeReveal = nil }
        }

    }

    private func overview(offline: Bool) -> some View {
        let query = filter.trimmingCharacters(in: .whitespacesAndNewlines)
        let showsFavorites = query.isEmpty || "喜爱歌曲".localizedStandardContains(query)
        let matching = playlists.filter { query.isEmpty || $0.name.localizedStandardContains(query) }
        let ordered = matching.sorted {
            let comparison = $0.name.localizedStandardCompare($1.name)
            return comparison == .orderedSame ? $0.id < $1.id
                : comparison == (ascending ? .orderedAscending : .orderedDescending)
        }
        return ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 153, maximum: 153), spacing: 22)],
                          alignment: .leading, spacing: 22) {
                    if showsFavorites {
                        playlistTile("喜爱歌曲", action: openFavorites) {
                            FavoritesCover(size: 153, cornerRadius: 8)
                        }
                    }
                    ForEach(ordered) { playlist in
                        playlistTile(playlist.name, action: { selection = playlist }) {
                            let artID = offline
                                ? OfflineAudio.playlistArtworkID(playlist, using: client)
                                : playlist.coverArt
                            if let artID {
                                Artwork(client: client, id: artID, size: 153, cornerRadius: 8)
                            } else {
                                Image(systemName: "music.note")
                                    .font(.system(size: 60, weight: .medium))
                                    .foregroundStyle(.secondary.opacity(0.55))
                                    .frame(width: 153, height: 153)
                                    .background(.primary.opacity(0.09), in: RoundedRectangle(cornerRadius: 8))
                                    .accessibilityHidden(true)
                            }
                        }
                        .contextMenu { playlistActions(playlist) }
                    }
                }
                if loading {
                    ProgressView().controlSize(.small)
                } else if let playlistIssue {
                    HStack {
                        Text(playlistIssue).foregroundStyle(.secondary)
                        Button("重试") { revision += 1 }
                    }
                    .font(MusicTypography.body)
                } else if !showsFavorites && ordered.isEmpty {
                    ContentUnavailableView.search(text: query)
                        .frame(maxWidth: .infinity)
                }
            }
            .padding(.leading, 35)
            .padding(.trailing, 24)
            .padding(.top, 30)
            .padding(.bottom, PlayerBar.scrollClearance)
        }
    }

    private func playlistTile<Cover: View>(_ title: String, action: @escaping () -> Void,
                                           @ViewBuilder cover: () -> Cover) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 5) {
                cover()
                Text(title).font(MusicTypography.itemTitle).lineLimit(1)
                    .padding(.horizontal, 5)
            }
            .frame(width: 153, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

}

enum PlaylistTrackSort: String, CaseIterable {
    case defaultOrder = "播放列表顺序"
    case title = "歌曲"
    case artist = "艺人"
    case album = "专辑"
    case duration = "时长"

    func indices(in songs: [Song], ascending: Bool) -> [Int] {
        guard self != .defaultOrder else { return Array(songs.indices) }
        let direction: ComparisonResult = ascending ? .orderedAscending : .orderedDescending
        return songs.indices.sorted { left, right in
            let first = songs[left]
            let second = songs[right]
            switch self {
            case .defaultOrder: return false
            case .title: return first.title.localizedStandardCompare(second.title) == direction
            case .artist: return (first.artist ?? "").localizedStandardCompare(second.artist ?? "") == direction
            case .album: return (first.album ?? "").localizedStandardCompare(second.album ?? "") == direction
            case .duration:
                let firstDuration = first.duration ?? 0
                let secondDuration = second.duration ?? 0
                return ascending ? firstDuration < secondDuration : firstDuration > secondDuration
            }
        }
    }
}

struct PlaylistTrackSortOptions: View {
    @Binding var sort: PlaylistTrackSort
    @Binding var ascending: Bool

    var body: some View {
        Picker("排序方式", selection: $sort) {
            ForEach(PlaylistTrackSort.allCases, id: \.self) { Text($0.rawValue).tag($0) }
        }
        .pickerStyle(.inline)
        Divider()
        Picker("顺序", selection: $ascending) {
            Text("升序").tag(true)
            Text("降序").tag(false)
        }
        .pickerStyle(.inline)
        .disabled(sort == .defaultOrder)
    }
}

struct PlaylistTrackSummary: View {
    let songs: [Song]

    var body: some View {
        let seconds = songs.completeNonnegativeTotal(\.duration) ?? 0
        let duration = Duration.seconds(seconds).formatted(
            .units(allowed: [.days, .hours, .minutes, .seconds], width: .wide, maximumUnitCount: 2)
                .locale(Locale(identifier: "zh_CN"))
        )
        Text(seconds > 0
             ? "\(songs.count)首歌曲，\(duration)" : "\(songs.count)首歌曲")
            .font(MusicTypography.body)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 36)
            .padding(.bottom, 44)
    }
}

struct PlaylistWindowRequest: Codable, Hashable {
    let sessionID: UUID
    let playlistID: String
}

private struct EmptyPlaylistArtwork: View {
    let size: CGFloat
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        PlaylistPlaceholderNote()
            .fill(colorScheme == .dark ? .secondary.opacity(0.55)
                  : Color(.sRGB, red: 181 / 255, green: 181 / 255, blue: 183 / 255))
            .frame(width: size / 3, height: size * 0.411)
            .offset(x: -size / 27)
            .frame(width: size, height: size)
            .background {
                RoundedRectangle(cornerRadius: 12)
                    .fill(colorScheme == .dark ? Color.primary.opacity(0.09)
                          : Color(.sRGB, red: 233 / 255, green: 233 / 255, blue: 234 / 255))
                    .shadow(color: .black.opacity(0.10), radius: 16, x: 4, y: 10)
            }
            .accessibilityHidden(true)
    }
}

private struct PlaylistPlaceholderNote: Shape {
    func path(in rect: CGRect) -> Path {
        var note = Path()
        note.move(to: CGPoint(x: 169, y: 1))
        note.addQuadCurve(to: CGPoint(x: 180, y: 10), control: CGPoint(x: 180, y: -2))
        note.addLine(to: CGPoint(x: 180, y: 161))
        note.addCurve(to: CGPoint(x: 112, y: 179), control1: CGPoint(x: 180, y: 208),
                      control2: CGPoint(x: 112, y: 211))
        note.addCurve(to: CGPoint(x: 159, y: 140), control1: CGPoint(x: 112, y: 154),
                      control2: CGPoint(x: 134, y: 145))
        note.addQuadCurve(to: CGPoint(x: 167, y: 131), control: CGPoint(x: 167, y: 138))
        note.addLine(to: CGPoint(x: 167, y: 63))
        note.addQuadCurve(to: CGPoint(x: 161, y: 57), control: CGPoint(x: 167, y: 55))
        note.addLine(to: CGPoint(x: 74, y: 75))
        note.addQuadCurve(to: CGPoint(x: 68, y: 82), control: CGPoint(x: 68, y: 76))
        note.addLine(to: CGPoint(x: 68, y: 181))
        note.addCurve(to: CGPoint(x: 0, y: 193), control1: CGPoint(x: 68, y: 230),
                      control2: CGPoint(x: 0, y: 234))
        note.addCurve(to: CGPoint(x: 46, y: 162), control1: CGPoint(x: 0, y: 173),
                      control2: CGPoint(x: 19, y: 167))
        note.addQuadCurve(to: CGPoint(x: 54, y: 152), control: CGPoint(x: 54, y: 160))
        note.addLine(to: CGPoint(x: 54, y: 35))
        note.addQuadCurve(to: CGPoint(x: 64, y: 23), control: CGPoint(x: 54, y: 25))
        note.closeSubpath()
        return note.applying(CGAffineTransform(scaleX: rect.width / 180, y: rect.height / 222)
            .concatenating(CGAffineTransform(translationX: rect.minX, y: rect.minY)))
    }
}

struct PlaylistDetail: View {
    let client: Navidrome
    let playback: Playback
    let playlistID: String
    let reveal: SongRevealRequest?
    var initialPlaylist: MusicPlaylist? = nil
    let back: (() -> Void)?
    let onDelete: () -> Void
    @LocalState private var handledTrackReveal: UUID?
    @Environment(Library.self) private var library: Library?
    @LocalState private var revision = 0
    @LocalState private var exportDocument: PlaylistExport?
    @LocalState private var exporting = false
    @LocalState private var editingInfo: MusicPlaylist?
    @LocalState private var editedArtwork: PlaylistArtworkEdit?
    @LocalState private var editing = false
    @LocalState private var confirmsDeletion = false
    @LocalState private var deleting = false
    @LocalState private var removing = false
    @LocalState private var pendingRemoval: TrackRemoval?

    private struct TrackRemoval {
        let playlistID: String
        let indices: [Int]
        let songIDs: [String]
    }
    @LocalState private var confirmsRemoval = false
    @LocalState private var issue: String?
    @LocalState private var remainingDownloads: [Song] = []
    @LocalState private var filter = ""
    @LocalState private var ascending = true
    @LocalState private var sort = PlaylistTrackSort.defaultOrder
    @LocalState private var contentWidth: CGFloat = 1000
    @AppStorage("playlistShowsSongTable") private var showsSongTable = false

    private struct DownloadStatusRequest: Equatable {
        let songs: [String]
        let revision: Int
    }

    var body: some View {
        let offline = library?.restoredOffline == true
        let cachedPlaylist = initialPlaylist.flatMap {
            $0.id == playlistID && $0.entry != nil ? [$0] : nil
        }
        LibraryResource(empty: "播放列表不存在", icon: "music.note.list", load: {
            if offline {
                return OfflineAudio.playlistSnapshot(id: playlistID, using: client).map { [$0] } ?? []
            }
            return [try await client.playlist(id: playlistID)]
        }, reloadRevision: library?.playlistRevision ?? revision, cachedValue: cachedPlaylist) { playlists in
            if let playlist = playlists.first {
                if back == nil {
                    detail(playlist).navigationTitle(playlist.name)
                } else {
                    detail(playlist)
                }
            }
        }
        .id(offline)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onChange(of: reveal?.id, initial: true) {
            if reveal != nil { filter = "" }
        }
        .overlay(alignment: .topLeading) {
            if let back {
                LibraryBackButton(action: back)
                    .padding(.leading, LibraryBackButton.leadingInset)
                    .frame(height: 52)
            }
        }
    }

    private func detail(_ playlist: MusicPlaylist) -> some View {
        let songs = playlist.entry ?? []
        let orderedIndices = sort.indices(in: songs, ascending: ascending)
        let scopedIndices = Set(library?.scopedSongIndices(songs, using: client) ?? Array(songs.indices))
        let playableIndices = orderedIndices.filter { scopedIndices.contains($0) }
        let visibleSongs = playableIndices.map { songs[$0] }
        let origins = QueueEntry.PlaylistTrack.origins(in: playlist)
        let playbackOrigins = playableIndices.map { origins[$0] }
        let offline = library?.restoredOffline == true
        let downloading = songs.contains { library?.activeDownloadIDs.contains($0.id) == true }
        let downloaded = !songs.isEmpty && remainingDownloads.isEmpty
        let downloadTitle = downloading ? "正在下载" : downloaded ? "已下载" : "下载"
        let query = filter.trimmingCharacters(in: .whitespacesAndNewlines)
        let indices = playableIndices.filter { index in
            let song = songs[index]
            return query.isEmpty || [song.title, song.artist, song.album].compactMap { $0 }
                .contains { $0.localizedStandardContains(query) }
        }
        let tracks = indices.map { songs[$0] }
        let canEdit = !offline && (playlist.owner == nil || playlist.owner == client.username)
        let showsSuggestions = query.isEmpty && canEdit && library?.downloadedMusicOnly != true
        let suggestions = PlaylistSuggestions(client: client, playback: playback, playlistID: playlist.id,
                                              existingSongIDs: Set(songs.map(\.id)), compact: contentWidth < 560,
                                              checkSession: checkEditSession, didAdd: playlistDidChange)
        let compact = contentWidth < 510
        // The native list adds its own leading inset to these rows.
        let listContentLeading: CGFloat = 17
        let size = min(compact ? 130 : 270, max(112, (contentWidth - 90) * 0.48))
        let hero = HStack(alignment: .top, spacing: compact ? 20 : 32) {
            let artID = offline ? OfflineAudio.playlistArtworkID(playlist, using: client) : playlist.coverArt
            Group {
                if let artID {
                    Artwork(client: client, id: artID, size: size, cornerRadius: 12)
                } else {
                    EmptyPlaylistArtwork(size: size)
                }
            }
            .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(.primary.opacity(0.14)) }
            .shadow(color: .black.opacity(artID == nil ? 0 : 0.10), radius: 16, x: 4, y: 10)
            VStack(alignment: .leading, spacing: 4) {
                Text(playlist.name).font(.system(size: compact ? 21 : 26, weight: compact ? .bold : .semibold))
                    .lineLimit(compact ? 3 : 2)
                    .fixedSize(horizontal: false, vertical: compact)
                    .accessibilityAddTraits(.isHeader)
                if let comment = playlist.comment, !comment.isEmpty {
                    Text(comment).font(MusicTypography.body).foregroundStyle(.secondary).lineLimit(2)
                }
                Spacer(minLength: 4)
                HStack(spacing: 8) {
                    PlaylistTransportButton(title: "随机播放", symbol: "shuffle") {
                        playback.playShuffled(visibleSongs, using: client, playlistTracks: playbackOrigins)
                    }
                    .disabled(visibleSongs.isEmpty)
                    PlaylistTransportButton(title: "播放", symbol: "play.fill", showsTitle: !compact) {
                        playback.play(visibleSongs, using: client, playlistTracks: playbackOrigins)
                    }
                    .disabled(visibleSongs.isEmpty)
                    if !songs.isEmpty {
                        PlaylistTransportButton(title: downloadTitle,
                                                symbol: downloading ? "arrow.down.circle" : downloaded ? "checkmark" : "arrow.down") {
                            library?.startDownloads(remainingDownloads, playlistArtworkID: playlist.coverArt, using: client)
                        }
                        .disabled(offline || downloading || remainingDownloads.isEmpty)
                    }
                }
            }
            .padding(.top, compact ? 6 : size * 0.38 - 1)
            .frame(minHeight: compact ? size : nil)
            .frame(height: compact ? nil : size)
            .frame(maxWidth: compact ? .infinity : nil, alignment: .leading)
            if !compact { Spacer(minLength: 0) }
        }
        .padding(.bottom, 40)
        return VStack(alignment: .leading, spacing: 0) {
            LibraryTopBar {
                Spacer().frame(width: 36)
            } trailing: {
                if canEdit {
                    LibraryToolbarButton(title: "编辑播放列表", symbol: "pencil") { editingInfo = playlist }
                        .disabled(deleting || removing)
                }
                LibraryToolbarMenuGroup {
                    LibraryToolbarMenu(title: "更多", symbol: "ellipsis", hasGlass: false) {
                        Button(downloadTitle, systemImage: "arrow.down") {
                            library?.startDownloads(remainingDownloads, playlistArtworkID: playlist.coverArt, using: client)
                        }
                        .disabled(offline || downloading || remainingDownloads.isEmpty)
                        Button("导出播放列表…", systemImage: "square.and.arrow.up") { export(playlist) }
                        if canEdit {
                            Divider()
                            Button("编辑播放列表", systemImage: "pencil") { editingInfo = playlist }
                            Button("编辑歌曲", systemImage: "list.bullet") { editing = true }
                                .disabled(songs.isEmpty)
                            Divider()
                            Button("从资料库删除", systemImage: "trash", role: .destructive) { confirmsDeletion = true }
                        }
                    }
                    .disabled(deleting || removing)
                    LibraryToolbarMenu(title: "排序选项", symbol: "line.3.horizontal.decrease", hasGlass: false) {
                        PlaylistTrackSortOptions(sort: $sort, ascending: $ascending)
                        Divider()
                        Toggle("显示详细表格", isOn: $showsSongTable)
                    }
                }
                LibraryFindField(prompt: "在播放列表中查找", text: $filter)
            }
            .background(Color(nsColor: .textBackgroundColor))
            .zIndex(1)
            let showsEmptySuggestions = songs.isEmpty && showsSuggestions
            let usesPlaylistList = !showsSongTable || showsEmptySuggestions
            let listTrailingInset = max(18, min(showsEmptySuggestions ? 22 : 62, (contentWidth - 420) / 5))
            if tracks.isEmpty && !showsEmptySuggestions {
                hero.padding(.leading, 40).padding(.trailing, 20)
                ContentUnavailableView(
                    !query.isEmpty ? "没有匹配的歌曲" : songs.isEmpty ? "没有歌曲" : "这份列表暂无已下载歌曲",
                    systemImage: !query.isEmpty ? "magnifyingglass" : "music.note.list",
                    description: songs.isEmpty ? Text("你添加的歌曲将在这里显示。") : nil
                )
                Spacer(minLength: 0)
            } else {
                if !usesPlaylistList { hero.padding(.leading, 40).padding(.trailing, 20) }
                let canRemove = canEdit && !removing && !deleting && library?.downloadedMusicOnly != true
                let pendingReveal = query.isEmpty ? reveal.flatMap { $0.id == handledTrackReveal ? nil : $0 } : nil
                TrackTable(songs: tracks, client: client, playback: playback, reveal: pendingReveal,
                           removeTracks: canRemove ? { selected, confirms in
                               let selectedIndices = selected.compactMap { indices.indices.contains($0) ? indices[$0] : nil }
                               guard !selectedIndices.isEmpty else { return }
                               let removal = TrackRemoval(playlistID: playlist.id, indices: selectedIndices,
                                                          songIDs: songs.map(\.id))
                               if confirms {
                                   pendingRemoval = removal
                                   confirmsRemoval = true
                               } else {
                                   Task { await remove(removal) }
                               }
                           } : nil,
                           playlistArtistWidth: usesPlaylistList ? min(200, max(90, contentWidth * 0.27)) : nil,
                           playlistHeader: usesPlaylistList ? AnyView(VStack(spacing: 0) {
                               hero.padding(.leading, listContentLeading)
                               if showsEmptySuggestions {
                                   VStack(spacing: 3) {
                                       Text("没有歌曲").font(MusicTypography.itemTitle)
                                       Text("你添加的歌曲将在这里显示。")
                                           .font(MusicTypography.metadata).foregroundStyle(.secondary)
                                   }
                                   .frame(maxWidth: .infinity)
                                   .padding(.top, 19)
                                   .padding(.bottom, 29)
                               }
                           }) : nil,
                           playlistFooter: showsSuggestions && usesPlaylistList
                               ? AnyView(suggestions.padding(.leading, listContentLeading)
                                   .padding(.trailing, 26).padding(.top, showsEmptySuggestions ? 36 : 20)) : nil,
                           playlistID: playlist.id, playlistTracks: indices.map { origins[$0] },
                           playlistOrder: sort == .defaultOrder ? sort.rawValue : "\(sort.rawValue):\(ascending)",
                           onRevealHandled: { handledTrackReveal = $0 })
                .padding(.leading, usesPlaylistList ? 14 : 0)
                .padding(.trailing, usesPlaylistList ? listTrailingInset : 0)
                .clipped()
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { contentWidth = $0 }
        .task(id: DownloadStatusRequest(songs: songs.map(\.id), revision: library?.downloadRevision ?? 0)) {
            remainingDownloads = songs.filter { OfflineAudio.file(for: $0, using: client) == nil }
        }
        .focusedSceneValue(\.exportPlaylist, { export(playlist) })
        .fileExporter(isPresented: $exporting, document: exportDocument, contentType: .xml,
                      defaultFilename: playlist.name) { result in
            if case .failure(let error) = result { issue = error.localizedDescription }
        }
        .sheet(item: $editingInfo, onDismiss: { editedArtwork = nil }) { original in
            PlaylistNameSheet(title: "编辑播放列表", name: original.name,
                              comment: original.comment ?? "", isPublic: original.isPublic ?? false,
                              saveTitle: "完成",
                              artwork: $editedArtwork,
                              existingCover: original.coverArt.map { (client, $0) }) { name, comment, isPublic in
                try await savePlaylistInfo(original, name: name, comment: comment, isPublic: isPublic)
            }
        }
        .sheet(isPresented: $editing) {
            PlaylistTracksSheet(client: client, playlist: playlist,
                                checkSession: checkEditSession, onSave: playlistDidChange)
        }
        .confirmationDialog("从播放列表移除 \(pendingRemoval?.indices.count ?? 0) 首歌曲？",
                            isPresented: $confirmsRemoval, presenting: pendingRemoval) { removal in
            Button("移除", role: .destructive) {
                Task { await remove(removal) }
            }
        }
        .confirmationDialog("删除「\(playlist.name)」？", isPresented: $confirmsDeletion) {
            Button("从资料库删除", role: .destructive) {
                Task {
                    guard canWritePlaylist, !deleting, !removing else { return }
                    deleting = true
                    defer { deleting = false }
                    do {
                        try await client.deletePlaylist(id: playlist.id)
                        guard canWritePlaylist else { return }
                        onDelete()
                        playlistDidChange()
                    } catch {
                        if canWritePlaylist { issue = error.localizedDescription }
                    }
                }
            }
        }
        .alert("无法完成播放列表操作", isPresented: Binding(
            get: { issue != nil }, set: { if !$0 { issue = nil } }
        )) {
            Button("好", role: .cancel) {}
        } message: {
            Text(issue ?? "")
        }
    }

    private func export(_ playlist: MusicPlaylist) {
        do {
            exportDocument = try PlaylistExport(playlist: playlist)
            exporting = true
        } catch {
            issue = error.localizedDescription
        }
    }

    private func playlistDidChange() {
        if let library { library.playlistRevision += 1 }
        else { revision += 1 }
    }

    private var canWritePlaylist: Bool {
        guard let library else { return true }
        return !library.restoredOffline && library.client?.sessionID == client.sessionID
    }

    private func savePlaylistInfo(_ original: MusicPlaylist, name: String, comment: String?, isPublic: Bool?) async throws {
        try checkEditSession()
        let nameEdit = name == original.name ? nil : name
        let commentEdit = comment == (original.comment ?? "") ? nil : comment
        let visibilityEdit = isPublic == (original.isPublic ?? false) ? nil : isPublic
        guard nameEdit != nil || commentEdit != nil || visibilityEdit != nil || editedArtwork != nil else { return }

        let latest = try await client.playlist(id: original.id)
        try checkEditSession()
        let latestComment = latest.comment ?? ""
        let latestVisibility = latest.isPublic ?? false
        guard !hasEditConflict(nameEdit, original: original.name, latest: latest.name),
              !hasEditConflict(commentEdit, original: original.comment ?? "", latest: latestComment),
              !hasEditConflict(visibilityEdit, original: original.isPublic ?? false, latest: latestVisibility),
              editedArtwork == nil || latest.coverArt == original.coverArt else {
            playlistDidChange()
            throw PulseError(message: "同一项信息已在其他地方更改。请关闭并重新打开编辑窗口后再试。")
        }

        var attemptedWrite = false
        defer {
            if attemptedWrite, canWritePlaylist { playlistDidChange() }
        }
        let newName = nameEdit == latest.name ? nil : nameEdit
        let newComment = commentEdit == latestComment ? nil : commentEdit
        let newVisibility = visibilityEdit == latestVisibility ? nil : visibilityEdit
        if newName != nil || newComment != nil || newVisibility != nil {
            attemptedWrite = true
            var writeIssue: Error?
            do {
                try await client.updatePlaylistInfo(id: original.id, name: newName,
                                                    comment: newComment, isPublic: newVisibility)
            } catch {
                writeIssue = error
            }
            try Task.checkCancellation()
            try checkEditSession()
            let saved: MusicPlaylist
            do {
                saved = try await client.playlist(id: original.id)
            } catch {
                try checkEditSession()
                throw PulseError(message: "已请求保存，但无法确认服务器上的播放列表信息。\((writeIssue ?? error).localizedDescription)")
            }
            try checkEditSession()
            guard newName.map({ saved.name == $0 }) ?? true,
                  newComment.map({ (saved.comment ?? "") == $0 }) ?? true,
                  newVisibility.map({ (saved.isPublic ?? false) == $0 }) ?? true else {
                if let writeIssue { throw writeIssue }
                throw PulseError(message: "服务器上的播放列表信息与编辑结果不一致。请核对后重试。")
            }
        }
        try checkEditSession()
        guard let editedArtwork else { return }
        attemptedWrite = true
        do {
            switch editedArtwork {
            case .replace(let selection):
                try await client.uploadPlaylistArtwork(id: original.id, data: selection.data, isPNG: selection.isPNG)
            case .reset:
                try await client.resetPlaylistArtwork(id: original.id)
            }
        } catch {
            if let coverID = latest.coverArt, canWritePlaylist {
                ArtworkImages.invalidate(id: coverID, using: client)
            }
            throw error
        }
        try checkEditSession()
        if let coverID = latest.coverArt {
            ArtworkImages.invalidate(id: coverID, using: client)
        }
        guard latest.entry?.contains(where: { OfflineAudio.file(for: $0, using: client) != nil }) == true,
              let refreshed = try? await client.playlist(id: original.id),
              canWritePlaylist, !Task.isCancelled,
              let coverID = refreshed.coverArt else { return }
        if coverID != latest.coverArt {
            ArtworkImages.invalidate(id: coverID, using: client)
        }
        _ = await ArtworkImages.load(id: coverID, size: 448, using: client, persistRefresh: true)
    }

    private func hasEditConflict<Value: Equatable>(_ desired: Value?, original: Value, latest: Value) -> Bool {
        guard let desired else { return false }
        return latest != original && latest != desired
    }

    private func checkEditSession() throws {
        guard canWritePlaylist else {
            throw PulseError(message: "当前连接已变更或离线，请重新打开播放列表编辑窗口。")
        }
    }

    private func remove(_ removal: TrackRemoval) async {
        guard canWritePlaylist, !removing, !deleting,
              removal.indices.allSatisfy(removal.songIDs.indices.contains) else { return }
        removing = true
        defer { removing = false }
        do {
            let current = try await client.playlist(id: removal.playlistID)
            try checkEditSession()
            guard (current.entry ?? []).map(\.id) == removal.songIDs else {
                playlistDidChange()
                throw PulseError(message: "播放列表已更改，请刷新后重新选择要移除的歌曲。")
            }
            let removedIndices = Set(removal.indices)
            let expectedIDs = removal.songIDs.enumerated().compactMap { index, id in
                removedIndices.contains(index) ? nil : id
            }
            defer { if canWritePlaylist { playlistDidChange() } }
            var writeIssue: Error?
            do {
                try await client.removePlaylistTracks(id: removal.playlistID, indices: removal.indices)
            } catch {
                writeIssue = error
            }
            try checkEditSession()
            let saved: MusicPlaylist
            do {
                saved = try await client.playlist(id: removal.playlistID)
            } catch {
                try checkEditSession()
                throw PulseError(message: "已提交移除请求，但无法确认服务器上的曲目列表。\(error.localizedDescription)")
            }
            try checkEditSession()
            let savedIDs = (saved.entry ?? []).map(\.id)
            if savedIDs == removal.songIDs, let writeIssue { throw writeIssue }
            guard savedIDs == expectedIDs else {
                throw PulseError(message: "服务器上的曲目与移除结果不一致。列表已请求刷新，请检查后再操作。")
            }
        } catch {
            issue = error.localizedDescription
        }
    }
}

private struct PlaylistSuggestions: View {
    let client: Navidrome
    let playback: Playback
    let playlistID: String
    let existingSongIDs: Set<String>
    let compact: Bool
    let checkSession: () throws -> Void
    let didAdd: () -> Void

    @LocalState private var songs: [Song] = []
    @LocalState private var refresh = 0
    @LocalState private var loading = true
    @LocalState private var adding: String?
    @LocalState private var addedSongIDs: Set<String> = []
    @LocalState private var unconfirmedSongIDs: Set<String> = []
    @LocalState private var hoveredSongID: String?
    @LocalState private var issue: String?
    @LocalState private var previewPlayer = AVPlayer()
    @LocalState private var previewSongID: String?
    @LocalState private var previewPlaying = false
    @LocalState private var previewStatus: NSKeyValueObservation?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .bottom) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("建议歌曲").font(.system(size: 17, weight: .bold))
                    Text("试听并添加到播放列表")
                        .font(MusicTypography.body).foregroundStyle(.secondary)
                }
                Spacer()
                Button("刷新", systemImage: "arrow.clockwise") { refresh += 1 }
                    .buttonStyle(.plain)
                    .font(MusicTypography.body)
                    .foregroundStyle(Color.musicRed)
                    .disabled(loading || adding != nil)
            }
            if songs.isEmpty {
                if loading {
                    ProgressView().controlSize(.small).frame(maxWidth: .infinity)
                } else {
                    Text(issue ?? "曲库暂无可建议的歌曲")
                        .font(MusicTypography.body).foregroundStyle(.secondary)
                }
            } else {
                if compact {
                    column(songs[...])
                } else {
                    let columnLength = (songs.count + 1) / 2
                    HStack(alignment: .top, spacing: 20) {
                        column(songs.prefix(columnLength))
                        column(songs.dropFirst(columnLength))
                    }
                }
                if let issue {
                    Text(issue).font(MusicTypography.metadata).foregroundStyle(.secondary)
                }
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 11))
        .onDisappear { stopPreview() }
        .onChange(of: playback.itemID) { stopPreview() }
        .onChange(of: playback.playing) { _, playing in
            if playing { stopPreview() }
        }
        .onChange(of: playback.waiting) { _, waiting in
            if waiting { stopPreview() }
        }
        .onChange(of: playback.volume) { _, volume in previewPlayer.volume = Float(volume) }
        .onChange(of: existingSongIDs) { _, ids in
            if let previewSongID, ids.contains(previewSongID) { stopPreview() }
            songs.removeAll { ids.contains($0.id) }
            addedSongIDs.subtract(ids)
            unconfirmedSongIDs.subtract(ids)
            // Restart only an in-flight request that was filtering against the old membership.
            if loading { refresh += 1 }
        }
        .onReceive(NotificationCenter.default.publisher(for: AVPlayerItem.didPlayToEndTimeNotification)) { event in
            if let item = event.object as? AVPlayerItem, previewPlayer.currentItem === item { stopPreview() }
        }
        .onReceive(NotificationCenter.default.publisher(for: AVPlayerItem.failedToPlayToEndTimeNotification)) { event in
            guard let item = event.object as? AVPlayerItem, previewPlayer.currentItem === item else { return }
            let error = event.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error
            stopPreview()
            issue = error?.localizedDescription ?? "无法试听这首歌曲。"
        }
        .task(id: refresh) {
            loading = true
            issue = nil
            do {
                var seen = existingSongIDs
                var refreshed: [Song] = []
                for _ in 0..<3 {
                    let results = try await client.randomSongs(count: 12)
                    try Task.checkCancellation()
                    refreshed = Array(results.filter { seen.insert($0.id).inserted }.prefix(6))
                    if !refreshed.isEmpty || results.isEmpty { break }
                }
                if let previewSongID, !refreshed.contains(where: { $0.id == previewSongID }) {
                    stopPreview()
                }
                songs = refreshed
            } catch {
                if !Task.isCancelled { issue = error.localizedDescription }
            }
            if !Task.isCancelled { loading = false }
        }
    }

    private func column(_ tracks: ArraySlice<Song>) -> some View {
        VStack(spacing: 0) {
            ForEach(tracks) { song in
                if song.id != tracks.first?.id { Divider().padding(.leading, 54) }
                let isPlaying = previewSongID == song.id && previewPlaying
                HStack(spacing: 12) {
                    Button {
                        preview(song)
                    } label: {
                        HStack(spacing: 15) {
                            Artwork(client: client, id: song.coverArt, size: 40, cornerRadius: 5)
                                .overlay {
                                    if hoveredSongID == song.id || isPlaying {
                                        RoundedRectangle(cornerRadius: 5)
                                            .fill(.black.opacity(0.40))
                                        Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                                            .font(.system(size: 13, weight: .semibold))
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
                    .accessibilityLabel(isPlaying ? "暂停\(song.title)" : "试听\(song.title)")
                    Group {
                        if adding == song.id {
                            ProgressView().controlSize(.mini).accessibilityLabel("正在添加")
                        } else if addedSongIDs.contains(song.id) {
                            Image(systemName: "checkmark.circle")
                                .foregroundStyle(.secondary)
                                .accessibilityLabel("已添加")
                        } else {
                            Button("添加\(song.title)", systemImage: "plus.circle") { add(song) }
                                .labelStyle(.iconOnly)
                                .buttonStyle(.plain)
                                .font(.system(size: 15))
                                .foregroundStyle(Color.musicRed)
                                .disabled(adding != nil)
                        }
                    }
                    .frame(width: 20)
                }
                .frame(height: 53)
                .onHover { hovering in
                    if hovering { hoveredSongID = song.id }
                    else if hoveredSongID == song.id { hoveredSongID = nil }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func preview(_ song: Song) {
        issue = nil
        if previewSongID == song.id {
            if previewPlaying {
                previewPlayer.pause()
                previewPlaying = false
                return
            }
        } else {
            stopPreview()
            let bitRate = playback.streamingQuality.maxBitRate
            guard let url = OfflineAudio.file(for: song, using: client)
                    ?? client.stream(song, transcoded: bitRate != nil, maxBitRate: bitRate) else {
                issue = "无法试听这首歌曲。"
                return
            }
            let item = AVPlayerItem(url: url)
            item.forwardPlaybackEndTime = CMTime(seconds: 30, preferredTimescale: 600)
            previewSongID = song.id
            previewPlayer.replaceCurrentItem(with: item)
            previewStatus = item.observe(\.status, options: [.initial, .new]) { observed, _ in
                guard observed.status == .failed else { return }
                Task { @MainActor in
                    guard previewPlayer.currentItem === observed else { return }
                    stopPreview()
                    issue = observed.error?.localizedDescription ?? "无法试听这首歌曲。"
                }
            }
        }
        if playback.playing || playback.waiting { playback.toggle() }
        previewPlayer.volume = Float(playback.volume)
        previewPlayer.play()
        previewPlaying = true
    }

    private func stopPreview() {
        previewStatus = nil
        previewPlayer.pause()
        previewPlayer.replaceCurrentItem(with: nil)
        previewSongID = nil
        previewPlaying = false
    }

    private func add(_ song: Song) {
        guard adding == nil, !addedSongIDs.contains(song.id) else { return }
        adding = song.id
        issue = nil
        Task {
            defer { adding = nil }
            do {
                try checkSession()
                let playlist = try await client.playlist(id: playlistID)
                try checkSession()
                let alreadyAdded = playlist.entry?.contains(where: { $0.id == song.id }) == true
                unconfirmedSongIDs.remove(song.id)
                if !alreadyAdded {
                    unconfirmedSongIDs.insert(song.id)
                    try await client.addToPlaylist(id: playlistID, songIDs: [song.id])
                    try checkSession()
                    unconfirmedSongIDs.remove(song.id)
                }
                addedSongIDs.insert(song.id)
                didAdd()
            } catch {
                issue = unconfirmedSongIDs.contains(song.id)
                    ? "无法确认是否已添加。重试时会先核对播放列表。\(error.localizedDescription)"
                    : error.localizedDescription
            }
        }
    }
}

private struct PlaylistArtworkSelection {
    let data: Data
    let isPNG: Bool
    let image: NSImage
}

private enum PlaylistArtworkEdit {
    case replace(PlaylistArtworkSelection)
    case reset
}

private struct PlaylistNameSheet: View {
    let title: String
    @LocalState var name: String
    @LocalState var comment: String? = nil
    @LocalState var isPublic: Bool? = nil
    var saveTitle = "保存"
    var artwork: Binding<PlaylistArtworkEdit?>? = nil
    var existingCover: (client: Navidrome, id: String)? = nil
    let save: (String, String?, Bool?) async throws -> Void
    @Environment(\.dismiss) private var dismiss
    @FocusState private var nameFocused: Bool
    @LocalState private var choosingArtwork = false
    @LocalState private var hoveringArtwork = false
    @LocalState private var targetingArtwork = false
    @LocalState private var showsServerOptions = false
    @LocalState private var busy = false
    @LocalState private var issue: String?

    private static let coverSize: CGFloat = 162

    var body: some View {
        VStack(spacing: 0) {
            fields
                .padding(.horizontal, 20)
                .padding(.top, 12)
                .padding(.bottom, 32)
            if artwork != nil {
                Spacer(minLength: 0)
            }
            Divider()
            footer
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
        }
        .frame(width: 324)
        .frame(minHeight: artwork == nil ? nil : 480)
        .defaultFocus($nameFocused, true)
        .disabled(busy)
        .interactiveDismissDisabled(busy)
    }

    private var fields: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(MusicTypography.sectionTitle)
                .frame(maxWidth: .infinity, alignment: artwork == nil ? .leading : .center)
            if let artwork {
                let showsArtworkPlaceholder: Bool = switch artwork.wrappedValue {
                case .replace: false
                case .reset: true
                case nil: existingCover == nil
                }
                Button {
                    choosingArtwork = true
                } label: {
                        ZStack {
                            RoundedRectangle(cornerRadius: 8).fill(.primary.opacity(0.055))
                            if case .replace(let selection) = artwork.wrappedValue {
                                Image(nsImage: selection.image).resizable().scaledToFill()
                            } else if !showsArtworkPlaceholder, let existingCover {
                                Artwork(client: existingCover.client, id: existingCover.id, size: Self.coverSize, cornerRadius: 8)
                            }
                            if hoveringArtwork || showsArtworkPlaceholder {
                                Image(systemName: "plus")
                                    .font(.system(size: 15.5, weight: .heavy))
                                    .foregroundStyle(.white)
                                    .offset(y: -1)
                                    .frame(width: 28, height: 28)
                                    .background(Color.musicRed, in: Circle())
                            }
                        }
                        .frame(width: Self.coverSize, height: Self.coverSize)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                        .overlay {
                            RoundedRectangle(cornerRadius: 8).strokeBorder(Color.musicRed, lineWidth: targetingArtwork ? 4 : 3)
                        }
                        .contentShape(RoundedRectangle(cornerRadius: 8))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("选择播放列表封面")
                .onHover { hoveringArtwork = $0 }
                .dropDestination(for: URL.self) { urls, _ in
                    guard !busy, urls.count == 1, let url = urls.first, url.isFileURL else { return false }
                    return loadArtwork(.success(url), into: artwork)
                } isTargeted: { targetingArtwork = $0 && !busy }
                .frame(maxWidth: .infinity)
                .padding(.top, 20)
                .fileImporter(isPresented: $choosingArtwork, allowedContentTypes: [.jpeg, .png]) { result in
                    loadArtwork(result, into: artwork)
                }
                if artwork.wrappedValue != nil {
                    Button("撤销封面更改") { artwork.wrappedValue = nil }
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                } else if existingCover != nil {
                    Button("恢复默认封面") { artwork.wrappedValue = .reset }
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                }
                Spacer(minLength: 22)
            }
            TextField("播放列表标题", text: $name)
                .reservesPlaybackKeys()
                .textFieldStyle(.plain)
                .padding(.horizontal, 10)
                .frame(height: 36)
                .background(.background, in: RoundedRectangle(cornerRadius: 7))
                .overlay {
                    RoundedRectangle(cornerRadius: 7)
                        .strokeBorder(nameFocused ? Color.pulse.opacity(0.65) : Color.primary.opacity(0.13),
                                      lineWidth: nameFocused ? 2 : 1)
                        .allowsHitTesting(false)
                }
                .focused($nameFocused)
            if let comment = Binding($comment) {
                TextEditor(text: comment)
                    .reservesPlaybackKeys()
                    .font(MusicTypography.body)
                    .scrollContentBackground(.hidden)
                    .padding(6)
                    .frame(height: 48)
                    .background(.background, in: RoundedRectangle(cornerRadius: 7))
                    .overlay {
                        RoundedRectangle(cornerRadius: 7).strokeBorder(.primary.opacity(0.13))
                            .allowsHitTesting(false)
                    }
                    .overlay(alignment: .topLeading) {
                        if comment.wrappedValue.isEmpty {
                            Text("描述（可选）")
                                .font(MusicTypography.body)
                                .foregroundStyle(.tertiary)
                                .padding(10)
                                .allowsHitTesting(false)
                                .accessibilityHidden(true)
                        }
                    }
                    .accessibilityLabel("描述（可选）")
            }
            if let isPublic = Binding($isPublic) {
                if artwork == nil {
                    Toggle("对服务器其他用户可见", isOn: isPublic)
                        .toggleStyle(.checkbox)
                } else {
                    DisclosureGroup("Navidrome 可见性", isExpanded: $showsServerOptions) {
                        Toggle("对服务器其他用户可见", isOn: isPublic)
                            .toggleStyle(.checkbox)
                            .padding(.top, 5)
                    }
                    .font(MusicTypography.metadata)
                    .foregroundStyle(.secondary)
                }
            }
            if let issue { Text(issue).foregroundStyle(Color.pulse) }
        }
        .font(MusicTypography.body)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var footer: some View {
        HStack {
            Button("取消") { dismiss() }
                .buttonStyle(.glass)
                .keyboardShortcut(.cancelAction)
            Spacer()
            if busy {
                ProgressView()
                    .controlSize(.small)
                    .accessibilityLabel("正在保存播放列表")
                Spacer()
            }
            Button(saveTitle) {
                Task {
                    guard !busy else { return }
                    busy = true
                    issue = nil
                    defer { busy = false }
                    do {
                        try await save(name.trimmingCharacters(in: .whitespacesAndNewlines), comment, isPublic)
                        dismiss()
                    } catch {
                        issue = error.localizedDescription
                    }
                }
            }
            .buttonStyle(.glassProminent)
            .tint(.pulse)
            .keyboardShortcut(.defaultAction)
            .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .controlSize(.large)
    }

    @discardableResult
    private func loadArtwork(_ result: Result<URL, Error>, into selection: Binding<PlaylistArtworkEdit?>) -> Bool {
        do {
            let url = try result.get()
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            let limit = 9_900_000
            let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            guard size > 0, size <= limit else { throw PulseError(message: "请选择小于 10 MB 的 JPEG 或 PNG 图片。") }
            let data = try Data(contentsOf: url)
            guard data.count <= limit, let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let identifier = CGImageSourceGetType(source) as String?,
                  identifier == UTType.jpeg.identifier || identifier == UTType.png.identifier,
                  let image = NSImage(data: data) else {
                throw PulseError(message: "无法读取所选图片，请选择 JPEG 或 PNG。")
            }
            selection.wrappedValue = .replace(PlaylistArtworkSelection(data: data,
                                                                       isPNG: identifier == UTType.png.identifier,
                                                                       image: image))
            issue = nil
            return true
        } catch {
            issue = error.localizedDescription
            return false
        }
    }
}

private struct PlaylistTracksSheet: View {
    let client: Navidrome
    let playlist: MusicPlaylist
    let checkSession: () throws -> Void
    let onSave: () -> Void
    @Environment(\.dismiss) private var dismiss
    @LocalState private var entries: [Entry] = []
    @LocalState private var originalSongIDs: [String]?
    @LocalState private var needsReload = false
    @LocalState private var dropTarget: UUID?
    @LocalState private var selectedEntry: UUID?

    private struct Entry: Identifiable {
        let id = UUID()
        let song: Song
    }

    private static let dragPrefix = "pulse-playlist-track:"
    private static let rowHeight: CGFloat = 28
    @LocalState private var busy = false
    @LocalState private var issue: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("编辑歌曲").font(MusicTypography.sectionTitle)
            List(selection: $selectedEntry) {
                ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                    HStack {
                        Image(systemName: "line.3.horizontal")
                            .foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                        Text(entry.song.title).lineLimit(1)
                        Spacer()
                        Button("上移", systemImage: "chevron.up") { move(entry.id, by: -1) }
                            .disabled(index == 0)
                        Button("下移", systemImage: "chevron.down") { move(entry.id, by: 1) }
                            .disabled(index == entries.count - 1)
                        Button("移除", systemImage: "minus.circle", role: .destructive) {
                            removeEntry(entry.id)
                        }
                    }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .frame(height: Self.rowHeight)
                    .tag(entry.id)
                    .background(dropTarget == entry.id ? Color.pulse.opacity(0.12) : .clear,
                                in: RoundedRectangle(cornerRadius: 6))
                    .contentShape(Rectangle())
                    .draggable(Self.dragPrefix + entry.id.uuidString)
                    .dropDestination(for: String.self) { items, location in
                        moveEntry(items, onto: entry.id, after: location.y >= Self.rowHeight / 2)
                    } isTargeted: { targeted in
                        if targeted { dropTarget = entry.id }
                        else if dropTarget == entry.id { dropTarget = nil }
                    }
                }
            }
            .onDeleteCommand {
                if let selectedEntry { removeEntry(selectedEntry) }
            }
            if let issue { Text(issue).foregroundStyle(Color.pulse) }
            HStack {
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                if needsReload {
                    Button("放弃更改并重新载入") { Task { await reloadTracks() } }
                        .buttonStyle(.glass)
                } else {
                    Button("保存") { Task { await saveTracks() } }
                        .buttonStyle(.glassProminent)
                        .keyboardShortcut(.defaultAction)
                        .disabled(originalSongIDs == nil || entries.map(\.song.id) == originalSongIDs)
                }
            }
        }
        .padding(22)
        .frame(width: 500, height: 380)
        .onAppear {
            if originalSongIDs == nil { loadEntries(playlist.entry ?? []) }
        }
        .disabled(busy)
        .interactiveDismissDisabled(busy)
    }

    private func move(_ id: UUID, by distance: Int) {
        guard !busy, let source = entries.firstIndex(where: { $0.id == id }),
              entries.indices.contains(source + distance) else { return }
        entries.swapAt(source, source + distance)
    }

    private func removeEntry(_ id: UUID) {
        guard !busy, let index = entries.firstIndex(where: { $0.id == id }) else { return }
        entries.remove(at: index)
        if dropTarget == id { dropTarget = nil }
        if selectedEntry == id {
            selectedEntry = entries.isEmpty ? nil : entries[min(index, entries.count - 1)].id
        }
    }

    private func moveEntry(_ items: [String], onto destination: UUID, after: Bool) -> Bool {
        guard !busy, items.count == 1, let payload = items.first,
              payload.hasPrefix(Self.dragPrefix),
              let id = UUID(uuidString: String(payload.dropFirst(Self.dragPrefix.count))),
              id != destination, let source = entries.firstIndex(where: { $0.id == id }),
              let target = entries.firstIndex(where: { $0.id == destination }) else { return false }
        let targetAfterRemoval = target - (source < target ? 1 : 0)
        let insertion = targetAfterRemoval + (after ? 1 : 0)
        guard insertion != source else { return true }
        let entry = entries.remove(at: source)
        entries.insert(entry, at: insertion)
        return true
    }

    private func saveTracks() async {
        guard !busy, !needsReload, let originalSongIDs else { return }
        busy = true
        issue = nil
        var attemptedWrite = false
        defer { busy = false }
        do {
            try checkSession()
            let latest = try await client.playlist(id: playlist.id).entry ?? []
            try checkSession()
            let desired = entries.map(\.song)
            let desiredIDs = desired.map(\.id)
            let latestIDs = latest.map(\.id)
            if latestIDs != desiredIDs {
                guard latestIDs == originalSongIDs else {
                    needsReload = true
                    issue = "列表已在其他地方更改。重新载入会放弃这次编辑。"
                    onSave()
                    return
                }
                attemptedWrite = true
                if desired.isEmpty {
                    try await client.removePlaylistTracks(id: playlist.id, indices: Array(latest.indices))
                } else {
                    try await client.replacePlaylistTracks(id: playlist.id, songs: desired)
                }
                try checkSession()
                let saved = try await client.playlist(id: playlist.id).entry ?? []
                try checkSession()
                guard saved.map(\.id) == desiredIDs else {
                    needsReload = true
                    issue = "服务器上的曲目顺序与编辑结果不一致。请重新载入后检查。"
                    onSave()
                    return
                }
            }
            onSave()
            dismiss()
        } catch {
            if attemptedWrite, (try? checkSession()) != nil {
                onSave()
                issue = "无法确认服务器上的播放列表顺序。你的编辑已保留，重试前会先核对服务器。\(error.localizedDescription)"
            } else {
                issue = error.localizedDescription
            }
        }
    }

    private func reloadTracks() async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do {
            try checkSession()
            let latest = try await client.playlist(id: playlist.id)
            try checkSession()
            loadEntries(latest.entry ?? [])
            needsReload = false
            issue = nil
        } catch {
            issue = error.localizedDescription
        }
    }

    private func loadEntries(_ songs: [Song]) {
        originalSongIDs = songs.map(\.id)
        entries = songs.map(Entry.init(song:))
        selectedEntry = nil
        dropTarget = nil
    }
}

struct AddToPlaylistSheet: View {
    let client: Navidrome
    let songs: [Song]
    @Environment(\.dismiss) private var dismiss
    @Environment(Library.self) private var library: Library?
    @LocalState private var busy = false
    @LocalState private var issue: String?

    private var canWrite: Bool {
        guard let library else { return true }
        return !library.restoredOffline && library.client?.sessionID == client.sessionID
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("添加到播放列表").font(MusicTypography.sectionTitle)
            Text(songs.count == 1 ? (songs.first?.title ?? "") : "\(songs.count) 首歌曲")
                .foregroundStyle(.secondary)
            if canWrite {
                LibraryResource(empty: "没有可编辑的播放列表", icon: "music.note.list", load: {
                    try await client.editablePlaylists()
                }) { playlists in
                    List(playlists) { playlist in
                        Button(playlist.name) { Task { await add(to: playlist) } }
                            .buttonStyle(.borderless)
                    }
                }
            } else {
                ContentUnavailableView("播放列表暂不可编辑", systemImage: "music.note.list")
            }
            if let issue { Text(issue).foregroundStyle(Color.pulse) }
            Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
        }
        .padding(22)
        .frame(width: 420, height: 330)
        .disabled(busy)
        .interactiveDismissDisabled(busy)
    }

    private func add(to playlist: MusicPlaylist) async {
        guard canWrite, !busy else { return }
        busy = true
        issue = nil
        defer { busy = false }
        do {
            try await client.addToPlaylist(id: playlist.id, songIDs: songs.map(\.id))
            guard canWrite else { return }
            library?.playlistRevision += 1
            dismiss()
        } catch {
            if canWrite { issue = error.localizedDescription }
        }
    }
}

struct PlaylistSongLookup: View {
    let client: Navidrome
    let song: Song
    var sourcePlaylistID: String? = nil
    let select: (MusicPlaylist) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(Library.self) private var library: Library?
    @LocalState private var matches: [MusicPlaylist]?
    @LocalState private var unreadableCount = 0
    @LocalState private var issue: String?
    @LocalState private var attempt = 0
    @LocalState private var searching = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("在播放列表中显示").font(MusicTypography.detailTitle)
            Text(song.title).foregroundStyle(.secondary).lineLimit(1)
            Group {
                if let issue, matches?.isEmpty != false {
                    ContentUnavailableView {
                        Label("无法查找播放列表", systemImage: "exclamationmark.circle")
                    } description: {
                        Text(issue)
                    } actions: {
                        Button("重试") { attempt += 1 }
                    }
                } else if let matches {
                    if matches.isEmpty {
                        ContentUnavailableView(unreadableCount == 0 ? "没有包含这首歌的播放列表" : "已查找的列表中没有这首歌",
                                               systemImage: "music.note.list")
                    } else {
                        ScrollView {
                            VStack(spacing: 6) {
                                ForEach(matches) { playlist in
                                    Button { select(playlist) } label: {
                                        HStack {
                                            Label(playlist.name, systemImage: "music.note.list")
                                            Spacer()
                                            Image(systemName: "chevron.right").foregroundStyle(.secondary)
                                        }
                                        .padding(9)
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }
                } else {
                    ProgressView("正在查找播放列表…")
                }
            }
            .frame(maxWidth: .infinity, minHeight: 160, maxHeight: 260)
            if let issue, matches?.isEmpty == false {
                HStack {
                    Text(issue).foregroundStyle(.secondary)
                    Spacer()
                    Button("重试") { attempt += 1 }.buttonStyle(.glass)
                }
                .font(MusicTypography.body)
            } else if searching, matches?.isEmpty == false {
                ProgressView("正在查找其他播放列表…").controlSize(.small)
            }
            if unreadableCount > 0 {
                HStack {
                    Text("有 \(unreadableCount) 个播放列表无法读取。").foregroundStyle(.secondary)
                    Spacer()
                    Button("重试") { attempt += 1 }.buttonStyle(.glass)
                }
                .font(MusicTypography.body)
            }
            Button("取消") { dismiss() }
                .buttonStyle(.glass)
                .keyboardShortcut(.cancelAction)
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(22)
        .frame(width: 420)
        .task(id: [attempt, library?.playlistRevision ?? 0,
                   library?.restoredOffline == true ? library?.downloadRevision ?? 0 : -1]) {
            issue = nil
            matches = nil
            unreadableCount = 0
            searching = true
            defer { if !Task.isCancelled { searching = false } }
            if library?.restoredOffline == true {
                let found = OfflineAudio.playlistSnapshots(using: client).filter {
                    $0.entry?.contains(where: { $0.id == song.id }) == true
                }
                matches = found.filter { $0.id == sourcePlaylistID } + found.filter { $0.id != sourcePlaylistID }
                return
            }
            do {
                let preferred: MusicPlaylist?
                if let sourcePlaylistID,
                   let source = try? await client.playlist(id: sourcePlaylistID),
                   source.entry?.contains(where: { $0.id == song.id }) == true {
                    try Task.checkCancellation()
                    preferred = source
                    matches = [source]
                } else {
                    preferred = nil
                }
                try Task.checkCancellation()
                let found = try await client.playlists(containing: song.id, excluding: preferred?.id)
                try Task.checkCancellation()
                matches = (preferred.map { [$0] } ?? []) + found.playlists
                unreadableCount = found.unreadableCount
            } catch {
                if !Task.isCancelled { issue = error.localizedDescription }
            }
        }
    }
}
