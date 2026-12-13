import AppKit
import AVFoundation
import CoreAudio
import Foundation
import Observation
import OSLog
import UserNotifications

struct TrackPlaybackRange: Codable {
    var start: Double?
    var end: Double?

    init(start: Double? = nil, end: Double? = nil) {
        self.start = start
        self.end = end
    }
}

@MainActor @Observable
final class Library {
    private(set) var client: Navidrome?
    private(set) var sessionOnlyConnection = false
    private(set) var restoredOffline = false {
        didSet { playback?.setDownloadedAutoplayOnly(downloadedMusicOnly) }
    }
    var downloadRevision = 0 {
        didSet { playback?.refreshDownloadedAutoplay() }
    }
    private var prefersDownloadedMusic = false {
        didSet { playback?.setDownloadedAutoplayOnly(downloadedMusicOnly) }
    }
    var downloadedMusicOnly: Bool { restoredOffline || prefersDownloadedMusic }
    @ObservationIgnored private weak var playback: Playback?
    @ObservationIgnored private var radioRequestSequence = 0
    private var radioDirectorySnapshot: (session: UUID, sequence: Int, stations: [RadioStation])?

    func radioDirectory(using connection: Navidrome) -> [RadioStation]? {
        guard radioDirectorySnapshot?.session == connection.sessionID else { return nil }
        return radioDirectorySnapshot?.stations
    }

    func loadRadioDirectory(using connection: Navidrome, refresh: Bool = false) async throws -> [RadioStation] {
        if !refresh, let cached = radioDirectory(using: connection) { return cached }
        radioRequestSequence += 1
        let sequence = radioRequestSequence
        let stations = try await connection.radioStations()
        try Task.checkCancellation()
        guard client?.sessionID == connection.sessionID else { throw CancellationError() }
        if let snapshot = radioDirectorySnapshot, snapshot.session == connection.sessionID,
           snapshot.sequence > sequence {
            return snapshot.stations
        }
        radioDirectorySnapshot = (connection.sessionID, sequence, stations)
        return stations
    }

    func connectPlayback(_ playback: Playback) {
        self.playback = playback
        playback.setDownloadedAutoplayOnly(downloadedMusicOnly)
    }

    func measuredDuration(for song: Song, using connection: Navidrome) -> Double? {
        guard let playback, !playback.isRadio, playback.client?.sessionID == connection.sessionID,
              playback.current?.id == song.id, playback.duration > 0,
              let duration = playback.player.currentItem?.duration.seconds,
              duration.isFinite, duration > 0 else { return nil }
        return duration
    }
    func saveVolumeAdjustment(_ adjustment: Double, for song: Song, using connection: Navidrome) {
        guard client?.sessionID == connection.sessionID else { return }
        let key = Playback.volumeAdjustmentKey(for: song, using: connection)
        if adjustment == 0 {
            UserDefaults.standard.removeObject(forKey: key)
        } else {
            UserDefaults.standard.set(adjustment, forKey: key)
        }
        playback?.applyVolume()
    }

    func saveSkipWhenShuffling(_ skip: Bool, for song: Song, using connection: Navidrome) {
        guard client?.sessionID == connection.sessionID else { return }
        let key = Playback.skipWhenShufflingKey(for: song, using: connection)
        if skip {
            UserDefaults.standard.set(true, forKey: key)
        } else {
            UserDefaults.standard.removeObject(forKey: key)
        }
        playback?.shuffleOptionsRevision += 1
    }

    func saveRememberPlaybackPosition(_ remember: Bool, for song: Song, using connection: Navidrome) {
        guard client?.sessionID == connection.sessionID else { return }
        let key = Playback.rememberPositionKey(for: song, using: connection)
        if remember {
            UserDefaults.standard.set(true, forKey: key)
            if playback?.current?.id == song.id, playback?.client?.sessionID == connection.sessionID {
                playback?.saveTrackPosition()
            }
        } else {
            UserDefaults.standard.removeObject(forKey: key)
            UserDefaults.standard.removeObject(forKey: Playback.trackPositionKey(for: song, using: connection))
        }
    }

    func savePlaybackRange(_ range: TrackPlaybackRange, for song: Song, using connection: Navidrome) {
        guard client?.sessionID == connection.sessionID else { return }
        let key = Playback.playbackRangeKey(for: song, using: connection)
        if range.start == nil, range.end == nil {
            UserDefaults.standard.removeObject(forKey: key)
        } else if let data = try? JSONEncoder().encode(range) {
            UserDefaults.standard.set(data, forKey: key)
        } else {
            return
        }
        playback?.refreshPlaybackRange(for: song, using: connection)
    }

    private(set) var customLyricsRevision = 0

    func saveCustomLyrics(_ text: String?, for song: Song, using connection: Navidrome) {
        guard client?.sessionID == connection.sessionID else { return }
        let key = connection.customLyricsKey(songID: song.id)
        if let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let normalized = text.replacingOccurrences(of: "\r\n", with: "\n")
                .replacingOccurrences(of: "\r", with: "\n")
            UserDefaults.standard.set(normalized, forKey: key)
        } else {
            UserDefaults.standard.removeObject(forKey: key)
        }
        customLyricsRevision += 1
    }

    private(set) var activeDownloadIDs = Set<String>()
    private(set) var currentDownload: Song?
    var downloadIssue: String?
    private var pendingDownloads: ArraySlice<Song> = []
    @ObservationIgnored private var pendingPlaylistArtwork = Set<String>()
    var downloadActivity: [Song] { (currentDownload.map { [$0] } ?? []) + pendingDownloads }
    @ObservationIgnored private var downloadTask: Task<Void, Never>?
    private(set) var favorites: [Song]?
    private(set) var favoritesBusy = false
    var canEditFavorites: Bool { !restoredOffline && !favoritesBusy }
    var favoriteIssue: String?
    var playlistRevision = 0
    private var songRatingOverrides: [String: Int] = [:]
    private(set) var songRatingsSaving: Set<String> = []
    private var artistFavoriteOverrides: [String: Bool] = [:]
    private(set) var artistFavoritesSaving: Set<String> = []
    private var albumFavoriteOverrides: [String: Bool] = [:]
    private(set) var albumFavoritesSaving: Set<String> = []
    private(set) var albums: [Album] = []
    private(set) var recentAlbums: [Album] = []
    private(set) var recentNextOffset: Int?
    private(set) var recentPageIssue: String?
    private var recentRetryAppends = false
    private(set) var recentPageLoading = false
    private var recentRequestID = UUID()
    private(set) var hasMore = false
    private(set) var busy = false
    var issue: String?
    private var offset = 0
    private var failedAlbumOffset: Int?
    private var restored = false

    var address: String {
        client?.server.absoluteString ?? UserDefaults.standard.string(forKey: "server") ?? Navidrome.defaultServer
    }

    var username: String {
        client?.username ?? UserDefaults.standard.string(forKey: "username") ?? ""
    }

    func restore() async {
        guard !restored, !busy else { return }
        restored = true
        await restoreSavedConnection()
    }

    func retrySavedConnection() async {
        guard client == nil else { return }
        await restoreSavedConnection()
        if let client { playback?.restoreQueue(using: client) }
    }

    private func restoreSavedConnection() async {
        guard !busy, !username.isEmpty else { return }
        busy = true
        issue = nil
        defer { busy = false }
        do {
            let password = try await Credentials.shared.readWithoutPrompt()
            try Task.checkCancellation()
            guard let password else {
                restoreDownloadedLibrary()
                if client == nil { issue = "找不到已保存的密码，请重新连接 Navidrome。" }
                return
            }
            let connection = try Navidrome(address: address, username: username, password: password)
            try await restoreConnection(connection)
        } catch {
            guard !Task.isCancelled else { return }
            issue = error.localizedDescription
            if client == nil { restoreDownloadedLibrary() }
        }
    }

    private func restoreDownloadedLibrary() {
        guard let connection = try? Navidrome(address: address, username: username, password: nil),
              OfflineAudio.hasDownloads(using: connection) else { return }
        restoredOffline = true
        client = connection
    }

    private func restoreConnection(_ connection: Navidrome) async throws {
        do {
            try await connection.ping()
            try Task.checkCancellation()
        } catch {
            guard !Task.isCancelled, OfflineAudio.hasDownloads(using: connection) else { throw error }
            restoredOffline = true
            client = connection
            return
        }
        client = connection
        try await loadPage(connection, offset: 0)
    }

    func connect(address: String, username: String, password: String, rememberPassword: Bool) async throws {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        let connection = try Navidrome(address: address, username: username, password: password)
        try await connection.ping()
        try Task.checkCancellation()
        if rememberPassword {
            try await Credentials.shared.save(password)
            UserDefaults.standard.set(connection.server.absoluteString, forKey: "server")
            UserDefaults.standard.set(username, forKey: "username")
        }
        sessionOnlyConnection = !rememberPassword
        resetDownloads()
        restoredOffline = false
        client = connection
        albums = []
        resetRecentAlbums()
        favorites = nil
        favoritesBusy = false
        favoriteIssue = nil
        songRatingOverrides = [:]
        songRatingsSaving = []
        artistFavoriteOverrides = [:]
        artistFavoritesSaving = []
        albumFavoriteOverrides = [:]
        albumFavoritesSaving = []
        hasMore = false
        issue = nil
        do {
            try await loadPage(connection, offset: 0)
        } catch {
            issue = error.localizedDescription
        }
    }

    func fetch(reset: Bool) async {
        await fetchAlbums(at: reset ? 0 : offset)
    }

    func fetchMoreAlbums(afterLoadedCount count: Int) async {
        guard !downloadedMusicOnly, hasMore, issue == nil, albums.count == count else { return }
        await fetchAlbums(at: offset)
    }

    func retryAlbums() async {
        await fetchAlbums(at: failedAlbumOffset ?? offset)
    }

    private func fetchAlbums(at offset: Int) async {
        guard let client, !busy else { return }
        busy = true
        issue = nil
        defer { busy = false }
        do {
            try await loadPage(client, offset: offset)
            restoredOffline = false
        } catch {
            if !Task.isCancelled { issue = error.localizedDescription }
        }
    }

    func selectMusicScope(downloadedOnly: Bool) {
        if downloadedOnly || !restoredOffline {
            prefersDownloadedMusic = downloadedOnly
        } else if !busy {
            Task {
                await fetch(reset: true)
                if !restoredOffline { prefersDownloadedMusic = false }
            }
        }
    }

    func disconnect() async throws {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        if !sessionOnlyConnection {
            try await Credentials.shared.clear()
            UserDefaults.standard.removeObject(forKey: "username")
        }
        resetDownloads()
        client = nil
        sessionOnlyConnection = false
        restoredOffline = false
        albums = []
        resetRecentAlbums()
        favorites = nil
        favoritesBusy = false
        favoriteIssue = nil
        songRatingOverrides = [:]
        songRatingsSaving = []
        artistFavoriteOverrides = [:]
        artistFavoritesSaving = []
        albumFavoriteOverrides = [:]
        albumFavoritesSaving = []
        hasMore = false
        issue = nil
    }

    func canDownload(_ song: Song, using connection: Navidrome) -> Bool {
        _ = downloadRevision
        return !restoredOffline && client?.sessionID == connection.sessionID
            && !activeDownloadIDs.contains(song.id) && OfflineAudio.file(for: song, using: connection) == nil
    }

    func startDownloads(_ songs: [Song], playlistArtworkID: String? = nil, using connection: Navidrome) {
        guard client?.sessionID == connection.sessionID, downloadTask?.isCancelled != true else { return }
        for song in songs where activeDownloadIDs.insert(song.id).inserted {
            pendingDownloads.append(song)
        }
        if !songs.isEmpty, let playlistArtworkID { pendingPlaylistArtwork.insert(playlistArtworkID) }
        guard downloadTask == nil, !pendingDownloads.isEmpty else { return }
        downloadIssue = nil
        downloadTask = Task { [weak self] in
            await self?.runDownloads(using: connection)
        }
    }

    func scopedSongs(_ songs: [Song], using connection: Navidrome) -> [Song] {
        guard downloadedMusicOnly else { return songs }
        return scopedSongIndices(songs, using: connection).map { songs[$0] }
    }

    func scopedSongIndices(_ songs: [Song], using connection: Navidrome) -> [Int] {
        guard downloadedMusicOnly else { return Array(songs.indices) }
        _ = downloadRevision
        return songs.indices.filter { OfflineAudio.file(for: songs[$0], using: connection) != nil }
    }

    func stopDownloads() {
        downloadTask?.cancel()
    }

    private func resetDownloads() {
        stopDownloads()
        downloadTask = nil
        pendingDownloads = []
        pendingPlaylistArtwork.removeAll()
        currentDownload = nil
        activeDownloadIDs = []
        downloadIssue = nil
    }

    private func runDownloads(using connection: Navidrome) async {
        var failure: String?
        var pendingAlbumMetadata = Set<String>()
        var attemptedAlbumMetadata = Set<String>()
        defer {
            if client?.sessionID == connection.sessionID {
                let cancelled = Task.isCancelled
                resetDownloads()
                if !cancelled { downloadIssue = failure }
            }
        }
        while !Task.isCancelled, client?.sessionID == connection.sessionID {
            guard let song = pendingDownloads.popFirst() else {
                if let artworkID = pendingPlaylistArtwork.popFirst() {
                    await OfflineAudio.cacheArtwork(id: artworkID, using: connection)
                } else if let albumID = pendingAlbumMetadata.popFirst() {
                    attemptedAlbumMetadata.insert(albumID)
                    if let album = try? await connection.album(id: albumID, timeout: 5) {
                        OfflineAudio.saveAlbumSnapshot(album, using: connection)
                    }
                } else {
                    break
                }
                if !Task.isCancelled, client?.sessionID == connection.sessionID { downloadRevision += 1 }
                continue
            }
            currentDownload = song
            do {
                try await OfflineAudio.download(song, using: connection)
                if let albumID = song.albumId, !attemptedAlbumMetadata.contains(albumID),
                   OfflineAudio.albumSnapshot(id: albumID, using: connection) == nil {
                    pendingAlbumMetadata.insert(albumID)
                }
                async let lyrics = try? connection.lyrics(songID: song.id, timeout: 5)
                if let cover = song.coverArt {
                    await OfflineAudio.cacheArtwork(id: cover, using: connection)
                }
                _ = await lyrics
                if client?.sessionID == connection.sessionID { downloadRevision += 1 }
            } catch {
                if !Task.isCancelled, failure == nil { failure = error.localizedDescription }
            }
            if client?.sessionID == connection.sessionID {
                activeDownloadIDs.remove(song.id)
                currentDownload = nil
            }
        }
    }

    func loadFavorites(using connection: Navidrome) async {
        guard client?.sessionID == connection.sessionID, !favoritesBusy else { return }
        if restoredOffline {
            favorites = OfflineAudio.favoritesSnapshot(using: connection)
            favoriteIssue = nil
            return
        }
        favoritesBusy = true
        defer { if client?.sessionID == connection.sessionID { favoritesBusy = false } }
        do {
            let songs = try await connection.favoriteSongs()
            guard !Task.isCancelled, client?.sessionID == connection.sessionID else { return }
            favorites = songs
            OfflineAudio.saveFavoritesSnapshot(songs, using: connection)
            favoriteIssue = nil
        } catch {
            if !Task.isCancelled, client?.sessionID == connection.sessionID {
                favoriteIssue = error.localizedDescription
            }
        }
    }

    func isSongFavorite(_ song: Song) -> Bool {
        favorites?.contains { $0.id == song.id } ?? (song.starred?.isEmpty == false)
    }

    func toggleFavorite(_ song: Song, using connection: Navidrome) async throws {
        guard client?.sessionID == connection.sessionID, canEditFavorites else { return }
        let shouldFavorite = !isSongFavorite(song)
        favoritesBusy = true
        defer { if client?.sessionID == connection.sessionID { favoritesBusy = false } }
        let previous: [Song]
        if let favorites, favoriteIssue == nil {
            previous = favorites
        } else {
            previous = try await connection.favoriteSongs()
        }
        guard client?.sessionID == connection.sessionID, !restoredOffline else { return }
        if previous.contains(where: { $0.id == song.id }) == shouldFavorite {
            favorites = previous
            OfflineAudio.saveFavoritesSnapshot(previous, using: connection)
            favoriteIssue = nil
            return
        }
        let updated = shouldFavorite ? [song] + previous : previous.filter { $0.id != song.id }
        favorites = updated
        do {
            try await connection.setFavorite(song.id, favorite: shouldFavorite)
        } catch {
            if client?.sessionID == connection.sessionID {
                favorites = previous
                favoriteIssue = error.localizedDescription
            }
            throw error
        }
        guard client?.sessionID == connection.sessionID else { return }
        OfflineAudio.saveFavoritesSnapshot(updated, using: connection)
        favoriteIssue = nil
    }

    func rating(for song: Song) -> Int {
        min(5, max(0, songRatingOverrides[song.id] ?? song.userRating ?? 0))
    }

    func setRating(_ rating: Int, for song: Song, using connection: Navidrome) async throws {
        guard (0...5).contains(rating), client?.sessionID == connection.sessionID,
              songRatingsSaving.insert(song.id).inserted else { return }
        defer {
            if client?.sessionID == connection.sessionID { songRatingsSaving.remove(song.id) }
        }
        try await connection.setSongRating(id: song.id, rating: rating)
        if client?.sessionID == connection.sessionID { songRatingOverrides[song.id] = rating }
    }

    func isArtistFavorite(_ artist: Artist) -> Bool {
        artistFavoriteOverrides[artist.id] ?? (artist.starred?.isEmpty == false)
    }

    func toggleArtistFavorite(_ artist: Artist, using connection: Navidrome) async throws {
        guard !restoredOffline, client?.sessionID == connection.sessionID,
              artistFavoritesSaving.insert(artist.id).inserted else { return }
        defer {
            if client?.sessionID == connection.sessionID { artistFavoritesSaving.remove(artist.id) }
        }
        let previous = artistFavoriteOverrides[artist.id]
        let favorite = !isArtistFavorite(artist)
        artistFavoriteOverrides[artist.id] = favorite
        do {
            try await connection.setArtistFavorite(artist.id, favorite: favorite)
        } catch {
            if client?.sessionID == connection.sessionID { artistFavoriteOverrides[artist.id] = previous }
            throw error
        }
    }

    func isAlbumFavorite(_ album: Album) -> Bool {
        albumFavoriteOverrides[album.id] ?? (album.starred != nil)
    }

    func toggleAlbumFavorite(_ album: Album, using connection: Navidrome) async throws {
        guard client?.sessionID == connection.sessionID,
              albumFavoritesSaving.insert(album.id).inserted else { return }
        defer {
            if client?.sessionID == connection.sessionID { albumFavoritesSaving.remove(album.id) }
        }
        let favorite = !isAlbumFavorite(album)
        try await connection.setAlbumFavorite(album.id, favorite: favorite)
        if client?.sessionID == connection.sessionID { albumFavoriteOverrides[album.id] = favorite }
    }

    private func resetRecentAlbums() {
        recentRequestID = UUID()
        recentAlbums = []
        recentNextOffset = nil
        recentPageIssue = nil
        recentRetryAppends = false
        recentPageLoading = false
    }

    func retryRecent(using connection: Navidrome) async {
        guard recentPageIssue != nil, !recentPageLoading else { return }
        await fetchRecent(using: connection, append: recentRetryAppends)
    }

    func fetchRecent(using connection: Navidrome, append: Bool = false) async {
        guard !downloadedMusicOnly, client?.sessionID == connection.sessionID else { return }
        let offset: Int
        if append {
            guard !recentPageLoading, let next = recentNextOffset else { return }
            offset = next
        } else {
            offset = 0
        }
        let requestID = UUID()
        recentRequestID = requestID
        recentPageLoading = true
        recentPageIssue = nil
        defer {
            if recentRequestID == requestID { recentPageLoading = false }
        }
        let count = 12
        let refreshTarget = max(count, recentAlbums.count)
        let refreshPageCount = (refreshTarget + count - 1) / count
        let pageLimit = append ? 3 : refreshPageCount + 3
        var nextOffset = offset
        var seen = Set(append ? recentAlbums.map(\.id) : [])
        var refreshedAlbums: [Album] = []
        do {
            for _ in 0..<pageLimit {
                let page = try await connection.recentAlbums(offset: nextOffset, count: count)
                try Task.checkCancellation()
                guard recentRequestID == requestID, !downloadedMusicOnly,
                      client?.sessionID == connection.sessionID else { return }
                let additions = page.filter { seen.insert($0.id).inserted }
                nextOffset += page.count
                let hasMore = page.count == count
                if append && hasMore && additions.isEmpty { continue }
                if append {
                    recentAlbums.append(contentsOf: additions)
                } else {
                    refreshedAlbums.append(contentsOf: additions)
                    if hasMore && refreshedAlbums.count < refreshTarget { continue }
                    recentAlbums = refreshedAlbums
                }
                recentNextOffset = hasMore ? nextOffset : nil
                return
            }
            if append { recentNextOffset = nextOffset }
            recentRetryAppends = append
            recentPageIssue = append
                ? "连续几页没有新的播放记录。可重试以继续加载。"
                : "暂时无法完整刷新最近播放。可重试。"
        } catch {
            guard !Task.isCancelled, recentRequestID == requestID, !downloadedMusicOnly,
                  client?.sessionID == connection.sessionID else { return }
            if append { recentNextOffset = nextOffset }
            recentRetryAppends = append
            recentPageIssue = error.localizedDescription
        }
    }

    private func loadPage(_ client: Navidrome, offset: Int) async throws {
        var nextOffset = offset
        var seen = offset == 0 ? Set<String>() : Set(albums.map(\.id))
        for _ in 0..<3 {
            let page: [Album]
            do {
                page = try await client.albums(offset: nextOffset)
            } catch {
                if !Task.isCancelled, self.client?.sessionID == client.sessionID { failedAlbumOffset = nextOffset }
                throw error
            }
            try Task.checkCancellation()
            guard self.client?.sessionID == client.sessionID else { return }
            failedAlbumOffset = nil
            if nextOffset == 0 { albums = [] }
            let additions = page.filter { seen.insert($0.id).inserted }
            albums += additions
            nextOffset += page.count
            self.offset = nextOffset
            hasMore = page.count == 40
            if !additions.isEmpty || !hasMore { return }
        }
        failedAlbumOffset = nextOffset
        throw PulseError(message: "连续几页没有新专辑。可重试以继续加载。")
    }
}

struct QueueEntry: Identifiable, Codable {
    struct AlbumTrack: Codable, Equatable, Sendable {
        let albumID: String
        let index: Int
        var occurrence: Int? = nil
        var occurrenceCount: Int? = nil

        static func origins(albumID: String, songs: [Song]) -> [Self] {
            let counts = Dictionary(songs.map { ($0.id, 1) }, uniquingKeysWith: +)
            var seen: [String: Int] = [:]
            return songs.enumerated().map { index, song in
                let occurrence = seen[song.id, default: 0]
                seen[song.id] = occurrence + 1
                return Self(albumID: albumID, index: index, occurrence: occurrence, occurrenceCount: counts[song.id])
            }
        }

        func position(of songID: String, in songs: [Song]) -> Int? {
            if let occurrence, let occurrenceCount {
                let matches = songs.indices.filter { songs[$0].id == songID }
                guard matches.count == occurrenceCount, matches.indices.contains(occurrence) else { return nil }
                return matches[occurrence]
            }
            return songs.indices.contains(index) && songs[index].id == songID ? index : nil
        }
    }

    struct PlaylistTrack: Codable, Equatable, Sendable {
        let playlistID: String
        let occurrence: Int
        let occurrenceCount: Int

        static func origins(in playlist: MusicPlaylist) -> [Self] {
            let songs = playlist.entry ?? []
            let counts = Dictionary(songs.map { ($0.id, 1) }, uniquingKeysWith: +)
            var occurrences: [String: Int] = [:]
            return songs.map { song in
                let occurrence = occurrences[song.id, default: 0]
                occurrences[song.id] = occurrence + 1
                return Self(playlistID: playlist.id, occurrence: occurrence, occurrenceCount: counts[song.id, default: 1])
            }
        }
    }

    let id: UUID
    let song: Song
    let albumTrack: AlbumTrack?
    let playlistTrack: PlaylistTrack?
    var playsNext: Bool

    init(song: Song, playsNext: Bool = false, albumTrack: AlbumTrack? = nil, playlistTrack: PlaylistTrack? = nil) {
        id = UUID()
        self.song = song
        self.albumTrack = albumTrack
        self.playlistTrack = playlistTrack
        self.playsNext = playsNext
    }
}

enum PlaybackShuffleMode: String, CaseIterable, Identifiable, Codable {
    case songs, albums, groupings

    var id: Self { self }
    var title: String {
        switch self {
        case .songs: "歌曲"
        case .albums: "专辑"
        case .groupings: "归类"
        }
    }
}

enum PlaybackRepeatMode: String, CaseIterable, Identifiable, Codable {
    case off, all, one

    var id: Self { self }

    var menuTitle: String {
        switch self {
        case .off: "关闭"
        case .all: "全部"
        case .one: "单曲"
        }
    }

    var controlTitle: String {
        switch self {
        case .off: "不重复播放"
        case .all: "重复播放队列"
        case .one: "重复播放单曲"
        }
    }
}

private final class RadioTitleOutput: NSObject, AVPlayerItemMetadataOutputPushDelegate {
    @MainActor private var task: Task<Void, Never>?
    private let publish: @MainActor (String?) -> Void

    init(publish: @escaping @MainActor (String?) -> Void) {
        self.publish = publish
    }

    func metadataOutput(_ output: AVPlayerItemMetadataOutput,
                        didOutputTimedMetadataGroups groups: sending [AVTimedMetadataGroup],
                        from track: AVPlayerItemTrack?) {
        let items = groups.flatMap(\.items)
        guard let title = items.last(where: {
            $0.commonKey == .commonKeyTitle || $0.identifier == .icyMetadataStreamTitle
        }) else { return }
        MainActor.assumeIsolated {
            task?.cancel()
            task = Task { [weak self] in
                guard let value = try? await title.load(.stringValue), !Task.isCancelled else { return }
                let cleaned = value.trimmingCharacters(in: .whitespacesAndNewlines)
                self?.publish(cleaned.isEmpty ? nil : String(cleaned.prefix(300)))
            }
        }
    }

    @MainActor func cancel() { task?.cancel() }
}

@MainActor @Observable
final class Playback {
    private struct QueueSnapshot: Codable {
        let server: URL
        let username: String
        let entries: [QueueEntry]
        let index: Int
        let history: [Song]
        let unshuffledOrder: [UUID]
        let shuffled: Bool
        let shuffleMode: PlaybackShuffleMode
        let repeatMode: PlaybackRepeatMode
        let position: Double?
        let songStationSeed: Song?
        let recordedCurrent: Bool?
    }

    private static let queueDefaultsKey = "savedPlaybackQueue"
    private static let listeningHistoryKey = "recordsListeningHistory"
    @ObservationIgnored private let queueDefaults: UserDefaults
    @ObservationIgnored private var terminationObserver: NSObjectProtocol?
    @ObservationIgnored private var usesTemporaryQueue = false
    @ObservationIgnored private var temporaryQueue: QueueSnapshot?

    private(set) var queueEntries: [QueueEntry] = []
    var queue: [Song] { queueEntries.map(\.song) }
    var upcoming: ArraySlice<QueueEntry> { queueEntries.dropFirst(index + 1) }
    private(set) var historyRevision = 0
    private(set) var history: [Song] = [] {
        didSet { historyRevision += 1 }
    }
    var previousPlays: ArraySlice<Song> {
        if recordedCurrent, !isRadio, history.first?.id == current?.id {
            return history.dropFirst()
        }
        return history[...]
    }
    private(set) var index = 0
    private(set) var elapsed = 0.0
    private(set) var duration = 0.0
    var canSeek: Bool { duration > 0 && itemAvailable && (!isRadio || isDirectStream) }
    private(set) var itemID = UUID() {
        didSet {
            radioProgramTitle = nil
            pendingSeek = nil
            seekWhenReady = false
            seeksPrecisely = false
        }
    }
    private var itemAvailable = false
    private(set) var playing = false
    private(set) var waiting = false
    private(set) var shuffled = false
    private(set) var shuffleMode: PlaybackShuffleMode = .songs
    private(set) var repeatMode: PlaybackRepeatMode = .off
    var canSetPlaybackOrder: Bool { current != nil && !isRadio }
    private var autoplayPreference = UserDefaults.standard.bool(forKey: "autoplayEnabled")
    private(set) var songStationSeed: Song?
    var autoplayEnabled: Bool { autoplayPreference || songStationSeed != nil }
    private(set) var autoplaySongs: [Song] = []
    private(set) var autoplayLoading = false
    private(set) var autoplayIssue: String?
    private var awaitingAutoplay = false
    private var downloadedAutoplayOnly = false
    private(set) var issue: String?
    @ObservationIgnored private var lastAudibleVolume = 0.8
    var volume: Double = 0.8 {
        didSet {
            if volume > 0 { lastAudibleVolume = volume }
            applyVolume()
        }
    }

    static func volumeAdjustmentKey(for song: Song, using connection: Navidrome) -> String {
        "trackVolume." + trackPreferenceScope(for: song, using: connection)
    }

    static func skipWhenShufflingKey(for song: Song, using connection: Navidrome) -> String {
        "trackSkipShuffle." + trackPreferenceScope(for: song, using: connection)
    }

    static func rememberPositionKey(for song: Song, using connection: Navidrome) -> String {
        "trackRememberPosition." + trackPreferenceScope(for: song, using: connection)
    }

    static func trackPositionKey(for song: Song, using connection: Navidrome) -> String {
        "trackPosition." + trackPreferenceScope(for: song, using: connection)
    }

    private var reachedTrackEnd = false

    func saveTrackPosition() {
        guard !isRadio, itemAvailable, !reachedTrackEnd, !ended, elapsed.isFinite,
              let current, let client,
              UserDefaults.standard.bool(forKey: Self.rememberPositionKey(for: current, using: client)) else { return }
        UserDefaults.standard.set(elapsed, forKey: Self.trackPositionKey(for: current, using: client))
    }

    private func rememberedPosition(for song: Song) -> Double {
        guard !isRadio, let client,
              UserDefaults.standard.bool(forKey: Self.rememberPositionKey(for: song, using: client)) else { return 0 }
        let position = UserDefaults.standard.double(forKey: Self.trackPositionKey(for: song, using: client))
        return position.isFinite && position > 0 && (song.duration.map { position < Double($0) } ?? true) ? position : 0
    }

    static func playbackRangeKey(for song: Song, using connection: Navidrome) -> String {
        "trackPlaybackRange." + trackPreferenceScope(for: song, using: connection)
    }

    static func playbackRange(for song: Song, using connection: Navidrome) -> TrackPlaybackRange {
        let key = playbackRangeKey(for: song, using: connection)
        guard let data = UserDefaults.standard.data(forKey: key),
              let range = try? JSONDecoder().decode(TrackPlaybackRange.self, from: data) else {
            return TrackPlaybackRange()
        }
        return range
    }

    private var activePlaybackRange = TrackPlaybackRange()

    func refreshPlaybackRange(for song: Song, using connection: Navidrome) {
        guard !isRadio, !ended, current?.id == song.id, client?.sessionID == connection.sessionID,
              itemAvailable, let item = player.currentItem else { return }
        let range = Self.playbackRange(for: song, using: connection)
        endCrossfade()
        activePlaybackRange = range
        item.forwardPlaybackEndTime = range.end.map { CMTime(seconds: $0, preferredTimescale: 1000) } ?? .invalid
        let position = clampedSeekPosition(elapsed)
        if canSeek, position != elapsed { seek(position, precisely: true) }
    }

    private static func trackPreferenceScope(for song: Song, using connection: Navidrome) -> String {
        let account = Data(connection.username.utf8).base64EncodedString()
        let server = Data(connection.server.absoluteString.utf8).base64EncodedString()
        return "\(server).\(account).\(song.id)"
    }

    func applyVolume() {
        let progress = activeTransition?.progress ?? 1
        player.volume = effectiveVolume(for: current) * Float(progress)
        if let transition = activeTransition {
            transition.outgoing.volume = effectiveVolume(for: transition.song) * Float(1 - progress)
        }
    }

    private func effectiveVolume(for song: Song?) -> Float {
        let adjustment = if let song, let client, !isRadio {
            UserDefaults.standard.double(forKey: Self.volumeAdjustmentKey(for: song, using: client))
        } else {
            0.0
        }
        let gain = balancesTrackVolume && !isRadio ? song?.replayGain?.multiplier ?? 1 : 1
        return Float(min(1, max(0, volume * (1 + adjustment / 100) * gain)))
    }

    var volumeSymbol: String {
        switch volume {
        case 0: "speaker.slash.fill"
        case ..<0.25: "speaker.wave.1.fill"
        case ..<0.75: "speaker.wave.2.fill"
        default: "speaker.wave.3.fill"
        }
    }

    func finishVolumeDrag(from startingVolume: Double) {
        if volume == 0, startingVolume > 0 {
            lastAudibleVolume = startingVolume
        }
    }

    func toggleMute() {
        volume = volume > 0 ? 0 : lastAudibleVolume
    }

    var isRadio: Bool { station != nil }

    func currentLibrarySongID(using connection: Navidrome) -> String? {
        currentLibraryQueueEntry(using: connection)?.song.id
    }

    func playingAlbumPosition(albumID: String, songs: [Song], using connection: Navidrome) -> Int? {
        guard let entry = currentLibraryQueueEntry(using: connection) else { return nil }
        if let origin = entry.albumTrack {
            guard origin.albumID == albumID else { return nil }
            return origin.position(of: entry.song.id, in: songs)
        }
        return songs.firstIndex { $0.id == entry.song.id }
    }

    func currentLibraryQueueEntry(using connection: Navidrome) -> QueueEntry? {
        guard client?.sessionID == connection.sessionID, !isRadio, !isDirectStream else { return nil }
        return queueEntries.indices.contains(index) ? queueEntries[index] : nil
    }

    private(set) var station: RadioStation?
    private(set) var radioProgramTitle: String?
    var displayTitle: String? { radioProgramTitle ?? current?.title }
    var displayArtist: String? { radioProgramTitle == nil ? current?.artist : station?.name }
    private(set) var isDirectStream = false

    var shuffleOptionsRevision = 0

    var canAdvance: Bool {
        !isRadio && (nextQueueIndex != nil
                     || (autoplayEnabled && (!autoplaySongs.isEmpty || autoplayLoading)))
    }

    private var nextQueueIndex: Int? {
        upcoming.indices.first(where: isEligibleForQueueAdvance)
            ?? (repeatMode == .all ? queueEntries.indices.prefix(index + 1).first(where: isEligibleForQueueAdvance) : nil)
    }

    private func isEligibleForQueueAdvance(_ position: Int) -> Bool {
        _ = shuffleOptionsRevision
        let entry = queueEntries[position]
        guard shuffled, !entry.playsNext, let client else { return true }
        return !Self.skipsShuffle(entry.song, using: client)
    }

    private static func skipsShuffle(_ song: Song, using client: Navidrome) -> Bool {
        UserDefaults.standard.bool(forKey: skipWhenShufflingKey(for: song, using: client))
    }

    func playShuffled(_ songs: [Song], using client: Navidrome,
                      albumTracks: [QueueEntry.AlbumTrack?]? = nil, playlistTracks: [QueueEntry.PlaylistTrack?]? = nil) {
        let eligible = songs.indices.filter { !Self.skipsShuffle(songs[$0], using: client) }
        guard let first = firstShuffledIndex(in: songs, eligible: eligible) else { return }
        shuffled = true
        replaceQueue(with: songs, at: first, using: client, stationSeed: nil,
                     moveSelectedToFront: true, albumTracks: albumTracks, playlistTracks: playlistTracks)
    }

    private func firstShuffledIndex(in songs: [Song], eligible: [Int]) -> Int? {
        guard shuffleMode != .songs else { return eligible.randomElement() }
        let key = shuffleMode == .albums ? albumShuffleKey : groupingShuffleKey
        let groups = Dictionary(grouping: eligible) { key(songs[$0]) }
        guard let group = groups.values.randomElement() else { return nil }
        if shuffleMode == .albums, group.allSatisfy({ (songs[$0].track ?? 0) > 0 }) {
            return group.min { albumTrackPosition(songs[$0]) < albumTrackPosition(songs[$1]) }
        }
        return group.first
    }

    var current: Song? { queueEntries.indices.contains(index) ? queueEntries[index].song : nil }

    private(set) var player = AVPlayer()
    private enum TransitionTarget: Equatable {
        case queued(UUID)
        case recommendation(String)
    }

    private struct PreparedTransition {
        let target: TransitionTarget
        let player: AVPlayer
        let item: AVPlayerItem
        let downloaded: Bool
        let transcoded: Bool
        var isPrerolling = false
        var didPreroll = false
    }

    private struct ActiveTransition {
        let outgoing: AVPlayer
        let song: Song
        let client: Navidrome
        let endTime: Double
        let seconds: Double
        let countsCompletedPlay: Bool
        var progress = 0.0
    }

    @ObservationIgnored private var preparedTransition: PreparedTransition?
    @ObservationIgnored private var activeTransition: ActiveTransition?
    @ObservationIgnored private var transitionTask: Task<Void, Never>?

    var crossfadeEnabled: Bool {
        didSet {
            queueDefaults.set(crossfadeEnabled, forKey: "crossfadeEnabled")
            if !crossfadeEnabled { endCrossfade() }
        }
    }

    var crossfadeSeconds: Double {
        didSet { queueDefaults.set(crossfadeSeconds, forKey: "crossfadeSeconds") }
    }

    @ObservationIgnored private var autoplayTask: Task<Void, Never>?
    @ObservationIgnored private var dismissedAutoplayIDs: Set<String> = []
    @ObservationIgnored private var unshuffledOrder: [UUID] = []
    @ObservationIgnored private(set) var client: Navidrome?
    @ObservationIgnored private var timeObserver: Any?
    @ObservationIgnored private var endObserver: NSObjectProtocol?
    @ObservationIgnored private var failureObserver: NSObjectProtocol?
    @ObservationIgnored private var itemObserver: NSKeyValueObservation?
    @ObservationIgnored private var radioTitleOutput: RadioTitleOutput?
    @ObservationIgnored private var controlObserver: NSKeyValueObservation?
    @ObservationIgnored private var pendingSeek: UUID?
    @ObservationIgnored private var seekWhenReady = false
    @ObservationIgnored private var wantsPlayback = false
    @ObservationIgnored private var ended = false
    @ObservationIgnored private var recordedCurrent = false
    @ObservationIgnored private var completedCurrent = false
    private var statisticsSession: UUID?
    private var playedSongs: [String: Song] = [:]
    private(set) var downloadHistoryRevision = 0
    private(set) var serverHistoryRevision = 0
    private(set) var trackChangeNotifications: Bool
    @ObservationIgnored private var lastNotifiedEntry: UUID?

    func setTrackChangeNotifications(_ enabled: Bool) async throws {
        if enabled {
            let granted = try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert])
            guard granted else {
                throw PulseError(message: "请在 macOS 的「系统设置 → 通知」中允许 Pulse 显示通知。")
            }
            lastNotifiedEntry = queueEntries.indices.contains(index) ? queueEntries[index].id : nil
        }
        trackChangeNotifications = enabled
        queueDefaults.set(enabled, forKey: "trackChangeNotifications")
    }

    private func notifyTrackChangeIfNeeded() {
        guard trackChangeNotifications, systemControls != nil, playing, !isRadio,
              queueEntries.indices.contains(index) else { return }
        let entry = queueEntries[index]
        guard lastNotifiedEntry != entry.id else { return }
        lastNotifiedEntry = entry.id
        let song = entry.song
        Task { [weak self] in
            guard let self, self.trackChangeNotifications, self.lastNotifiedEntry == entry.id else { return }
            let content = UNMutableNotificationContent()
            content.title = song.title
            content.body = [song.artist, song.album].compactMap { $0 }
                .filter { !$0.isEmpty }.joined(separator: " — ")
            let request = UNNotificationRequest(identifier: "pulse-track-change", content: content, trigger: nil)
            try? await UNUserNotificationCenter.current().add(request)
        }
    }

    var balancesTrackVolume: Bool {
        didSet {
            queueDefaults.set(balancesTrackVolume, forKey: "balancesTrackVolume")
            applyVolume()
        }
    }

    var streamingQuality: MusicStreamingQuality {
        didSet {
            queueDefaults.set(streamingQuality.rawValue, forKey: "streamingQuality")
            if oldValue != streamingQuality, preparedTransition?.downloaded == false {
                discardPreparedTransition()
            }
        }
    }

    var recordsListeningHistory: Bool {
        didSet {
            guard oldValue != recordsListeningHistory else { return }
            queueDefaults.set(recordsListeningHistory, forKey: Self.listeningHistoryKey)
            if recordsListeningHistory { updateStatus() }
        }
    }

    func refreshedPlayStatistics(for song: Song, using client: Navidrome) -> Song {
        guard statisticsSession == client.sessionID, let refreshed = playedSongs[song.id] else { return song }
        var song = song
        if let count = refreshed.playCount, count > (song.playCount ?? -1) { song.playCount = count }
        if let date = refreshed.lastPlayedAt, date > (song.lastPlayedAt ?? .distantPast) { song.played = refreshed.played }
        return song
    }

    @ObservationIgnored private var systemControls: SystemPlaybackControls?

    init(queueDefaults: UserDefaults = .standard, integratesSystemControls: Bool = false) {
        self.queueDefaults = queueDefaults
        streamingQuality = MusicStreamingQuality(rawValue: queueDefaults.integer(forKey: "streamingQuality")) ?? .original
        balancesTrackVolume = queueDefaults.bool(forKey: "balancesTrackVolume")
        trackChangeNotifications = queueDefaults.bool(forKey: "trackChangeNotifications")
        crossfadeEnabled = queueDefaults.bool(forKey: "crossfadeEnabled")
        let storedCrossfade = queueDefaults.double(forKey: "crossfadeSeconds")
        crossfadeSeconds = (1...12).contains(storedCrossfade) ? storedCrossfade : 6
        recordsListeningHistory = queueDefaults.object(forKey: Self.listeningHistoryKey) as? Bool ?? true
        terminationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.saveTrackPosition()
                self?.saveQueue()
            }
        }
        player.volume = Float(volume)
        observePlayer()
        if integratesSystemControls { systemControls = SystemPlaybackControls(playback: self) }
    }

    private func observePlayer() {
        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.25, preferredTimescale: 600), queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let position = self.player.currentTime().seconds
                let length = self.player.currentItem?.duration.seconds ?? .nan
                guard !self.isRadio || self.isDirectStream else { return }
                if length.isFinite, length > 0 { self.duration = length }
                if self.pendingSeek == nil, !self.seekWhenReady, (!self.isDirectStream || self.duration > 0), position.isFinite {
                    self.elapsed = max(0, position)
                    self.prepareOrStartCrossfade()
                }
            }
        }
        controlObserver = player.observe(\.timeControlStatus) { [weak self] _, _ in
            Task { @MainActor in self?.updateStatus() }
        }
    }

    private func prepareOrStartCrossfade() {
        guard crossfadeEnabled, !isRadio, wantsPlayback else { return }
        if activeTransition != nil {
            if Self.defaultAudioOutputUsesAirPlay() { endCrossfade() }
            return
        }
        guard player.timeControlStatus == .playing else { return }
        guard repeatMode != .one, let client, let current else {
            discardPreparedTransition()
            return
        }
        let destination = nextQueueIndex
        let song: Song
        let target: TransitionTarget
        if let destination, destination != index {
            let entry = queueEntries[destination]
            song = entry.song
            target = .queued(entry.id)
        } else if destination == nil, autoplayEnabled, let recommendation = autoplaySongs.first {
            song = recommendation
            target = .recommendation(recommendation.id)
        } else {
            discardPreparedTransition()
            return
        }
        let range = Self.playbackRange(for: song, using: client)
        guard albumShuffleKey(for: current) != albumShuffleKey(for: song),
              rememberedPosition(for: song) == 0, range.start == nil, range.end == nil else {
            discardPreparedTransition()
            return
        }

        let endTime = min(duration, activePlaybackRange.end ?? duration)
        let remaining = endTime - elapsed
        guard remaining > 0.35, remaining <= crossfadeSeconds + 8 else { return }
        guard !player.isExternalPlaybackActive, !Self.defaultAudioOutputUsesAirPlay() else {
            endCrossfade()
            return
        }
        if preparedTransition?.target != target {
            discardPreparedTransition()
            let local = OfflineAudio.file(for: song, using: client)
            let transcoded = streamingQuality != .original
            guard let url = local ?? client.stream(song, transcoded: transcoded, maxBitRate: streamingQuality.maxBitRate) else { return }
            let item = AVPlayerItem(url: url)
            let incoming = AVPlayer(playerItem: item)
            incoming.volume = 0
            preparedTransition = PreparedTransition(target: target, player: incoming, item: item,
                                                    downloaded: local != nil, transcoded: transcoded)
        }
        guard let prepared = preparedTransition, prepared.item.status == .readyToPlay,
              prepared.player.status == .readyToPlay else { return }
        if !prepared.downloaded, !prepared.isPrerolling, !prepared.didPreroll {
            preparedTransition?.isPrerolling = true
            prepared.player.preroll(atRate: 1) { [weak self, weak incoming = prepared.player] succeeded in
                Task { @MainActor in
                    guard let self, let incoming, self.preparedTransition?.player === incoming else { return }
                    self.preparedTransition?.isPrerolling = false
                    self.preparedTransition?.didPreroll = succeeded
                }
            }
        }
        let mediaDuration = prepared.item.duration.seconds
        let incomingDuration = mediaDuration.isFinite && mediaDuration > 0 ? mediaDuration : Double(song.duration ?? 0)
        let length = min(crossfadeSeconds, incomingDuration / 2)
        guard length >= 1, remaining <= length, prepared.downloaded || prepared.didPreroll else { return }

        let outgoing = player
        if let timeObserver { outgoing.removeTimeObserver(timeObserver) }
        controlObserver = nil
        let transition = ActiveTransition(outgoing: outgoing, song: current, client: client,
                                          endTime: endTime, seconds: remaining,
                                          countsCompletedPlay: recordedCurrent && !completedCurrent)
        if destination == nil { insertUpcoming([song], next: true) }
        index = destination ?? index + 1
        recordedCurrent = false
        completedCurrent = false
        duration = Double(song.duration ?? 0)
        ended = false
        player = prepared.player
        observePlayer()
        start(autoplay: false, prepared: prepared)
        activeTransition = transition
        wantsPlayback = true
        applyVolume()
        player.play()
        updateStatus()
        saveQueue()
        loadAutoplay()

        let transitionID = itemID
        transitionTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(35))
                guard !Task.isCancelled, let self, self.itemID == transitionID,
                      let transition = self.activeTransition else { return }
                let position = self.player.currentTime().seconds
                let outgoingPosition = transition.outgoing.currentTime().seconds
                if transition.outgoing.rate == 0 || outgoingPosition >= transition.endTime
                    || self.player.isExternalPlaybackActive || transition.outgoing.isExternalPlaybackActive {
                    self.endCrossfade()
                    return
                }
                if position.isFinite {
                    self.activeTransition?.progress = min(1, max(0, position / transition.seconds))
                    self.applyVolume()
                }
            }
        }
    }

    private static func defaultAudioOutputUsesAirPlay() -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var device = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device) == noErr,
              device != kAudioObjectUnknown else { return false }

        address.mSelector = kAudioDevicePropertyTransportType
        var transport: UInt32 = 0
        size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(device, &address, 0, nil, &size, &transport) == noErr
            && transport == kAudioDeviceTransportTypeAirPlay
    }

    private func discardPreparedTransition() {
        preparedTransition?.player.cancelPendingPrerolls()
        preparedTransition = nil
    }

    private func endCrossfade() {
        discardPreparedTransition()
        transitionTask?.cancel()
        transitionTask = nil
        guard let transition = activeTransition else { return }
        activeTransition = nil
        let position = transition.outgoing.currentTime().seconds
        // Allow a frame of rounding when AVPlayer stops at the item boundary.
        let finished = position.isFinite && position >= transition.endTime - 0.05
        let song = transition.song
        let connection = transition.client
        if UserDefaults.standard.bool(forKey: Self.rememberPositionKey(for: song, using: connection)) {
            let key = Self.trackPositionKey(for: song, using: connection)
            if finished {
                UserDefaults.standard.removeObject(forKey: key)
            } else if position.isFinite {
                UserDefaults.standard.set(position, forKey: key)
            }
        }
        if finished, transition.countsCompletedPlay, recordsListeningHistory {
            submitCompletedPlay(for: song, using: connection)
        }
        transition.outgoing.pause()
        transition.outgoing.replaceCurrentItem(with: nil)
        applyVolume()
    }

    func restoreQueue(using connection: Navidrome) {
        guard current == nil, let saved = savedQueue(using: connection) else { return }
        restoreQueue(saved, using: connection, autoplay: false)
    }

    func canResumeMusic(using connection: Navidrome) -> Bool {
        isRadio && savedQueue(using: connection) != nil
    }

    func resumeMusic(using connection: Navidrome) {
        guard isRadio, let saved = savedQueue(using: connection) else { return }
        clear(discardSavedQueue: false)
        restoreQueue(saved, using: connection, autoplay: true)
    }

    private func savedQueue(using connection: Navidrome) -> QueueSnapshot? {
        let snapshot = usesTemporaryQueue ? temporaryQueue : queueDefaults.data(forKey: Self.queueDefaultsKey)
            .flatMap { try? JSONDecoder().decode(QueueSnapshot.self, from: $0) }
        guard let saved = snapshot, saved.server == connection.server, saved.username == connection.username,
              saved.entries.indices.contains(saved.index),
              Set(saved.entries.map(\.id)).count == saved.entries.count else { return nil }
        return saved
    }

    private func restoreQueue(_ saved: QueueSnapshot, using connection: Navidrome, autoplay: Bool) {
        let entryIDs = Set(saved.entries.map(\.id))
        client = connection
        statisticsSession = connection.sessionID
        queueEntries = saved.entries
        for entry in saved.entries { OfflineAudio.indexExistingFile(for: entry.song, using: connection) }
        index = saved.index
        history = saved.history
        recordedCurrent = saved.recordedCurrent ?? false
        songStationSeed = saved.songStationSeed
        unshuffledOrder = Set(saved.unshuffledOrder) == entryIDs && saved.unshuffledOrder.count == entryIDs.count
            ? saved.unshuffledOrder : saved.entries.map(\.id)
        shuffled = saved.shuffled
        shuffleMode = saved.shuffleMode
        repeatMode = saved.repeatMode
        duration = Double(saved.entries[saved.index].song.duration ?? 0)
        start(autoplay: autoplay, resumeAt: saved.position ?? 0)
        loadAutoplay()
    }

    private func saveQueue() {
        guard let client, current != nil, !isRadio else { return }
        let snapshot = QueueSnapshot(server: client.server, username: client.username, entries: queueEntries,
                                     index: index, history: history, unshuffledOrder: unshuffledOrder,
                                     shuffled: shuffled, shuffleMode: shuffleMode, repeatMode: repeatMode,
                                     position: ended ? 0 : elapsed, songStationSeed: songStationSeed,
                                     recordedCurrent: recordedCurrent)
        if usesTemporaryQueue {
            temporaryQueue = snapshot
        } else if let data = try? JSONEncoder().encode(snapshot) {
            queueDefaults.set(data, forKey: Self.queueDefaultsKey)
        }
    }

    func canStartSongStation(_ song: Song, using client: Navidrome) -> Bool {
        !downloadedAutoplayOnly || OfflineAudio.file(for: song, using: client) != nil
    }

    func canStartStationForCurrentItem(_ itemID: UUID, using client: Navidrome) -> Bool {
        guard self.itemID == itemID, let song = currentLibraryQueueEntry(using: client)?.song else { return false }
        return canStartSongStation(song, using: client)
    }

    func startStationForCurrentItem(_ itemID: UUID, using client: Navidrome) {
        guard self.itemID == itemID, let song = currentLibraryQueueEntry(using: client)?.song else { return }
        startSongStation(song, using: client)
    }

    func startSongStation(_ song: Song, using client: Navidrome) {
        guard canStartSongStation(song, using: client) else { return }
        repeatMode = .off
        play([song], using: client, stationSeed: song)
    }

    @discardableResult
    func play(_ songs: [Song], at index: Int = 0, using client: Navidrome, stationSeed: Song? = nil,
              albumTracks: [QueueEntry.AlbumTrack?]? = nil, playlistTracks: [QueueEntry.PlaylistTrack?]? = nil) -> [UUID] {
        replaceQueue(with: songs, at: index, using: client, stationSeed: stationSeed,
                     moveSelectedToFront: false, albumTracks: albumTracks, playlistTracks: playlistTracks)
    }

    @discardableResult
    private func replaceQueue(with songs: [Song], at index: Int, using client: Navidrome,
                              stationSeed: Song?, moveSelectedToFront: Bool,
                              albumTracks: [QueueEntry.AlbumTrack?]?, playlistTracks: [QueueEntry.PlaylistTrack?]?) -> [UUID] {
        guard songs.indices.contains(index) else { return [] }
        saveTrackPosition()
        resetAutoplay()
        songStationSeed = stationSeed
        self.station = nil
        isDirectStream = false
        self.client = client
        if statisticsSession != client.sessionID {
            statisticsSession = client.sessionID
            playedSongs.removeAll()
        }
        let tracks = albumTracks?.count == songs.count ? albumTracks : nil
        let playlistTracks = playlistTracks?.count == songs.count ? playlistTracks : nil
        queueEntries = songs.enumerated().map {
            QueueEntry(song: $0.element, albumTrack: tracks?[$0.offset], playlistTrack: playlistTracks?[$0.offset])
        }
        unshuffledOrder = queueEntries.map(\.id)
        let entryIDs = unshuffledOrder
        if moveSelectedToFront, index != 0 {
            let selected = queueEntries.remove(at: index)
            queueEntries.insert(selected, at: 0)
        }
        jump(to: moveSelectedToFront ? 0 : index, shuffleUpcoming: shuffled, saveOutgoingPosition: false)
        return entryIDs
    }

    func isCurrentRadioStation(_ station: RadioStation) -> Bool {
        guard !isDirectStream, let url = station.streamURL else { return false }
        return self.station?.id == station.id && self.station?.streamURL == url
    }

    func toggleRadioStation(_ station: RadioStation) {
        guard station.streamURL != nil else { return }
        if isCurrentRadioStation(station) {
            toggle()
        } else {
            playRadio(station)
        }
    }

    func playRadio(_ station: RadioStation, direct: Bool = false) {
        guard station.streamURL != nil else { return }
        let previousHistory = history
        saveQueue()
        clear(discardSavedQueue: false)
        history = previousHistory
        self.station = station
        isDirectStream = direct
        queueEntries = [QueueEntry(song: Song(id: "radio:" + station.id, title: station.name, artist: direct ? "网络音频" : "直播电台",
                                             album: nil, coverArt: station.coverArt, duration: nil))]
        jump(to: 0)
    }

    func enqueue(_ song: Song, next: Bool, using client: Navidrome) {
        enqueue([song], next: next, using: client)
    }

    func enqueue(_ songs: [Song], next: Bool, using client: Navidrome, albumTracks: [QueueEntry.AlbumTrack?]? = nil,
                 playlistTracks: [QueueEntry.PlaylistTrack?]? = nil) {
        guard !songs.isEmpty else { return }
        guard !isRadio, current != nil, self.client?.sessionID == client.sessionID, !ended || awaitingAutoplay else {
            play(songs, using: client, albumTracks: albumTracks, playlistTracks: playlistTracks)
            return
        }
        insertUpcoming(songs, next: next, albumTracks: albumTracks, playlistTracks: playlistTracks)
        if awaitingAutoplay, let nextQueueIndex {
            jump(to: nextQueueIndex)
        } else {
            if autoplaySongs.isEmpty { loadAutoplay() }
            saveQueue()
        }
    }

    private func insertUpcoming(_ songs: [Song], next: Bool, albumTracks: [QueueEntry.AlbumTrack?]? = nil,
                                playlistTracks: [QueueEntry.PlaylistTrack?]? = nil) {
        let albumOrigins = albumTracks?.count == songs.count ? albumTracks : nil
        let origins = playlistTracks?.count == songs.count ? playlistTracks : nil
        let added = songs.enumerated().map {
            QueueEntry(song: $0.element, playsNext: next, albumTrack: albumOrigins?[$0.offset],
                       playlistTrack: origins?[$0.offset])
        }
        let destination = next ? index + 1 : queueEntries.count
        let nextID = queueEntries.indices.contains(destination) ? queueEntries[destination].id : nil
        let originalDestination = nextID.flatMap { unshuffledOrder.firstIndex(of: $0) } ?? unshuffledOrder.endIndex
        unshuffledOrder.insert(contentsOf: added.map(\.id), at: originalDestination)
        queueEntries.insert(contentsOf: added, at: destination)
        let ids = Set(songs.map(\.id))
        autoplaySongs.removeAll { ids.contains($0.id) }
    }

    func playUpcoming(id: UUID) {
        guard let position = upcoming.firstIndex(where: { $0.id == id }) else { return }
        jump(to: position)
    }

    func replayHistory(_ song: Song, using connection: Navidrome) {
        guard !isRadio, current != nil, client?.sessionID == connection.sessionID else {
            play([song], using: connection)
            return
        }
        insertUpcoming([song], next: true)
        jump(to: index + 1)
    }

    private func jump(to index: Int, shuffleUpcoming: Bool = false, saveOutgoingPosition: Bool = true) {
        guard queueEntries.indices.contains(index) else { return }
        if saveOutgoingPosition { saveTrackPosition() }
        awaitingAutoplay = false
        self.index = index
        if shuffleUpcoming { reorderUpcoming() }
        recordedCurrent = false
        completedCurrent = false
        elapsed = 0
        duration = Double(queueEntries[index].song.duration ?? 0)
        ended = false
        start(resumeAt: rememberedPosition(for: queueEntries[index].song))
        saveQueue()
        loadAutoplay()
    }

    func toggle() {
        guard current != nil else { return }
        endCrossfade()
        if awaitingAutoplay {
            awaitingAutoplay = false
            updateStatus()
        } else if issue != nil {
            start(resumeAt: elapsed)
        } else if ended {
            jump(to: index)
        } else {
            wantsPlayback.toggle()
            if wantsPlayback {
                if !seekWhenReady, pendingSeek == nil { player.play() }
            } else {
                player.pause()
                saveTrackPosition()
            }
            updateStatus()
        }
    }

    func next() {
        guard !isRadio else { return }
        if let nextQueueIndex {
            jump(to: nextQueueIndex)
        } else if let song = autoplaySongs.first {
            playAutoplaySong(song)
        } else if autoplayEnabled && autoplayLoading {
            awaitingAutoplay = true
            ended = true
            wantsPlayback = false
            player.pause()
            updateStatus()
        }
    }

    func cycleRepeatMode() {
        switch repeatMode {
        case .off: setRepeatMode(.all)
        case .all: setRepeatMode(.one)
        case .one: setRepeatMode(.off)
        }
    }

    func setRepeatMode(_ mode: PlaybackRepeatMode) {
        guard canSetPlaybackOrder, repeatMode != mode else { return }
        repeatMode = mode
        saveQueue()
    }

    func toggleAutoplay() {
        autoplayPreference = !autoplayEnabled
        songStationSeed = nil
        UserDefaults.standard.set(autoplayPreference, forKey: "autoplayEnabled")
        if autoplayEnabled {
            loadAutoplay()
        } else {
            resetAutoplay()
            updateStatus()
        }
    }

    func playAutoplaySong(_ song: Song) {
        guard autoplayEnabled, !isRadio, current != nil,
              let recommendation = autoplaySongs.first(where: { $0.id == song.id }) else { return }
        insertUpcoming([recommendation], next: true)
        jump(to: index + 1)
    }

    func enqueueAutoplaySong(id: String, next: Bool, using connection: Navidrome) {
        guard client?.sessionID == connection.sessionID,
              let recommendation = autoplaySongs.first(where: { $0.id == id }) else { return }
        enqueue(recommendation, next: next, using: connection)
    }

    private func recommendationPreferenceKey(using client: Navidrome) -> String {
        let server = Data(client.server.absoluteString.utf8).base64EncodedString()
        let account = Data(client.username.utf8).base64EncodedString()
        return "lessRecommendedSongs.\(server).\(account)"
    }

    private func lessRecommendedSongIDs(using client: Navidrome) -> Set<String> {
        Set(queueDefaults.stringArray(forKey: recommendationPreferenceKey(using: client)) ?? [])
    }

    private func recommendationTraits(for song: Song) -> [String] {
        var traits: [String] = []
        if let artist = song.artistId, !artist.isEmpty {
            traits.append("artist-id:" + artist)
        }
        if let artist = song.artist?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !artist.isEmpty {
            traits.append("artist:" + artist)
            if let album = song.album?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !album.isEmpty {
                traits.append("album:" + artist + "\n" + album)
            }
        }
        if let album = song.albumId, !album.isEmpty {
            traits.append("album-id:" + album)
        }
        return traits
    }

    private func rankRecommendations(_ songs: [Song], using client: Navidrome) -> [Song] {
        let key = recommendationPreferenceKey(using: client) + ".traits"
        let preferences = queueDefaults.dictionary(forKey: key) as? [String: [String]] ?? [:]
        let excludedTraits = Set(preferences.values.joined())
        guard !excludedTraits.isEmpty else { return songs }
        var unrelated: [Song] = []
        var related: [Song] = []
        for song in songs {
            if excludedTraits.isDisjoint(with: recommendationTraits(for: song)) {
                unrelated.append(song)
            } else {
                related.append(song)
            }
        }
        return unrelated + related
    }

    private(set) var recommendationPreferenceRevision = 0

    func recommendsLess(_ song: Song, using client: Navidrome) -> Bool {
        _ = recommendationPreferenceRevision
        return lessRecommendedSongIDs(using: client).contains(song.id)
    }

    func toggleRecommendLess(_ song: Song, using connection: Navidrome) {
        let key = recommendationPreferenceKey(using: connection)
        var ids = lessRecommendedSongIDs(using: connection)
        let undoing = ids.remove(song.id) != nil
        if !undoing { ids.insert(song.id) }
        queueDefaults.set(ids.sorted(), forKey: key)
        let traitsKey = key + ".traits"
        var traits = queueDefaults.dictionary(forKey: traitsKey) as? [String: [String]] ?? [:]
        traits[song.id] = undoing ? nil : recommendationTraits(for: song)
        queueDefaults.set(traits, forKey: traitsKey)
        recommendationPreferenceRevision += 1
        guard let client, recommendationPreferenceKey(using: client) == key else { return }
        if undoing {
            reloadAutoplayRecommendations()
        } else {
            let eligible = autoplaySongs.filter { !ids.contains($0.id) }
            autoplaySongs = rankRecommendations(eligible, using: client)
            if autoplaySongs.isEmpty { loadAutoplay() }
        }
    }

    func removeAutoplaySong(_ song: Song) {
        guard autoplaySongs.contains(where: { $0.id == song.id }) else { return }
        dismissedAutoplayIDs.insert(song.id)
        autoplaySongs.removeAll { $0.id == song.id }
        if autoplaySongs.isEmpty { loadAutoplay() }
    }

    func clearAutoplayRecommendations() {
        dismissedAutoplayIDs.formUnion(autoplaySongs.map(\.id))
        autoplaySongs.removeAll()
    }

    func retryAutoplay() {
        loadAutoplay()
    }

    func setDownloadedAutoplayOnly(_ downloadedOnly: Bool) {
        guard downloadedAutoplayOnly != downloadedOnly else { return }
        downloadedAutoplayOnly = downloadedOnly
        reloadAutoplayRecommendations()
    }

    func refreshDownloadedAutoplay() {
        guard downloadedAutoplayOnly else { return }
        reloadAutoplayRecommendations()
    }

    private func reloadAutoplayRecommendations() {
        let wasAwaiting = awaitingAutoplay
        autoplayTask?.cancel()
        autoplayTask = nil
        autoplaySongs = []
        autoplayLoading = false
        autoplayIssue = nil
        loadAutoplay()
        if wasAwaiting && !autoplayLoading { finishAutoplayLoad() }
    }

    private func resetAutoplay() {
        autoplayTask?.cancel()
        autoplayTask = nil
        dismissedAutoplayIDs.removeAll()
        autoplaySongs = []
        autoplayLoading = false
        autoplayIssue = nil
        awaitingAutoplay = false
    }

    private func loadAutoplay() {
        guard autoplayEnabled, !isRadio, autoplaySongs.isEmpty, autoplayTask == nil,
              let client, let current else { return }
        autoplayLoading = true
        autoplayIssue = nil
        let seed = songStationSeed ?? current
        let excluded = Set(queueEntries.map(\.song.id) + history.map(\.id))
            .union(dismissedAutoplayIDs)
            .union(lessRecommendedSongIDs(using: client))
        let downloadedOnly = downloadedAutoplayOnly
        autoplayTask = Task { [weak self] in
            do {
                let songs: [Song]
                if downloadedOnly {
                    let available = OfflineAudio.downloadedSongs(using: client).filter { !excluded.contains($0.id) }
                    let genre = seed.genre
                    let matching = available.filter { genre != nil && $0.genre == genre }
                    let other = available.filter { genre == nil || $0.genre != genre }
                    songs = matching + other
                } else {
                    songs = try await client.autoplaySongs(after: seed, excluding: excluded)
                }
                try Task.checkCancellation()
                guard let self else { return }
                let queued = Set(self.queueEntries.map(\.song.id))
                let blocked = queued.union(self.dismissedAutoplayIDs)
                    .union(self.lessRecommendedSongIDs(using: client))
                let eligible = songs.filter { !blocked.contains($0.id) }
                self.autoplaySongs = Array(self.rankRecommendations(eligible, using: client).prefix(20))
                self.finishAutoplayLoad()
            } catch {
                guard !Task.isCancelled, let self else { return }
                self.autoplayIssue = error.localizedDescription
                self.finishAutoplayLoad()
            }
        }
    }

    private func finishAutoplayLoad() {
        autoplayTask = nil
        autoplayLoading = false
        let shouldAdvance = awaitingAutoplay
        awaitingAutoplay = false
        if shouldAdvance, canAdvance {
            next()
        } else {
            updateStatus()
        }
    }

    func removeUpcoming(id: UUID) {
        guard let position = upcoming.firstIndex(where: { $0.id == id }) else { return }
        queueEntries.remove(at: position)
        unshuffledOrder.removeAll { $0 == id }
        saveQueue()
    }

    @discardableResult
    func moveUpcoming(_ id: UUID, onto target: UUID, after insertAfterTarget: Bool? = nil) -> Bool {
        guard id != target, let source = upcoming.firstIndex(where: { $0.id == id }),
              let destination = upcoming.firstIndex(where: { $0.id == target }) else { return false }
        let after = insertAfterTarget ?? (source < destination)
        let targetAfterRemoval = destination - (source < destination ? 1 : 0)
        let insertion = targetAfterRemoval + (after ? 1 : 0)
        guard insertion != source else { return true }
        let entry = queueEntries.remove(at: source)
        queueEntries.insert(entry, at: insertion)
        moveOriginalEntry(id, relativeTo: target, after: after)
        saveQueue()
        return true
    }

    func moveUpcoming(_ id: UUID, by offset: Int) {
        let entries = upcoming
        guard let source = entries.firstIndex(where: { $0.id == id }),
              let destination = entries.index(source, offsetBy: offset, limitedBy: offset < 0 ? entries.startIndex : entries.endIndex),
              entries.indices.contains(destination) else { return }
        moveUpcoming(id, onto: entries[destination].id)
    }

    func promoteUpcoming(id: UUID) {
        guard let source = upcoming.firstIndex(where: { $0.id == id }),
              let first = upcoming.first else { return }
        var entry = queueEntries.remove(at: source)
        entry.playsNext = true
        queueEntries.insert(entry, at: index + 1)
        if first.id != id { moveOriginalEntry(id, relativeTo: first.id, after: false) }
        saveQueue()
    }

    private func moveOriginalEntry(_ id: UUID, relativeTo target: UUID, after: Bool) {
        unshuffledOrder.removeAll { $0 == id }
        if let position = unshuffledOrder.firstIndex(of: target) {
            unshuffledOrder.insert(id, at: after ? position + 1 : position)
        } else {
            unshuffledOrder = queueEntries.map(\.id)
        }
    }

    func clearUpcoming() {
        let ids = Set(upcoming.map(\.id))
        guard !ids.isEmpty else { return }
        queueEntries.removeLast(ids.count)
        unshuffledOrder.removeAll { ids.contains($0) }
        saveQueue()
    }

    func clearHistory() {
        history.removeAll()
        saveQueue()
    }

    func removePreviousPlay(at index: Int, revision: Int) {
        guard revision == historyRevision, previousPlays.indices.contains(index) else { return }
        history.remove(at: index)
        saveQueue()
    }

    func toggleShuffle() {
        guard canSetPlaybackOrder else { return }
        shuffled.toggle()
        reorderUpcoming()
        saveQueue()
    }

    func setShuffleMode(_ mode: PlaybackShuffleMode) {
        guard canSetPlaybackOrder, shuffleMode != mode else { return }
        shuffleMode = mode
        if shuffled { reorderUpcoming() }
        saveQueue()
    }

    private func reorderUpcoming() {
        let entries = upcoming
        let movable = entries.filter { !$0.playsNext }
        guard movable.count > 1 else { return }
        let order = Dictionary(uniqueKeysWithValues: unshuffledOrder.enumerated().map { ($0.element, $0.offset) })
        let original = movable.sorted { (order[$0.id] ?? Int.max) < (order[$1.id] ?? Int.max) }
        let reordered: [QueueEntry]
        if !shuffled {
            reordered = original
        } else {
            switch shuffleMode {
            case .songs: reordered = movable.shuffled()
            case .albums: reordered = shuffledGroups(original, key: albumShuffleKey, order: albumTrackOrder)
            case .groupings: reordered = shuffledGroups(original, key: groupingShuffleKey)
            }
        }
        var remaining = reordered.makeIterator()
        queueEntries.replaceSubrange(entries.indices, with: entries.map { entry in
            entry.playsNext ? entry : (remaining.next() ?? entry)
        })
    }

    private enum ShuffleGroupKey: Hashable {
        case grouping(String)
        case albumID(String)
        case name(String, String)
        case track(String)
    }

    private func albumShuffleKey(for song: Song) -> ShuffleGroupKey {
        if let id = song.albumId, !id.isEmpty { return .albumID(id) }
        if let album = song.album, !album.isEmpty { return .name(album, song.artist ?? "") }
        return .track(song.id)
    }

    private func groupingShuffleKey(for song: Song) -> ShuffleGroupKey {
        let labels = song.groupings ?? []
        for label in labels {
            let name = label.trimmingCharacters(in: .whitespacesAndNewlines)
            if !name.isEmpty { return .grouping(name) }
        }
        return .track(song.id)
    }

    private func shuffledGroups(
        _ entries: [QueueEntry],
        key: (Song) -> ShuffleGroupKey,
        order: ([QueueEntry]) -> [QueueEntry] = { $0 }
    ) -> [QueueEntry] {
        let groups = Dictionary(grouping: entries) { key($0.song) }
        let currentGroup = current.map(key)
        var keys = groups.keys.filter { $0 != currentGroup }.shuffled()
        if let currentGroup, groups[currentGroup] != nil { keys.insert(currentGroup, at: 0) }
        return keys.flatMap { order(groups[$0] ?? []) }
    }

    private func albumTrackOrder(_ group: [QueueEntry]) -> [QueueEntry] {
        guard group.allSatisfy({ ($0.song.track ?? 0) > 0 }) else { return group }
        return group.sorted { albumTrackPosition($0.song) < albumTrackPosition($1.song) }
    }

    private func albumTrackPosition(_ song: Song) -> (Int, Int) {
        (song.discNumber ?? 1, song.track ?? 0)
    }

    func previous() {
        guard canSetPlaybackOrder else { return }
        if elapsed - (activePlaybackRange.start ?? 0) <= 3,
           let previous = queueEntries.indices.prefix(index).last(where: isEligibleForQueueAdvance) {
            jump(to: previous)
        } else {
            seek(0)
        }
    }

    var nextAlbumIndex: Int? {
        guard canSetPlaybackOrder, let current else { return nil }
        let album = albumShuffleKey(for: current)
        return upcoming.indices.first {
            albumShuffleKey(for: queueEntries[$0].song) != album && isEligibleForQueueAdvance($0)
        }
    }

    var previousAlbumIndex: Int? {
        guard canSetPlaybackOrder, let current else { return nil }
        let album = albumShuffleKey(for: current)
        guard let previous = queueEntries.indices.prefix(index).last(where: {
            albumShuffleKey(for: queueEntries[$0].song) != album && isEligibleForQueueAdvance($0)
        }) else { return nil }
        let previousAlbum = albumShuffleKey(for: queueEntries[previous].song)
        let start = (queueEntries.indices.prefix(previous).last {
            albumShuffleKey(for: queueEntries[$0].song) != previousAlbum
        } ?? -1) + 1
        return (start...previous).first(where: isEligibleForQueueAdvance)
    }

    func skipAlbum(forward: Bool) {
        if let destination = forward ? nextAlbumIndex : previousAlbumIndex {
            jump(to: destination)
        }
    }

    func stop() {
        guard current != nil else { return }
        endCrossfade()
        saveTrackPosition()
        awaitingAutoplay = false
        wantsPlayback = false
        ended = true
        removeItemObservers()
        itemID = UUID()
        itemAvailable = false
        player.pause()
        player.replaceCurrentItem(with: nil)
        elapsed = 0
        issue = nil
        updateStatus()
    }

    func adjustVolume(by change: Double) {
        let adjusted = volume + change
        if adjusted <= 1e-9 {
            volume = 0
        } else if adjusted >= 1 - 1e-9 {
            volume = 1
        } else {
            volume = adjusted
        }
    }

    private var seeksPrecisely = false

    var seekRange: ClosedRange<Double> {
        let upper = min(max(0, duration), activePlaybackRange.end ?? .infinity)
        let lower = min(upper, activePlaybackRange.start ?? 0)
        return lower...upper
    }

    func clampedSeekPosition(_ seconds: Double) -> Double {
        let range = seekRange
        return min(max(seconds, range.lowerBound), range.upperBound)
    }

    func seek(_ seconds: Double, precisely: Bool = false) {
        guard canSeek, seconds.isFinite else { return }
        endCrossfade()
        elapsed = clampedSeekPosition(seconds)
        ended = false
        seeksPrecisely = precisely || activePlaybackRange.start != nil || activePlaybackRange.end != nil
        if player.currentItem?.status == .readyToPlay {
            seekToElapsed()
        } else {
            seekWhenReady = true
        }
    }

    private func seekToElapsed() {
        seekWhenReady = false
        let length = player.currentItem?.duration.seconds ?? .nan
        if length.isFinite, length > 0 {
            duration = length
            if let start = activePlaybackRange.start, start >= length {
                activePlaybackRange.start = nil
                elapsed = 0
            }
            elapsed = clampedSeekPosition(elapsed)
        }
        let request = UUID()
        let item = itemID
        pendingSeek = request
        let tolerance: CMTime = seeksPrecisely ? .zero : .positiveInfinity
        seeksPrecisely = false
        player.seek(to: CMTime(seconds: elapsed, preferredTimescale: 1000),
                    toleranceBefore: tolerance, toleranceAfter: tolerance) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.itemID == item, self.pendingSeek == request else { return }
                self.pendingSeek = nil
                let position = self.player.currentTime().seconds
                if position.isFinite { self.elapsed = max(0, position) }
                if self.wantsPlayback, self.player.timeControlStatus == .paused { self.player.play() }
            }
        }
    }

    func resetForConnection(sessionOnly: Bool) {
        let preservesSavedQueue = sessionOnly && !usesTemporaryQueue
        if preservesSavedQueue { saveQueue() }
        clear(discardSavedQueue: !preservesSavedQueue)
        usesTemporaryQueue = sessionOnly
    }

    func clear(discardSavedQueue: Bool = true) {
        endCrossfade()
        saveTrackPosition()
        if discardSavedQueue {
            if usesTemporaryQueue { temporaryQueue = nil }
            else { queueDefaults.removeObject(forKey: Self.queueDefaultsKey) }
        }
        resetAutoplay()
        removeItemObservers()
        itemID = UUID()
        itemAvailable = false
        player.pause()
        player.replaceCurrentItem(with: nil)
        wantsPlayback = false
        ended = false
        client = nil
        songStationSeed = nil
        station = nil
        isDirectStream = false
        queueEntries = []
        history = []
        unshuffledOrder = []
        index = 0
        elapsed = 0
        duration = 0
        issue = nil
        updateStatus()
    }

    private func start(autoplay: Bool = true, resumeAt position: Double = 0,
                       allowDownload: Bool = true, streamTranscoded: Bool? = nil, allowAlternate: Bool = true,
                       prepared: PreparedTransition? = nil) {
        guard let current else { return }
        endCrossfade()
        let localFile = allowDownload && !isRadio
            ? client.flatMap { OfflineAudio.file(for: current, using: $0) } : nil
        let transcoded = prepared?.transcoded ?? streamTranscoded ?? (streamingQuality != .original)
        let downloaded = prepared?.downloaded ?? (localFile != nil)
        let stream = client?.stream(current, transcoded: transcoded, maxBitRate: streamingQuality.maxBitRate)
        guard let url = localFile ?? station?.streamURL ?? stream else {
            removeItemObservers()
            itemID = UUID()
            player.pause()
            player.replaceCurrentItem(with: nil)
            itemAvailable = false
            wantsPlayback = false
            issue = "本机没有可播放的音频，请重新连接 Navidrome。"
            updateStatus()
            return
        }
        applyVolume()
        removeItemObservers()
        let item = prepared?.item ?? AVPlayerItem(url: url)
        activePlaybackRange = if !isRadio, let client {
            Self.playbackRange(for: current, using: client)
        } else {
            TrackPlaybackRange()
        }
        if let end = activePlaybackRange.end {
            item.forwardPlaybackEndTime = CMTime(seconds: end, preferredTimescale: 1000)
        }
        let id = UUID()
        reachedTrackEnd = false
        itemID = id
        let lower = activePlaybackRange.start ?? 0
        let resume = position.isFinite ? max(lower, position) : lower
        elapsed = resume < (activePlaybackRange.end ?? .infinity) ? resume : lower
        seekWhenReady = elapsed > 0
        seeksPrecisely = seekWhenReady && activePlaybackRange.start != nil
        issue = nil
        wantsPlayback = autoplay
        itemObserver = item.observe(\.status) { [weak self] _, _ in
            Task { @MainActor in
                guard let self, self.itemID == id else { return }
                switch self.player.currentItem?.status {
                case .readyToPlay where self.seekWhenReady:
                    self.seekToElapsed()
                case .failed:
                    self.handleFailure(transcoded: transcoded, downloaded: downloaded, allowAlternate: allowAlternate)
                default:
                    break
                }
            }
        }
        if isRadio, !isDirectStream {
            radioProgramTitle = nil
            let delegate = RadioTitleOutput { [weak self] title in
                guard let self, self.itemID == id, self.itemAvailable, !self.ended else { return }
                self.radioProgramTitle = title == self.station?.name ? nil : title
            }
            let output = AVPlayerItemMetadataOutput(identifiers: nil)
            output.setDelegate(delegate, queue: .main)
            item.add(output)
            radioTitleOutput = delegate
        }
        let center = NotificationCenter.default
        endObserver = center.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.itemID == id else { return }
                self.markCurrentTrackFinished()
                if !self.isRadio && self.repeatMode == .one {
                    self.jump(to: self.index)
                    return
                }
                if !self.canAdvance { self.loadAutoplay() }
                if self.canAdvance {
                    self.next()
                } else {
                    self.ended = true
                    self.wantsPlayback = false
                    if self.isRadio { self.resetRadioProgram() }
                    self.updateStatus()
                }
            }
        }
        failureObserver = center.addObserver(forName: .AVPlayerItemFailedToPlayToEndTime, object: item, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.itemID == id else { return }
                self.handleFailure(transcoded: transcoded, downloaded: downloaded, allowAlternate: allowAlternate)
            }
        }
        if prepared == nil { player.replaceCurrentItem(with: item) }
        itemAvailable = true
        if autoplay && !seekWhenReady { player.play() } else { player.pause() }
        updateStatus()
    }

    private func markCurrentTrackFinished() {
        reachedTrackEnd = true
        if !isRadio, let current, let client,
           UserDefaults.standard.bool(forKey: Self.rememberPositionKey(for: current, using: client)) {
            UserDefaults.standard.removeObject(forKey: Self.trackPositionKey(for: current, using: client))
        }
        submitCompletedPlay()
    }

    private func submitCompletedPlay() {
        guard recordsListeningHistory, !completedCurrent, recordedCurrent, !isRadio, let current, let client else { return }
        completedCurrent = true
        submitCompletedPlay(for: current, using: client)
    }

    private func submitCompletedPlay(for song: Song, using client: Navidrome) {
        Task { [weak self] in
            guard self?.recordsListeningHistory == true else { return }
            do {
                try await client.submitCompletedPlay(songID: song.id)
                guard let self, self.statisticsSession == client.sessionID else { return }
                self.serverHistoryRevision += 1
                let updated = try await client.song(id: song.id)
                guard self.statisticsSession == client.sessionID else { return }
                self.playedSongs[song.id] = self.refreshedPlayStatistics(for: updated, using: client)
            } catch {
                Logger(subsystem: "top.rmfish.pulse", category: "playback")
                    .error("Could not submit or refresh a completed play")
            }
        }
    }

    private func handleFailure(transcoded: Bool, downloaded: Bool, allowAlternate: Bool) {
        if downloaded {
            start(autoplay: wantsPlayback, resumeAt: elapsed, allowDownload: false)
        } else if !isRadio && allowAlternate {
            start(autoplay: wantsPlayback, resumeAt: elapsed, allowDownload: false,
                  streamTranscoded: !transcoded, allowAlternate: false)
        } else {
            player.pause()
            itemAvailable = false
            wantsPlayback = false
            if isRadio { resetRadioProgram() }
            issue = isRadio ? "无法连接这个电台，请检查直播地址。" : "无法播放这首歌，请检查网络或服务器的 MP3 转码设置。"
            updateStatus()
        }
    }

    private func updateStatus() {
        playing = wantsPlayback && player.timeControlStatus == .playing
        waiting = awaitingAutoplay || (wantsPlayback && !playing)
        notifyTrackChangeIfNeeded()
        if recordsListeningHistory, playing, !recordedCurrent, !isRadio, let current {
            recordedCurrent = true
            history.insert(current, at: 0)
            if history.count > 100 { history.removeLast() }
            if let client, let asset = player.currentItem?.asset as? AVURLAsset, asset.url.isFileURL,
               OfflineAudio.recordPlayback(of: current, using: client) {
                downloadHistoryRevision += 1
            }
        }
    }

    private func resetRadioProgram() {
        radioTitleOutput?.cancel()
        radioTitleOutput = nil
        radioProgramTitle = nil
    }

    private func removeItemObservers() {
        resetRadioProgram()
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        if let failureObserver { NotificationCenter.default.removeObserver(failureObserver) }
        endObserver = nil
        failureObserver = nil
        itemObserver = nil
    }
}
