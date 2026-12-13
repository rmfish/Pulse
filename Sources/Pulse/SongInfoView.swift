import AppKit
import AVFoundation
import SwiftUI

private struct SongInfoActionKey: FocusedValueKey {
    typealias Value = () -> Void
}

extension FocusedValues {
    var showSongInfo: (() -> Void)? {
        get { self[SongInfoActionKey.self] }
        set { self[SongInfoActionKey.self] = newValue }
    }
}

struct SelectedTrackCommands: ViewModifier {
    let song: Song?
    let client: Navidrome
    let playback: Playback
    var infoTracks: [Song] = []
    var infoIndex: Int?
    var albumOrigin: QueueEntry.AlbumTrack? = nil
    var playlistDestination: PlaylistDestinationMenu? = nil
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.showSongInLibrary) private var showSongInLibrary
    @Environment(\.showPlaybackSongLocation) private var showLocationRequest
    @Environment(Library.self) private var library: Library?
    @LocalState private var infoSongs: SongInfoSequence?
    @LocalState private var playlistSong: Song?

    func body(content: Content) -> some View {
        let selected = isEnabled ? song : nil
        content
            .focusedSceneValue(\.showSongInfo, selected.map { song in { openInfo(for: song) } })
            .focusedSceneValue(\.songLibrarySelection, selected.map {
                SongLibrarySelection(song: $0, action: showSongInLibrary, albumTrack: albumOrigin,
                                     locationRequest: showLocationRequest)
            })
            .focusedSceneValue(\.trackSelectionActions, selected.map(trackActions))
            .focusedSceneValue(\.playlistDestinations, canWriteToServer && selected != nil ? playlistDestination : nil)
            .focusedSceneValue(\.addPlaylistTracks, canWriteToServer ? selected.map { song in
                { if canWriteToServer { playlistSong = song } }
            } : nil)
            .sheet(item: $infoSongs) { $0.view(using: client) }
            .sheet(item: $playlistSong) { AddToPlaylistSheet(client: client, songs: [$0]) }
    }

    private func openInfo(for song: Song) {
        if let index = infoIndex ?? infoTracks.firstIndex(where: { $0.id == song.id }),
           infoTracks.indices.contains(index), infoTracks[index].id == song.id {
            infoSongs = SongInfoSequence(songs: infoTracks, index: index)
        } else {
            infoSongs = SongInfoSequence(songs: [song], index: 0)
        }
    }

    private var canWriteToServer: Bool {
        library?.restoredOffline == false && library?.client?.sessionID == client.sessionID
    }

    private func trackActions(for song: Song) -> TrackSelectionActions {
        let station: (() -> Void)? = playback.canStartSongStation(song, using: client)
            ? { playback.startSongStation(song, using: client) } : nil
        let download: (() -> Void)?
        if let library, library.canDownload(song, using: client) {
            download = { library.startDownloads([song], using: client) }
        } else {
            download = nil
        }
        return TrackSelectionActions(enqueue: { next in
            playback.enqueue([song], next: next, using: client, albumTracks: albumOrigin.map { [$0] })
        },
                                     createStation: station, download: download)
    }
}

struct SongInfoSequence: Identifiable {
    let id = UUID()
    let songs: [Song]
    let index: Int

    @MainActor @ViewBuilder func view(using client: Navidrome) -> some View {
        if songs.count == 1 {
            SongInfoView(song: songs[index], client: client)
        } else {
            SongInfoSequenceView(songs: songs, client: client, index: index)
        }
    }
}

private struct SongInfoSequenceView: View {
    let songs: [Song]
    let client: Navidrome
    @LocalState var index: Int
    @LocalState private var tab = SongInfoView.Tab.details

    var body: some View {
        SongInfoView(song: songs[index], client: client, tabSelection: $tab) { step, save in
            let next = index + step
            guard songs.indices.contains(next), save() else { return }
            index = next
        }
        .id(index)
    }
}

private struct SongInfoKeyboardNavigation: NSViewRepresentable {
    let navigate: (Int) -> Void

    func makeNSView(context: Context) -> Anchor { Anchor() }

    func updateNSView(_ view: Anchor, context: Context) { view.navigate = navigate }

    static func dismantleNSView(_ view: Anchor, coordinator: ()) { view.stopMonitoring() }

    final class Anchor: NSView {
        var navigate: ((Int) -> Void)?
        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stopMonitoring()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, event.window === window,
                      event.modifierFlags.intersection([.command, .option, .control, .shift]) == .command else { return event }
                switch event.charactersIgnoringModifiers {
                case "[": navigate?(-1)
                case "]": navigate?(1)
                default: return event
                }
                return nil
            }
        }

        func stopMonitoring() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }
    }
}

struct SongInfoView: View {
    let song: Song
    let client: Navidrome
    var tabSelection: Binding<Tab>? = nil
    var navigate: ((Int, () -> Bool) -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @Environment(Library.self) private var library
    @LocalState private var ratingIssue: String?
    @LocalState private var favoriteIssue: String?
    @LocalState private var details: Song?
    @LocalState private var sortingAlbum: Album?
    @LocalState private var sortingArtistNames: [String: String] = [:]
    @LocalState private var lyricsResponse: (request: LyricsRequest, result: Result<Lyrics?, Error>)?
    @LocalState private var lyricsAttempt = 0
    @LocalState private var editsCustomLyrics: Bool?
    @LocalState private var customLyricsDraft = ""
    @FocusState private var customLyricsFocused: Bool
    @FocusState private var artworkFocused: Bool
    @LocalState private var localTab = Tab.details
    @LocalState private var artworkResponse: (id: String, image: NSImage?)?
    @LocalState private var artworkAttempt = 0
    @LocalState private var volumeAdjustment: Double?
    @LocalState private var skipWhenShuffling: Bool?
    @LocalState private var rememberPlaybackPosition: Bool?
    @LocalState private var startEnabled: Bool?
    @LocalState private var endEnabled: Bool?
    @LocalState private var startText: String?
    @LocalState private var endText: String?
    @LocalState private var localAudioDuration: Double?
    @LocalState private var showsRangeIssue = false

    enum Tab: String, CaseIterable {
        case details = "详细信息"
        case artwork = "插图"
        case lyrics = "歌词"
        case options = "选项"
        case sorting = "分类"
        case file = "文件"
    }

    private var tab: Tab { tabSelection?.wrappedValue ?? localTab }

    private struct AlbumMetadataRequest: Equatable {
        let id: String
        let offline: Bool
    }

    private var albumMetadataRequest: AlbumMetadataRequest? {
        guard tab == .details || tab == .sorting, let id = item.albumId ?? song.albumId else { return nil }
        return AlbumMetadataRequest(id: id, offline: library.restoredOffline)
    }

    private var albumNumbering: (trackTotal: Int?, disc: Int?, discTotal: Int?) {
        guard let tracks = sortingAlbum?.song, tracks.contains(where: { $0.id == item.id }) else {
            return (nil, item.discNumber, nil)
        }
        let discs = Set(tracks.map { $0.discNumber ?? 1 })
        let disc = item.discNumber ?? (discs == [1] ? 1 : nil)
        let discTotal = discs.min() == 1 && discs.max() == discs.count ? discs.count : nil
        guard let disc else { return (nil, nil, discTotal) }
        let discTracks = tracks.filter { ($0.discNumber ?? 1) == disc }
        let numbers = Set(discTracks.compactMap(\.track))
        let trackTotal = numbers.min() == 1 && numbers.max() == discTracks.count &&
            numbers.count == discTracks.count ? discTracks.count : nil
        return (trackTotal, disc, discTotal)
    }

    private struct ArtworkRequest: Equatable {
        let id: String?
        let attempt: Int
    }

    private struct LyricsRequest: Equatable {
        let offline: Bool
        let attempt: Int
    }

    private var storedCustomLyrics: String? { client.customLyrics(songID: song.id) }

    private var customLyricsEnabled: Bool { editsCustomLyrics ?? (storedCustomLyrics != nil) }

    private var customLyricsBinding: Binding<Bool> {
        Binding(get: { customLyricsEnabled }, set: { enabled in
            if editsCustomLyrics == nil {
                customLyricsDraft = storedCustomLyrics ?? serverLyricsText ?? ""
            }
            editsCustomLyrics = enabled
        })
    }

    private var serverLyricsText: String? {
        guard lyricsResponse?.request == lyricsRequest,
              case .success(let lyrics?) = lyricsResponse?.result else { return nil }
        return lyrics.line.map(\.value).joined(separator: "\n")
    }

    private var lyricsRequest: LyricsRequest? {
        guard tab == .lyrics, !customLyricsEnabled, library.client?.sessionID == client.sessionID else { return nil }
        return LyricsRequest(offline: library.restoredOffline, attempt: lyricsAttempt)
    }

    private var artworkID: String? {
        (item.coverArt ?? song.coverArt).flatMap { $0.isEmpty ? nil : $0 }
    }

    private var displayedArtwork: NSImage? {
        guard artworkResponse?.id == artworkID else { return nil }
        return artworkResponse?.image
    }

    private func copyArtwork(_ image: NSImage) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.writeObjects([image])
    }

    private var item: Song { details ?? song }

    private var trackArtists: [SongArtistReference] {
        if let artists = item.artists, !artists.isEmpty { return artists }
        return item.artist.map { [SongArtistReference(id: item.artistId, name: $0)] } ?? []
    }

    private var albumArtistName: String? { item.displayAlbumArtist ?? sortingAlbum?.artist }

    private var albumArtists: [SongArtistReference] {
        if let artists = item.albumArtists, !artists.isEmpty { return artists }
        guard let name = albumArtistName else { return [] }
        let id = sortingAlbum?.artist == name ? sortingAlbum?.artistId : nil
        return [SongArtistReference(id: id, name: name)]
    }

    private var composers: [SongArtistReference] {
        item.contributors?.filter { $0.role == "composer" }.map(\.artist) ?? []
    }

    private var sortingArtistIDs: [String] {
        Set((trackArtists + albumArtists + composers).compactMap(\.id).filter { !$0.isEmpty }).sorted()
    }

    private func sortedArtistNames(_ references: [SongArtistReference], fallback: String?) -> String? {
        guard !references.isEmpty else { return fallback }
        return references.map { reference in
            reference.id.flatMap { sortingArtistNames[$0] } ?? reference.name
        }.joined(separator: "、")
    }

    private var savedRange: TrackPlaybackRange { Playback.playbackRange(for: song, using: client) }

    private var playbackOptionDuration: Double? {
        let duration = library.measuredDuration(for: song, using: client) ??
            localAudioDuration ?? item.duration.map(Double.init)
        return duration.flatMap { $0 > 0 ? ($0 * 1000).rounded() / 1000 : nil }
    }

    private var optionsAudioFile: URL? {
        guard tab == .options else { return nil }
        _ = library.downloadRevision
        return OfflineAudio.file(for: song, using: client)
    }

    private func playbackTime(_ value: String) -> Double? {
        let fields = value.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ":", omittingEmptySubsequences: false)
        guard (1...3).contains(fields.count), let seconds = fields.last.flatMap({ Double($0) }),
              seconds.isFinite, seconds >= 0, fields.count == 1 || seconds < 60 else { return nil }
        var total = seconds
        for (index, field) in fields.dropLast().reversed().enumerated() {
            guard let part = Int(field), part >= 0, index != 0 || fields.count != 3 || part < 60 else { return nil }
            total += Double(part) * (index == 0 ? 60 : 3600)
        }
        return total < 86_400_000 ? total : nil
    }

    private func timeText(_ value: Double) -> String {
        let milliseconds = Int((value * 1000).rounded())
        let whole = milliseconds / 1000
        let base = String(format: "%d:%02d", whole / 60, whole % 60)
        let remainder = milliseconds % 1000
        return remainder == 0 ? base : base + String(format: ".%03d", remainder)
    }

    private func savePlaybackRange() -> Bool {
        guard startEnabled != nil || endEnabled != nil || startText != nil || endText != nil else { return true }
        let usesStart = startEnabled ?? (savedRange.start != nil)
        let usesEnd = endEnabled ?? (savedRange.end != nil)
        let start = usesStart ? playbackTime(startText ?? timeText(savedRange.start ?? 0)) : nil
        let duration = playbackOptionDuration
        let end = usesEnd ? playbackTime(endText ?? timeText(savedRange.end ?? duration ?? 0)) : nil
        guard !usesStart || start != nil, !usesEnd || end != nil,
              end.map({ $0 > (start ?? 0) }) ?? true,
              duration.map({ (start ?? 0) < $0 && (end ?? 0) <= $0 }) ?? true else {
            showsRangeIssue = true
            return false
        }
        library.savePlaybackRange(TrackPlaybackRange(start: start, end: end), for: song, using: client)
        return true
    }

    private func saveChanges() -> Bool {
        guard savePlaybackRange() else { return false }
        if let editsCustomLyrics {
            library.saveCustomLyrics(editsCustomLyrics ? customLyricsDraft : nil, for: song, using: client)
        }
        if let volumeAdjustment {
            library.saveVolumeAdjustment(volumeAdjustment, for: song, using: client)
        }
        if let skipWhenShuffling {
            library.saveSkipWhenShuffling(skipWhenShuffling, for: song, using: client)
        }
        if let rememberPlaybackPosition {
            library.saveRememberPlaybackPosition(rememberPlaybackPosition, for: song, using: client)
        }
        return true
    }

    var body: some View {
        let favorite = library.isSongFavorite(song)
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Artwork(client: client, id: item.coverArt ?? song.coverArt, size: 90, cornerRadius: 5)
                VStack(alignment: .leading, spacing: 4) {
                    Text(item.title).font(.system(size: 20)).foregroundStyle(.primary).lineLimit(2)
                    if let artist = item.artist, !artist.isEmpty { Text(artist).lineLimit(1) }
                    if let album = item.album, !album.isEmpty { Text(album).lineLimit(1) }
                }
                .font(.system(size: 14))
                .foregroundStyle(.secondary)
                Spacer(minLength: 8)
                Button {
                    Task {
                        do { try await library.toggleFavorite(song, using: client) }
                        catch { favoriteIssue = error.localizedDescription }
                    }
                } label: {
                    Label(favorite ? "取消喜爱" : "喜爱", systemImage: favorite ? "star.fill" : "star")
                        .labelStyle(.iconOnly)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Color.pulse)
                }
                .buttonStyle(.glass)
                .buttonBorderShape(.circle)
                .padding(.trailing, 8)
                .disabled(!library.canEditFavorites || library.client?.sessionID != client.sessionID)
                .accessibilityAddTraits(favorite ? .isSelected : [])
            }
            .padding(12)
            .background(.primary.opacity(0.055))
            SongInfoTabs(selection: tabSelection ?? $localTab)
                .padding(.horizontal, 10)

            Group {
                if tab == .lyrics, customLyricsEnabled {
                    TextEditor(text: Binding(
                        get: { editsCustomLyrics == nil ? storedCustomLyrics ?? "" : customLyricsDraft },
                        set: {
                            customLyricsDraft = $0
                            editsCustomLyrics = true
                        }
                    ))
                    .font(MusicTypography.body)
                    .scrollContentBackground(.hidden)
                    .focused($customLyricsFocused)
                    .reservesPlaybackKeys()
                    .accessibilityLabel("自定义歌词")
                } else {
                    ScrollView {
                        tabContent.frame(maxWidth: .infinity, alignment: .topLeading)
                            .padding(.vertical, 5)
                    }
                }
            }
            .frame(minHeight: 225, idealHeight: 456, maxHeight: 456)
            .padding(.horizontal, 18)

            HStack {
                if tab == .lyrics {
                    Toggle("自定义歌词", isOn: customLyricsBinding)
                        .toggleStyle(.checkbox)
                        .font(MusicTypography.body)
                }
                Spacer()
                Button("取消", role: .cancel) { dismiss() }
                    .buttonStyle(.glass)
                    .keyboardShortcut(.cancelAction)
                Button("好") {
                    guard saveChanges() else { return }
                    dismiss()
                }
                    .buttonStyle(.glassProminent)
                    .keyboardShortcut(.defaultAction)
            }
            .padding([.horizontal, .bottom], 20)
        }
        .frame(width: 584)
        .background {
            if let navigate {
                SongInfoKeyboardNavigation { step in navigate(step, saveChanges) }
            }
        }
        .onChange(of: customLyricsEnabled) { _, enabled in
            if tab == .lyrics { customLyricsFocused = enabled }
        }
        .alert("播放时间无效", isPresented: $showsRangeIssue) {
            Button("好", role: .cancel) {}
        } message: {
            Text("请输入秒数或分:秒。停止时间须晚于开始时间，并且都须在歌曲时长内。")
        }
        .alert("无法更新喜爱歌曲", isPresented: Binding(
            get: { favoriteIssue != nil }, set: { if !$0 { favoriteIssue = nil } }
        )) {
            Button("好", role: .cancel) {}
        } message: {
            Text(favoriteIssue ?? "")
        }
        .alert("无法保存评分", isPresented: Binding(
            get: { ratingIssue != nil }, set: { if !$0 { ratingIssue = nil } }
        )) {
            Button("好", role: .cancel) {}
        } message: {
            Text(ratingIssue ?? "")
        }
        .task(id: library.restoredOffline) {
            guard !library.restoredOffline else { return }
            let loaded = try? await client.song(id: song.id)
            if !Task.isCancelled { details = loaded }
        }
        .task(id: optionsAudioFile) {
            guard let file = optionsAudioFile else {
                localAudioDuration = nil
                return
            }
            let length = try? await AVURLAsset(url: file).load(.duration).seconds
            guard !Task.isCancelled, optionsAudioFile == file else { return }
            localAudioDuration = length.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        }
        .task(id: albumMetadataRequest) {
            guard let request = albumMetadataRequest else { return }
            if request.offline {
                if sortingAlbum?.id != request.id {
                    sortingAlbum = OfflineAudio.albumSnapshot(id: request.id, using: client)
                }
                return
            }
            guard sortingAlbum?.id != request.id || sortingAlbum?.song == nil else { return }
            let loaded = try? await client.album(id: request.id)
            if !Task.isCancelled, albumMetadataRequest == request { sortingAlbum = loaded }
        }
        .task(id: tab == .sorting && !library.restoredOffline ? sortingArtistIDs : []) {
            guard tab == .sorting, !library.restoredOffline,
                  library.client?.sessionID == client.sessionID else { return }
            for id in sortingArtistIDs where sortingArtistNames[id] == nil {
                guard !Task.isCancelled else { return }
                let artist = try? await client.artist(id: id)
                guard !Task.isCancelled, library.client?.sessionID == client.sessionID else { return }
                if let artist {
                    sortingArtistNames[id] = artist.sortName.flatMap { $0.isEmpty ? nil : $0 } ?? artist.name
                }
            }
        }
        .task(id: ArtworkRequest(id: tab == .artwork ? artworkID : nil, attempt: artworkAttempt)) {
            guard tab == .artwork, let id = artworkID else { return }
            let image = await ArtworkImages.load(id: id, size: 768, using: client)
            guard !Task.isCancelled, artworkID == id else { return }
            artworkResponse = (id, image)
        }
        .task(id: lyricsRequest) { [request = lyricsRequest] in
            guard let request, lyricsResponse?.request != request else { return }
            do {
                let loaded = try await client.lyrics(songID: song.id, offline: request.offline)
                try Task.checkCancellation()
                guard lyricsRequest == request else { return }
                lyricsResponse = (request, .success(loaded))
            } catch {
                if !Task.isCancelled, lyricsRequest == request { lyricsResponse = (request, .failure(error)) }
            }
        }
    }

    @ViewBuilder private var tabContent: some View {
        switch tab {
        case .details:
            let numbering = albumNumbering
            Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 4) {
                field("标题", item.title)
                field("艺人", item.artist)
                field("专辑", item.album)
                field("专辑艺人", albumArtistName)
                field("作曲者", item.displayComposer)
                field("归类", item.groupings?.joined(separator: "、"))
                field("类型", item.genre)
                field("年份", item.year.map(String.init), width: 76)
                numberPair("音轨", item.track, total: numbering.trackTotal)
                numberPair("光盘编号", numbering.disc, total: numbering.discTotal)
                GridRow {
                    metadataLabel("合辑")
                    if let isCompilation = sortingAlbum?.isCompilation {
                        Toggle("专辑是多个艺人的歌曲合辑", isOn: .constant(isCompilation))
                            .toggleStyle(.checkbox)
                            .disabled(true)
                    } else {
                        Text("—").foregroundStyle(.secondary)
                    }
                }
                .font(MusicTypography.body)
                GridRow {
                    metadataLabel("评分")
                    HStack(spacing: 12) {
                        SongRatingStars(rating: library.rating(for: item), setRating: saveRating)
                        Button("清除评分") { saveRating(0) }
                            .buttonStyle(.borderless)
                            .disabled(library.rating(for: item) == 0)
                    }
                    .disabled(library.restoredOffline || library.songRatingsSaving.contains(item.id))
                }
                .font(MusicTypography.body)
                field("BPM", item.bpm.map { $0.formatted() }, width: 76)
                GridRow {
                    metadataLabel("播放次数")
                    HStack(spacing: 6) {
                        Text(item.playCount.map { $0.formatted() } ?? "—")
                        if let played = item.lastPlayedAt {
                            Text("（上次播放时间：\(played.formatted(date: .numeric, time: .shortened))）")
                                .foregroundStyle(.secondary)
                        }
                    }
                    .textSelection(.enabled)
                }
                .font(MusicTypography.body)
                field("注释", item.comment, lineLimit: nil)
            }
            .padding(.trailing, 18)
        case .artwork:
            VStack(alignment: .leading, spacing: 8) {
                Text("专辑插图")
                    .font(MusicTypography.body)
                    .foregroundStyle(.secondary)
                if let image = displayedArtwork {
                    Image(nsImage: image)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 372, height: 372)
                        .clipShape(.rect(cornerRadius: 4))
                        .contentShape(Rectangle())
                        .focusable()
                        .focused($artworkFocused)
                        .onTapGesture { artworkFocused = true }
                        .onCopyCommand { [NSItemProvider(object: image)] }
                        .accessibilityLabel("专辑插图")
                        .accessibilityAction(named: Text("拷贝插图")) { copyArtwork(image) }
                        .contextMenu {
                            Button("拷贝插图") { copyArtwork(image) }
                        }
                } else {
                    VStack(spacing: 10) {
                        if artworkID == nil {
                            Label("暂无插图", systemImage: "photo")
                        } else if artworkResponse?.id == artworkID {
                            Label("无法加载插图", systemImage: "photo")
                            Button("重试") {
                                artworkResponse = nil
                                artworkAttempt += 1
                            }
                            .buttonStyle(.glass)
                        } else {
                            ProgressView("正在加载插图…")
                                .controlSize(.small)
                        }
                    }
                    .foregroundStyle(.secondary)
                    .frame(width: 372, height: 372)
                    .background(.quaternary.opacity(0.35), in: .rect(cornerRadius: 4))
                }
            }
            .padding(.top, 12)
            .frame(maxWidth: .infinity)
        case .lyrics:
            switch lyricsResponse?.request == lyricsRequest ? lyricsResponse?.result : nil {
            case .success(let lyrics?):
                Text(lyrics.line.map(\.value).joined(separator: "\n"))
                    .font(MusicTypography.body)
                    .textSelection(.enabled)
            case .success(nil):
                Text("暂无歌词").foregroundStyle(.secondary)
            case .failure(let error):
                VStack(alignment: .leading, spacing: 8) {
                    Text(error.localizedDescription).foregroundStyle(.secondary)
                    Button("重试") { lyricsAttempt += 1 }.buttonStyle(.glass)
                }
            case nil:
                if lyricsRequest == nil {
                    Text("当前连接已变更。").foregroundStyle(.secondary)
                } else {
                    ProgressView("正在加载歌词…").controlSize(.small)
                }
            }
        case .options:
            Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 10) {
                GridRow {
                    optionLabel("媒体种类")
                    Text("音乐")
                }
                .font(MusicTypography.body)
                timeOption("开始", enabled: $startEnabled, text: $startText,
                           saved: savedRange.start, defaultTime: 0)
                timeOption("停止", enabled: $endEnabled, text: $endText,
                           saved: savedRange.end, defaultTime: playbackOptionDuration ?? 0)
                GridRow(alignment: .top) {
                    optionLabel("播放")
                    VStack(alignment: .leading, spacing: 6) {
                        Toggle("记住播放位置", isOn: Binding(
                            get: {
                                rememberPlaybackPosition ?? UserDefaults.standard.bool(
                                    forKey: Playback.rememberPositionKey(for: song, using: client)
                                )
                            },
                            set: { rememberPlaybackPosition = $0 }
                        ))
                        Toggle("随机播放时跳过", isOn: Binding(
                            get: {
                                skipWhenShuffling ?? UserDefaults.standard.bool(
                                    forKey: Playback.skipWhenShufflingKey(for: song, using: client)
                                )
                            },
                            set: { skipWhenShuffling = $0 }
                        ))
                    }
                    .toggleStyle(.checkbox)
                }
                .font(MusicTypography.body)
                GridRow(alignment: .top) {
                    optionLabel("音量调整")
                    VStack(spacing: 4) {
                        Slider(value: Binding(
                            get: {
                                volumeAdjustment ?? UserDefaults.standard.double(
                                    forKey: Playback.volumeAdjustmentKey(for: song, using: client)
                                )
                            },
                            set: { volumeAdjustment = $0 }
                        ), in: -100...100, step: 1) {
                            Text("音量调整")
                        }
                        .labelsHidden()
                        HStack {
                            Text("−100%")
                            Spacer()
                            Text("无")
                            Spacer()
                            Text("+100%")
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    }
                    .frame(width: 200)
                }
                .font(MusicTypography.body)
            }
        case .sorting:
            Grid(alignment: .trailing, horizontalSpacing: 8, verticalSpacing: 4) {
                sortingPair("标题", item.title, sortedAs: item.sortingTitle)
                sortingPair("专辑", item.album, sortedAs: sortingAlbum?.sortingTitle ?? item.album)
                sortingPair("专辑艺人", albumArtistName,
                            sortedAs: sortedArtistNames(albumArtists, fallback: albumArtistName))
                sortingPair("艺人", item.artist,
                            sortedAs: sortedArtistNames(trackArtists, fallback: item.artist))
                sortingPair("作曲者", item.displayComposer,
                            sortedAs: sortedArtistNames(composers, fallback: item.displayComposer))
            }
            .padding(.trailing, 18)
        case .file:
            let _ = library.downloadRevision
            let localFile = OfflineAudio.file(for: item, using: client)
            let localValues = try? localFile?.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            Grid(alignment: .trailing, horizontalSpacing: 8, verticalSpacing: 7) {
                let format = localFile?.pathExtension ?? item.suffix
                fileRow(localFile == nil ? "可用" : "种类",
                        format.flatMap { $0.isEmpty ? nil : "\($0.uppercased()) 音频" })
                fileRow("时长", item.duration.map { clockText(Double($0)) })
                fileRow("大小", localValues?.fileSize.map { Int64($0).formatted(.byteCount(style: .file)) },
                        fallback: localFile == nil ? "流播放" : "—")
                if let bitRate = item.bitRate, bitRate > 0 {
                    fileRow("比特率", "\(bitRate.formatted()) kbps")
                }
                if let samplingRate = item.samplingRate, samplingRate > 0 {
                    fileRow("采样率", "\((Double(samplingRate) / 1000).formatted()) kHz")
                }
                if let bitDepth = item.bitDepth, bitDepth > 0 {
                    fileRow("位深度", "\(bitDepth.formatted()) 位")
                }
                if let channels = item.channelCount, channels > 0 {
                    fileRow("声道", channels == 1 ? "单声道" : channels == 2 ? "立体声" : channels.formatted())
                }
                if let modified = localValues?.contentModificationDate {
                    fileRow("修改日期", modified.formatted(date: .numeric, time: .shortened), top: 9)
                }
                fileRow("添加日期", item.addedAt?.formatted(date: .numeric, time: .shortened),
                        top: localValues?.contentModificationDate == nil ? 9 : 0)
                fileRow("云端状态", "Navidrome", top: 9)
                if let localFile {
                    GridRow {
                        fileLabel("位置")
                        HStack(spacing: 8) {
                            Text(localFile.lastPathComponent)
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .help(localFile.path)
                            Button("在 Finder 中显示") {
                                NSWorkspace.shared.activateFileViewerSelecting([localFile])
                            }
                            .buttonStyle(.borderless)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .font(MusicTypography.body)
                } else {
                    fileRow("位置", "Navidrome 服务器")
                }
            }
            .padding(.leading, 22)
        }
    }

    private func fileRow(_ label: String, _ value: String?, fallback: String = "—", top: CGFloat = 0) -> some View {
        GridRow {
            fileLabel(label)
                .padding(.top, top)
            Text(value ?? fallback)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, top)
        }
        .font(MusicTypography.body)
    }

    private func fileLabel(_ label: String) -> some View {
        Text(label).foregroundStyle(.secondary)
            .frame(width: 62, alignment: .trailing)
    }

    private func sortingPair(_ label: String, _ value: String?, sortedAs: String?) -> some View {
        Group {
            field(label, value)
            field("分类设为", sortedAs, bottom: 8)
        }
    }

    private func optionLabel(_ title: String) -> some View {
        Text(title).foregroundStyle(.secondary)
            .frame(width: 94, alignment: .trailing)
    }

    private func timeOption(_ title: String, enabled: Binding<Bool?>, text: Binding<String?>,
                            saved: Double?, defaultTime: Double) -> some View {
        let isEnabled = Binding(
            get: { enabled.wrappedValue ?? (saved != nil) },
            set: { enabled.wrappedValue = $0 }
        )
        return GridRow {
            optionLabel(title)
            HStack(spacing: 5) {
                Toggle(title, isOn: isEnabled)
                    .toggleStyle(.checkbox)
                    .labelsHidden()
                TextField(title, text: Binding(
                    get: { text.wrappedValue ?? timeText(saved ?? defaultTime) },
                    set: { text.wrappedValue = $0 }
                ))
                .labelsHidden()
                .reservesPlaybackKeys()
                .frame(width: 70)
                .disabled(!isEnabled.wrappedValue)
            }
        }
        .font(MusicTypography.body)
    }

    private func saveRating(_ rating: Int) {
        Task {
            do { try await library.setRating(rating, for: item, using: client) }
            catch { ratingIssue = error.localizedDescription }
        }
    }

    private func metadataLabel(_ label: String) -> some View {
        Text(label).foregroundStyle(.secondary)
            .frame(width: 90, alignment: .trailing)
    }

    private func numberPair(_ label: String, _ number: Int?, total: Int?) -> some View {
        GridRow {
            metadataLabel(label)
            HStack(spacing: 6) {
                numberCell(number)
                Text("/").foregroundStyle(.secondary)
                numberCell(total)
            }
        }
        .font(MusicTypography.body)
    }

    private func numberCell(_ number: Int?) -> some View {
        Text(number.map(String.init) ?? "—")
            .textSelection(.enabled)
            .padding(.horizontal, 5)
            .frame(minWidth: 30, minHeight: 21, alignment: .leading)
            .background(.background)
            .border(.quaternary)
    }

    private func field(_ label: String, _ value: String?, width: CGFloat? = nil,
                       bottom: CGFloat = 0, lineLimit: Int? = 1) -> some View {
        GridRow {
            metadataLabel(label).padding(.bottom, bottom)
            Text(value.flatMap { $0.isEmpty ? nil : $0 } ?? "—")
                .lineLimit(lineLimit)
                .textSelection(.enabled)
                .padding(.horizontal, 5)
                .frame(minWidth: width, maxWidth: width ?? .infinity, minHeight: 21, alignment: .leading)
                .background(.background)
                .border(.quaternary)
                .padding(.bottom, bottom)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(MusicTypography.body)
    }
}


struct SongRatingStars: View {
    let rating: Int
    let setRating: (Int) -> Void
    var compact = false
    var foreground: Color?
    @Environment(\.font) private var inheritedFont
    @GestureState private var preview: Int?
    private var starWidth: CGFloat { compact ? 12 : 15 }
    private var spacing: CGFloat { compact ? 1 : 2 }

    var body: some View {
        let displayedRating = preview ?? rating
        HStack(spacing: spacing) {
            ForEach(1...5, id: \.self) { value in
                Button { setRating(value) } label: {
                    Image(systemName: value <= displayedRating ? "star.fill" : "star")
                        .font(compact ? .system(size: 11) : inheritedFont)
                        .foregroundStyle(foreground ?? (value <= displayedRating ? Color.pulse : Color.secondary))
                        .frame(width: starWidth, height: 19)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("评为\(value)星")
            }
        }
        .contentShape(Rectangle())
        .highPriorityGesture(
            DragGesture(minimumDistance: 4)
                .updating($preview) { value, preview, _ in
                    preview = rating(at: value.location.x)
                }
                .onEnded { value in
                    let selected = rating(at: value.location.x)
                    if selected != rating { setRating(selected) }
                }
        )
        .accessibilityElement(children: .contain)
        .accessibilityLabel("评分")
        .accessibilityValue(rating == 0 ? "未评分" : "\(rating)星")
    }

    private func rating(at position: CGFloat) -> Int {
        guard position >= 0 else { return 0 }
        return min(5, Int(position / (starWidth + spacing)) + 1)
    }
}

private struct SongInfoTabs: NSViewRepresentable {
    @Binding var selection: SongInfoView.Tab
    private let tabs = SongInfoView.Tab.allCases

    func makeCoordinator() -> Coordinator { Coordinator(selection: $selection) }

    func makeNSView(context: Context) -> NSSegmentedControl {
        let control = NSSegmentedControl(labels: tabs.map(\.rawValue), trackingMode: .selectOne,
                                         target: context.coordinator, action: #selector(Coordinator.selectTab(_:)))
        control.segmentDistribution = .fillEqually
        control.segmentStyle = .rounded
        control.selectedSegmentBezelColor = NSColor(Color.pulse)
        control.setAccessibilityLabel("歌曲信息")
        return control
    }

    func updateNSView(_ control: NSSegmentedControl, context: Context) {
        context.coordinator.selection = $selection
        control.selectedSegment = tabs.firstIndex(of: selection) ?? 0
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSSegmentedControl, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? nsView.intrinsicContentSize.width,
               height: nsView.intrinsicContentSize.height)
    }

    @MainActor final class Coordinator: NSObject {
        var selection: Binding<SongInfoView.Tab>

        init(selection: Binding<SongInfoView.Tab>) { self.selection = selection }

        @objc func selectTab(_ sender: NSSegmentedControl) {
            let tabs = SongInfoView.Tab.allCases
            guard tabs.indices.contains(sender.selectedSegment) else { return }
            selection.wrappedValue = tabs[sender.selectedSegment]
        }
    }
}
