import AudioToolbox
import AVFoundation
import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

enum OfflineAudio {
    static func genres(from songs: [Song]) -> [MusicGenre] {
        let memberships = songs.flatMap { song in song.genreNames.map { (name: $0, song: song) } }
        return Dictionary(grouping: memberships) { $0.name.lowercased() }.values.compactMap { entries in
            guard let name = entries.first?.name else { return nil }
            let tracks = entries.map(\.song)
            return MusicGenre(value: name, songCount: tracks.count, albumCount: albums(from: tracks).count,
                              localCoverArt: tracks.lazy.compactMap(\.coverArt).first)
        }
    }

    static func isAppleLossless(at file: URL) async -> Bool {
        let asset = AVURLAsset(url: file)
        guard let tracks = try? await asset.loadTracks(withMediaType: .audio), !tracks.isEmpty else {
            return false
        }
        for track in tracks {
            guard let formats = try? await track.load(.formatDescriptions), !formats.isEmpty,
                  formats.allSatisfy({ $0.mediaSubType.rawValue == kAudioFormatAppleLossless }) else {
                return false
            }
        }
        return true
    }

    static func file(for song: Song, using client: Navidrome) -> URL? {
        audioFile(in: folder(for: song, using: client))
    }

    static func downloadedSongs(using client: Navidrome) -> [Song] {
        directories(using: client).compactMap { directory in
            guard audioFile(in: directory) != nil,
                  let data = try? Data(contentsOf: directory.appendingPathComponent("song.json")),
                  var song = try? JSONDecoder().decode(Song.self, from: data),
                  directory.lastPathComponent == digest(song.id) else { return nil }
            if let timestamp = try? String(contentsOf: directory.appendingPathComponent("last-played"), encoding: .utf8),
               let date = try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(timestamp),
               date > (song.lastPlayedAt ?? .distantPast) {
                song.played = timestamp
            }
            return song
        }
        .sorted {
            let album = ($0.album ?? "").localizedStandardCompare($1.album ?? "")
            if album != .orderedSame { return album == .orderedAscending }
            let left = ($0.discNumber ?? 0, $0.track ?? 0)
            let right = ($1.discNumber ?? 0, $1.track ?? 0)
            if left != right { return left < right }
            let title = $0.title.localizedStandardCompare($1.title)
            return title == .orderedSame ? $0.id < $1.id : title == .orderedAscending
        }
    }

    static func albums(from songs: [Song]) -> [Album] {
        Dictionary(grouping: songs) { $0.albumId ?? "local-song:" + $0.id }
            .compactMap { id, tracks -> Album? in
                guard let first = tracks.first else { return nil }
                return Album(id: id, name: first.album ?? first.title,
                             artist: first.displayAlbumArtist ?? first.artist,
                             coverArt: tracks.compactMap(\.coverArt).first,
                             year: first.year, song: tracks, genre: first.genre, artistId: first.artistId)
            }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    static func artists(from songs: [Song]) -> [Artist] {
        Dictionary(grouping: songs) { $0.artistId ?? "local-artist:" + ($0.artist ?? "") }
            .compactMap { id, tracks -> Artist? in
                guard let name = tracks.first?.artist, !name.isEmpty else { return nil }
                let albums = albums(from: tracks)
                return Artist(id: id, name: name, coverArt: albums.first?.coverArt,
                              albumCount: albums.count, album: albums)
            }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    static func chronologicalAlbums(_ albums: [Album], by date: (Song) -> Date?,
                                    includesUndated: Bool) -> [Album] {
        albums.compactMap { album -> (Album, Date)? in
            let latest = album.song?.compactMap(date).max()
            guard latest != nil || includesUndated else { return nil }
            return (album, latest ?? .distantPast)
        }
        .sorted { lhs, rhs in
            if lhs.1 != rhs.1 { return lhs.1 > rhs.1 }
            let title = lhs.0.name.localizedStandardCompare(rhs.0.name)
            return title == .orderedSame ? lhs.0.id < rhs.0.id : title == .orderedAscending
        }
        .map { $0.0 }
    }

    static func search(_ query: String, using client: Navidrome) -> SearchResults {
        let downloaded = downloadedSongs(using: client)
        let matching = downloaded.filter {
            [$0.title, $0.artist, $0.album, $0.displayAlbumArtist].compactMap { $0 }
                .contains { $0.localizedStandardContains(query) }
        }
        return SearchResults(
            artist: artists(from: downloaded).filter { $0.name.localizedStandardContains(query) },
            album: albums(from: downloaded).filter {
                $0.name.localizedStandardContains(query) || $0.artist?.localizedStandardContains(query) == true
            },
            song: matching
        )
    }

    static func hasDownloads(using client: Navidrome) -> Bool {
        directories(using: client).contains { audioFile(in: $0) != nil }
    }

    private static func directories(using client: Navidrome) -> [URL] {
        (try? FileManager.default.contentsOfDirectory(at: accountFolder(using: client),
                                                     includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]))?
            .filter { !["Albums", "Artwork", "Playlists", "favorites.json"].contains($0.lastPathComponent) } ?? []
    }

    private static func audioFile(in directory: URL) -> URL? {
        return (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil,
                                                            options: [.skipsHiddenFiles]))?
            .first { $0.deletingPathExtension().lastPathComponent == "audio" }
    }

    static func download(_ song: Song, using client: Navidrome) async throws {
        if file(for: song, using: client) != nil {
            try saveMetadata(for: song, in: folder(for: song, using: client))
            return
        }
        guard let url = client.downloadURL(for: song) else {
            throw PulseError(message: "请重新连接 Navidrome 以下载歌曲。")
        }
        let (temporary, response) = try await URLSession.shared.download(
            for: URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        )
        let files = FileManager.default
        defer { try? files.removeItem(at: temporary) }
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw PulseError(message: "服务器未返回完整的下载文件。")
        }
        let mime = http.mimeType ?? ""
        let suffixes = [song.suffix, http.suggestedFilename.map { URL(fileURLWithPath: $0).pathExtension },
                        UTType(mimeType: mime)?.preferredFilenameExtension]
        guard let suffix = suffixes.compactMap({ $0?.lowercased() }).first(where: {
            (1...10).contains($0.utf8.count) && $0.utf8.allSatisfy { (48...57).contains($0) || (97...122).contains($0) }
        }) else {
            throw PulseError(message: "无法识别下载文件的音频格式。")
        }
        let directory = folder(for: song, using: client)
        try files.createDirectory(at: directory, withIntermediateDirectories: true,
                                  attributes: [.posixPermissions: 0o700])
        let staging = directory.appendingPathComponent(".\(UUID().uuidString).\(suffix)")
        try files.moveItem(at: temporary, to: staging)
        defer { try? files.removeItem(at: staging) }
        let asset = AVURLAsset(url: staging)
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        guard !tracks.isEmpty else {
            throw PulseError(message: "下载文件不包含可播放的音轨。")
        }
        try Task.checkCancellation()
        try saveMetadata(for: song, in: directory)
        if file(for: song, using: client) == nil {
            let destination = directory.appendingPathComponent("audio.\(suffix)")
            do {
                try files.moveItem(at: staging, to: destination)
            } catch {
                if file(for: song, using: client) == nil { throw error }
            }
        }
    }

    static func remove(_ song: Song, using client: Navidrome) throws {
        if let file = file(for: song, using: client) {
            try FileManager.default.removeItem(at: file)
        }
        let directory = folder(for: song, using: client)
        try? FileManager.default.removeItem(at: directory.appendingPathComponent("song.json"))
        try? FileManager.default.removeItem(at: directory.appendingPathComponent("last-played"))
        try? FileManager.default.removeItem(at: directory.appendingPathComponent("lyrics.json"))
    }

    static func savedLyrics(songID: String, using client: Navidrome) -> Lyrics? {
        let directory = folder(songID: songID, using: client)
        guard audioFile(in: directory) != nil,
              let data = try? Data(contentsOf: directory.appendingPathComponent("lyrics.json")) else { return nil }
        return try? JSONDecoder().decode(Lyrics.self, from: data)
    }

    static func saveLyrics(_ lyrics: Lyrics?, songID: String, using client: Navidrome) {
        let directory = folder(songID: songID, using: client)
        guard audioFile(in: directory) != nil else { return }
        let destination = directory.appendingPathComponent("lyrics.json")
        if let lyrics {
            try? JSONEncoder().encode(lyrics).write(to: destination, options: .atomic)
        } else {
            try? FileManager.default.removeItem(at: destination)
        }
    }

    @discardableResult
    static func recordPlayback(of song: Song, using client: Navidrome, at date: Date = .now) -> Bool {
        let directory = folder(for: song, using: client)
        guard audioFile(in: directory) != nil else { return false }
        let timestamp = Date.ISO8601FormatStyle(includingFractionalSeconds: true).format(date)
        do {
            try Data(timestamp.utf8).write(to: directory.appendingPathComponent("last-played"), options: .atomic)
            return true
        } catch {
            return false
        }
    }

    static func indexExistingFile(for song: Song, using client: Navidrome) {
        let directory = folder(for: song, using: client)
        guard audioFile(in: directory) != nil,
              !FileManager.default.fileExists(atPath: directory.appendingPathComponent("song.json").path) else { return }
        try? saveMetadata(for: song, in: directory)
    }

    static func artworkData(id: String, using client: Navidrome) -> Data? {
        try? Data(contentsOf: artworkFile(id: id, using: client))
    }

    static func favoritesSnapshot(using client: Navidrome) -> [Song] {
        let file = accountFolder(using: client).appendingPathComponent("favorites.json")
        guard let data = try? Data(contentsOf: file) else { return [] }
        return (try? JSONDecoder().decode([Song].self, from: data)) ?? []
    }

    static func saveFavoritesSnapshot(_ songs: [Song], using client: Navidrome) {
        let directory = accountFolder(using: client)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                   attributes: [.posixPermissions: 0o700])
            try JSONEncoder().encode(songs).write(to: directory.appendingPathComponent("favorites.json"), options: .atomic)
        } catch {
            // The online favorites list remains available if the snapshot cannot be written.
        }
    }

    static func playlistSnapshots(using client: Navidrome) -> [MusicPlaylist] {
        let directory = playlistFolder(using: client)
        let files = (try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]
        )) ?? []
        let downloadedIDs = Set(downloadedSongs(using: client).map(\.id))
        return files.compactMap { file in
            guard let data = try? Data(contentsOf: file),
                  let playlist = try? JSONDecoder().decode(MusicPlaylist.self, from: data),
                  playlist.entry?.contains(where: { downloadedIDs.contains($0.id) }) == true else { return nil }
            return playlist
        }
    }

    static func albumSnapshot(id: String, using client: Navidrome) -> Album? {
        guard let data = try? Data(contentsOf: albumFile(id: id, using: client)),
              let album = try? JSONDecoder().decode(Album.self, from: data),
              album.id == id else { return nil }
        return album
    }

    static func saveAlbumSnapshot(_ album: Album, using client: Navidrome) {
        guard !Task.isCancelled else { return }
        let destination = albumFile(id: album.id, using: client)
        var metadata = album
        metadata.song = nil
        do {
            try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try JSONEncoder().encode(metadata).write(to: destination, options: .atomic)
        } catch {
            // Downloaded tracks remain playable without album metadata.
        }
    }

    private static func albumFile(id: String, using client: Navidrome) -> URL {
        accountFolder(using: client).appendingPathComponent("Albums", isDirectory: true)
            .appendingPathComponent(digest(id) + ".json", isDirectory: false)
    }

    static func playlistSnapshot(id: String, using client: Navidrome) -> MusicPlaylist? {
        guard let data = try? Data(contentsOf: playlistFile(id: id, using: client)) else { return nil }
        return try? JSONDecoder().decode(MusicPlaylist.self, from: data)
    }

    static func playlistArtworkID(_ playlist: MusicPlaylist, using client: Navidrome) -> String? {
        let files = FileManager.default
        if let id = playlist.coverArt, files.fileExists(atPath: artworkFile(id: id, using: client).path) {
            return id
        }
        for song in playlist.entry ?? [] {
            if let id = song.coverArt,
               files.fileExists(atPath: artworkFile(id: id, using: client).path),
               file(for: song, using: client) != nil {
                return id
            }
        }
        return nil
    }

    static func savePlaylistSnapshot(_ playlist: MusicPlaylist, using client: Navidrome) {
        guard playlist.entry != nil, !Task.isCancelled else { return }
        do {
            try FileManager.default.createDirectory(at: playlistFolder(using: client),
                                                   withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try JSONEncoder().encode(playlist).write(to: playlistFile(id: playlist.id, using: client), options: .atomic)
        } catch {
            // The remote playlist remains available if the snapshot cannot be written.
        }
    }

    static func removePlaylistSnapshot(id: String, using client: Navidrome) {
        try? FileManager.default.removeItem(at: playlistFile(id: id, using: client))
    }

    private static func playlistFolder(using client: Navidrome) -> URL {
        accountFolder(using: client).appendingPathComponent("Playlists", isDirectory: true)
    }

    private static func playlistFile(id: String, using client: Navidrome) -> URL {
        playlistFolder(using: client).appendingPathComponent(digest(id) + ".json", isDirectory: false)
    }

    static func cacheArtwork(id: String, using client: Navidrome) async {
        let destination = artworkFile(id: id, using: client)
        let files = FileManager.default
        guard !Task.isCancelled, !files.fileExists(atPath: destination.path) else { return }
        guard let url = client.artwork(id: id, size: 448) else { return }
        let request = URLRequest(url: url, timeoutInterval: 5)
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200, !Task.isCancelled else { return }
        storeArtwork(data, at: destination, policy: .missingOnly)
    }

    static func saveArtwork(_ data: Data, id: String, using client: Navidrome) {
        storeArtwork(data, at: artworkFile(id: id, using: client))
    }

    static func replaceCachedArtwork(_ data: Data, id: String, using client: Navidrome) {
        storeArtwork(data, at: artworkFile(id: id, using: client), policy: .existingOnly)
    }

    static func upgradeCachedArtwork(_ data: Data, id: String, using client: Navidrome) {
        storeArtwork(data, at: artworkFile(id: id, using: client), policy: .largerExisting)
    }

    private enum ArtworkWritePolicy {
        case always, missingOnly, existingOnly, largerExisting
    }

    private static let artworkWriteLock = NSLock()

    private static func storeArtwork(_ data: Data, at destination: URL, policy: ArtworkWritePolicy = .always) {
        guard data.count <= 8 * 1024 * 1024,
              let image = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetCount(image) > 0 else { return }
        artworkWriteLock.withLock {
            let files = FileManager.default
            let exists = files.fileExists(atPath: destination.path)
            switch policy {
            case .always: break
            case .missingOnly: guard !exists else { return }
            case .existingOnly: guard exists else { return }
            case .largerExisting:
                guard exists,
                      let old = CGImageSourceCreateWithURL(destination as CFURL, nil),
                      artworkPixelEdge(image) > artworkPixelEdge(old) else { return }
            }
            do {
                try files.createDirectory(at: destination.deletingLastPathComponent(),
                                          withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                try data.write(to: destination, options: .atomic)
            } catch {
                // Artwork is optional for offline playback.
            }
        }
    }

    private static func artworkPixelEdge(_ image: CGImageSource) -> Int {
        let properties = CGImageSourceCopyPropertiesAtIndex(image, 0, nil) as? [CFString: Any]
        return min(properties?[kCGImagePropertyPixelWidth] as? Int ?? 0,
                   properties?[kCGImagePropertyPixelHeight] as? Int ?? 0)
    }

    private static func artworkFile(id: String, using client: Navidrome) -> URL {
        accountFolder(using: client)
            .appendingPathComponent("Artwork", isDirectory: true)
            .appendingPathComponent(digest(id), isDirectory: false)
    }

    private static func saveMetadata(for song: Song, in directory: URL) throws {
        try JSONEncoder().encode(song).write(to: directory.appendingPathComponent("song.json"), options: .atomic)
    }

    private static func folder(for song: Song, using client: Navidrome) -> URL {
        folder(songID: song.id, using: client)
    }

    private static func folder(songID: String, using client: Navidrome) -> URL {
        accountFolder(using: client).appendingPathComponent(digest(songID), isDirectory: true)
    }

    static func accountFolder(using client: Navidrome) -> URL {
        let bundleID = Bundle.main.bundleIdentifier ?? "top.rmfish.pulse"
        return URL.applicationSupportDirectory
            .appendingPathComponent(bundleID, isDirectory: true)
            .appendingPathComponent("Downloads", isDirectory: true)
            .appendingPathComponent(digest(client.server.absoluteString + "\n" + client.username), isDirectory: true)
    }

    private static func digest(_ value: String) -> String {
        SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}
