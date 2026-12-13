import CryptoKit
import Foundation
import Security

struct Album: Codable, Identifiable, Sendable {
    let id: String
    let name: String
    let artist: String?
    var coverArt: String?
    let year: Int?
    var song: [Song]?
    var genre: String? = nil
    var starred: String? = nil
    var artistId: String? = nil
    var userRating: Int? = nil
    var sortName: String? = nil
    var duration: Int? = nil
    var releaseDate: AlbumReleaseDate? = nil
    var originalReleaseDate: AlbumReleaseDate? = nil
    var recordLabels: [AlbumRecordLabel]? = nil
    var isCompilation: Bool? = nil
    var sortingTitle: String { sortName.flatMap { $0.isEmpty ? nil : $0 } ?? name }
}

struct AlbumReleaseDate: Codable, Sendable {
    let year: Int?
    let month: Int?
    let day: Int?

    var displayText: String? {
        guard let year, year > 0 else { return nil }
        var text = "\(year)年"
        if let month, (1...12).contains(month) {
            text += "\(month)月"
            if let day, (1...31).contains(day) { text += "\(day)日" }
        }
        return text
    }
}

struct AlbumRecordLabel: Codable, Sendable {
    let name: String
}

struct SongArtistReference: Codable, Sendable {
    let id: String?
    let name: String
}

struct SongContributor: Codable, Sendable {
    let role: String
    let artist: SongArtistReference
}

struct SongReplayGain: Codable, Sendable {
    let trackGain: Double?
    let albumGain: Double?
    let trackPeak: Double?
    let albumPeak: Double?

    var multiplier: Double {
        let gain: Double
        let peak: Double?
        if let trackGain, trackGain.isFinite {
            gain = trackGain
            peak = trackPeak
        } else if let albumGain, albumGain.isFinite {
            gain = albumGain
            peak = albumPeak
        } else {
            return 1
        }
        let linear = pow(10, min(30, max(-60, gain)) / 20)
        guard let peak, peak.isFinite, peak > 0 else { return linear }
        return min(linear, 1 / peak)
    }
}

struct Song: Codable, Identifiable, Sendable {
    struct GenreTag: Codable, Sendable {
        let name: String
    }

    let id: String
    let title: String
    let artist: String?
    let album: String?
    let coverArt: String?
    let duration: Int?
    var genre: String? = nil
    var genres: [GenreTag]? = nil
    var playCount: Int? = nil
    var track: Int? = nil
    var albumId: String? = nil
    var artistId: String? = nil
    var discNumber: Int? = nil
    var year: Int? = nil
    var bitRate: Int? = nil
    var samplingRate: Int? = nil
    var bitDepth: Int? = nil
    var channelCount: Int? = nil
    var size: Int64? = nil
    var suffix: String? = nil
    var groupings: [String]? = nil
    var userRating: Int? = nil
    var starred: String? = nil
    var sortName: String? = nil
    var displayAlbumArtist: String? = nil
    var displayComposer: String? = nil
    var artists: [SongArtistReference]? = nil
    var albumArtists: [SongArtistReference]? = nil
    var contributors: [SongContributor]? = nil
    var created: String? = nil
    var played: String? = nil
    var bpm: Int? = nil
    var comment: String? = nil
    var replayGain: SongReplayGain? = nil

    var lyricCredits: String? {
        let contributors = contributors ?? []
        let writers = contributors.filter { $0.role == "lyricist" || $0.role == "songwriter" }.map(\.artist.name)
        let composers = contributors.filter { $0.role == "composer" }.map(\.artist.name)
        let fallback = displayComposer.map { [$0] } ?? []
        var seen: Set<String> = []
        let names = (writers + (composers.isEmpty ? fallback : composers))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
        return names.isEmpty ? nil : names.joined(separator: "、")
    }

    var shareText: String {
        [title, artist, album].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " — ")
    }

    var addedAt: Date? { Self.parseTimestamp(created) }
    var lastPlayedAt: Date? { Self.parseTimestamp(played) }

    private static func parseTimestamp(_ value: String?) -> Date? {
        guard let value else { return nil }
        return (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(value))
            ?? (try? Date.ISO8601FormatStyle().parse(value))
    }

    var sortingTitle: String { sortName.flatMap { $0.isEmpty ? nil : $0 } ?? title }
}

extension Sequence {
    func completeNonnegativeTotal<Value: FixedWidthInteger>(
        _ value: (Element) -> Value?
    ) -> Value? {
        var total: Value = 0
        for item in self {
            guard let amount = value(item), amount >= 0 else { return nil }
            let (sum, overflow) = total.addingReportingOverflow(amount)
            guard !overflow else { return nil }
            total = sum
        }
        return total
    }
}

extension Album {
    var summaryDuration: Int? {
        if let duration, duration >= 0 { return duration }
        return song?.completeNonnegativeTotal(\.duration)
    }

    static func summarySize(of albums: [Album]) -> Int64? {
        let trackLists = albums.compactMap(\.song)
        guard trackLists.count == albums.count else { return nil }
        let tracks = trackLists.joined()
        return tracks.isEmpty ? nil : tracks.completeNonnegativeTotal(\.size)
    }
}

struct Artist: Decodable, Identifiable, Sendable {
    let id: String
    let name: String
    let coverArt: String?
    let albumCount: Int?
    let album: [Album]?
    var sortName: String? = nil
    var starred: String? = nil
}

struct RadioStation: Decodable, Identifiable, Sendable {
    let id: String
    let name: String
    let streamUrl: String
    var homePageUrl: String? = nil
    var coverArt: String? = nil

    var streamURL: URL? { webURL(streamUrl) }
    var homePageURL: URL? { homePageUrl.flatMap(webURL) }

    private func webURL(_ value: String) -> URL? {
        guard let url = URL(string: value),
              ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
              url.host != nil, url.user == nil, url.password == nil else { return nil }
        return url
    }
}

struct MusicPlaylist: Codable, Identifiable, Sendable {
    let id: String
    let name: String
    let coverArt: String?
    let songCount: Int?
    let entry: [Song]?
    let owner: String?
    var comment: String? = nil
    var isPublic: Bool? = nil

    private enum CodingKeys: String, CodingKey {
        case id, name, coverArt, songCount, entry, owner, comment
        case isPublic = "public"
    }
}

struct MusicGenre: Decodable, Identifiable, Equatable, Sendable {
    let value: String
    let songCount: Int?
    let albumCount: Int?
    var localCoverArt: String? = nil
    var id: String { value }

    func contains(_ song: Song) -> Bool {
        song.genreNames.contains { $0.caseInsensitiveCompare(value) == .orderedSame }
    }
}

extension Song {
    var genreNames: [String] {
        var seen = Set<String>()
        return ([genre].compactMap { $0 } + (genres ?? []).map(\.name))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
    }
}

struct SearchResults: Decodable, Sendable {
    let artist: [Artist]?
    let album: [Album]?
    let song: [Song]?
}

struct Lyrics: Codable, Sendable {
    struct Line: Codable, Sendable {
        let start: Double?
        let value: String
    }

    struct CueLine: Codable, Sendable {
        struct Cue: Codable, Sendable {
            let start: Double
            let end: Double
            let byteStart: Int
            let byteEnd: Int
        }

        let index: Int
        let value: String
        let cue: [Cue]
        var end: Double? = nil
    }

    struct TimedSegment {
        let range: Range<String.Index>
        let start: Double
        let end: Double
    }

    let synced: Bool
    let offset: Double?
    let line: [Line]
    var kind: String? = nil
    var cueLine: [CueLine]? = nil
    var translations: [Int: [String]]? = nil
    var pronunciations: [Int: [String]]? = nil

    static func preferredTrack(in tracks: [Lyrics]) -> Lyrics? {
        let available = tracks.filter { $0.line.contains { !$0.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } }
        let primary = available.filter { $0.kind == nil || $0.kind == "main" }
        let candidates = primary.isEmpty ? available : primary
        return candidates.first { track in
            track.line.contains { entry in
                track.time(for: entry) != nil && !entry.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }
        } ?? candidates.first
    }

    mutating func attachSupplementalTracks(from tracks: [Lyrics]) {
        guard synced, kind == nil || kind == "main" else { return }
        translations = alignedLines(ofKind: "translation", from: tracks)
        pronunciations = alignedLines(ofKind: "pronunciation", from: tracks)
    }

    private func alignedLines(ofKind kind: String, from tracks: [Lyrics]) -> [Int: [String]]? {
        guard let track = Self.preferredTrack(in: tracks.filter { $0.kind == kind }), track.synced else { return nil }
        let starts = line.enumerated().compactMap { index, entry -> (index: Int, time: Double)? in
            guard !entry.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  let time = time(for: entry) else { return nil }
            return (index, time)
        }
        var aligned: [Int: [String]] = [:]
        for entry in track.line {
            let value = entry.value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.isEmpty, let time = track.time(for: entry),
                  let nearest = starts.min(by: { abs($0.time - time) < abs($1.time - time) }),
                  abs(nearest.time - time) <= 0.35 else { continue }
            if aligned[nearest.index]?.last != value {
                aligned[nearest.index, default: []].append(value)
            }
        }
        return aligned.isEmpty ? nil : aligned
    }

    func time(for line: Line) -> Double? {
        guard synced, let start = line.start else { return nil }
        let seconds = (start - (offset ?? 0)) / 1000
        return seconds.isFinite ? seconds : nil
    }

    func timedSegments(at index: Int) -> [TimedSegment] {
        guard synced, line.indices.contains(index),
              let cues = cueLine?.first(where: { $0.index == index }) else { return [] }
        let text = line[index].value
        guard cues.value.utf8.elementsEqual(text.utf8) else { return [] }
        let bytes = text.utf8
        let count = bytes.count
        var previousEnd = 0
        var segments: [TimedSegment] = []
        for cue in cues.cue {
            guard cue.byteStart >= previousEnd, cue.byteEnd >= cue.byteStart, cue.byteEnd < count,
                  let startIndex = String.Index(bytes.index(bytes.startIndex, offsetBy: cue.byteStart), within: text),
                  let endIndex = String.Index(bytes.index(bytes.startIndex, offsetBy: cue.byteEnd + 1), within: text)
            else { return [] }
            let start = (cue.start - (offset ?? 0)) / 1000
            let end = (cue.end - (offset ?? 0)) / 1000
            guard start.isFinite, end.isFinite, end >= start else { return [] }
            segments.append(TimedSegment(range: startIndex..<endIndex, start: start, end: end))
            previousEnd = cue.byteEnd + 1
        }
        return segments
    }

    func instrumentalRange(after index: Int) -> Range<Double>? {
        guard line.indices.contains(index), let lineStart = time(for: line[index]) else { return nil }
        let blank = line[index].value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let start: Double
        if blank {
            start = lineStart
        } else {
            guard let end = cueLine?.first(where: { $0.index == index })?.end else { return nil }
            start = (end - (offset ?? 0)) / 1000
            guard start.isFinite, start > lineStart else { return nil }
        }
        guard let next = line.lazy.compactMap({ entry -> Double? in
            guard !entry.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  let time = time(for: entry), time > lineStart else { return nil }
            return time
        }).min(), next > start, blank || next - start >= 4 else { return nil }
        return start..<next
    }

    func activeLine(at position: Double, skipsBlankLines: Bool = false, coalescesBlankLines: Bool = false) -> Int? {
        var latestTime = -Double.infinity
        var active: Int?
        for (index, entry) in line.enumerated() {
            guard let time = time(for: entry), time <= position, time >= latestTime else { continue }
            if skipsBlankLines && entry.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { continue }
            latestTime = time
            active = index
        }
        guard coalescesBlankLines, var index = active,
              line[index].value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return active }
        while index > 0,
              line[index - 1].value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let previous = time(for: line[index - 1]), let current = time(for: line[index]),
              previous <= current {
            index -= 1
        }
        return index != active && instrumentalRange(after: index)?.contains(position) == true ? index : active
    }
}

private struct Envelope: Decodable {
    let response: Response

    enum CodingKeys: String, CodingKey {
        case response = "subsonic-response"
    }

    struct Response: Decodable {
        struct APIError: Decodable {
            let message: String?
        }

        struct SongList: Decodable {
            let song: [Song]?
        }

        struct Genres: Decodable {
            let genre: [MusicGenre]?
        }

        struct AlbumList: Decodable {
            let album: [Album]?
        }

        struct LyricsList: Decodable {
            let structuredLyrics: [Lyrics]?
        }

        struct ArtistIndex: Decodable {
            struct Group: Decodable {
                let artist: [Artist]?
            }

            let index: [Group]?
        }

        struct ArtistInfo: Decodable {
            let similarArtist: [Artist]?
        }

        struct PlaylistList: Decodable {
            let playlist: [MusicPlaylist]?
        }

        struct RadioList: Decodable {
            let internetRadioStation: [RadioStation]?
        }

        let internetRadioStations: RadioList?
        let artists: ArtistIndex?
        let artistInfo2: ArtistInfo?
        let artist: Artist?
        let playlists: PlaylistList?
        let playlist: MusicPlaylist?
        let starred2: SearchResults?
        let status: String
        let error: APIError?
        let albumList2: AlbumList?
        let genres: Genres?
        let songsByGenre: SongList?
        let album: Album?
        let song: Song?
        let searchResult3: SearchResults?
        let similarSongs2: SongList?
        let randomSongs: SongList?
        let lyricsList: LyricsList?
    }
}

struct PulseError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

struct Navidrome: Sendable {
    static let defaultServer = ""
    let sessionID = UUID()

    let server: URL
    let username: String
    private let password: String?
    var hasCredentials: Bool { password != nil }

    init(address: String, username: String, password: String?) throws {
        guard let components = URLComponents(string: address.trimmingCharacters(in: .whitespacesAndNewlines)),
              components.scheme?.lowercased() == "https",
              let host = components.host, !host.isEmpty,
              components.user == nil, components.password == nil,
              components.query == nil, components.fragment == nil,
              let url = components.url else {
            throw PulseError(message: "请输入有效的 HTTPS 服务器地址。")
        }
        self.server = url
        self.username = username
        self.password = password
    }

    func ping() async throws {
        _ = try await request("ping")
    }

    func albums(offset: Int) async throws -> [Album] {
        try await request("getAlbumList2", ["type": "newest", "size": "40", "offset": String(offset)])
            .albumList2?.album ?? []
    }

    func catalogAlbums(offset: Int, count: Int) async throws -> [Album] {
        try await request("getAlbumList2", [
            "type": "alphabeticalByName", "size": String(count), "offset": String(offset)
        ]).albumList2?.album ?? []
    }

    func setAlbumFavorite(_ id: String, favorite: Bool) async throws {
        _ = try await request(favorite ? "star" : "unstar", ["albumId": id])
    }

    func frequentAlbums() async throws -> [Album] {
        try await request("getAlbumList2", ["type": "frequent", "size": "12"]).albumList2?.album ?? []
    }

    func recentAlbums(offset: Int = 0, count: Int = 12) async throws -> [Album] {
        try await request("getAlbumList2", ["type": "recent", "size": String(count), "offset": String(offset)])
            .albumList2?.album ?? []
    }

    func album(id: String, timeout: TimeInterval = 20) async throws -> Album {
        guard let album = try await request("getAlbum", ["id": id], timeout: timeout).album else {
            throw PulseError(message: "服务器没有返回该专辑。")
        }
        return album
    }

    func genres() async throws -> [MusicGenre] {
        try await request("getGenres").genres?.genre ?? []
    }

    func albums(in genre: MusicGenre, offset: Int, count: Int) async throws -> [Album] {
        try await request("getAlbumList2", [
            "type": "byGenre", "genre": genre.value, "size": String(count), "offset": String(offset)
        ]).albumList2?.album ?? []
    }

    func songs(in genre: MusicGenre) async throws -> [Song] {
        let pageSize = 100
        var offset = 0
        var songs: [Song] = []
        var seen = Set<String>()
        while true {
            let page = try await request("getSongsByGenre", [
                "genre": genre.value, "count": String(pageSize), "offset": String(offset)
            ]).songsByGenre?.song ?? []
            try Task.checkCancellation()
            let additions = page.filter { seen.insert($0.id).inserted }
            songs += additions
            guard page.count == pageSize, !additions.isEmpty else { return songs }
            offset += page.count
        }
    }

    static let searchArtistLimit = 12
    static let searchAlbumLimit = 24
    static let searchSongLimit = 50

    func search(_ query: String) async throws -> SearchResults {
        try await request("search3", ["query": query, "artistCount": String(Self.searchArtistLimit), "albumCount": String(Self.searchAlbumLimit), "songCount": String(Self.searchSongLimit)])
            .searchResult3 ?? SearchResults(artist: [], album: [], song: [])
    }

    func searchArtists(_ query: String, offset: Int) async throws -> [Artist] {
        try await request("search3", [
            "query": query, "artistCount": String(Self.searchArtistLimit), "artistOffset": String(offset),
            "albumCount": "0", "songCount": "0"
        ]).searchResult3?.artist ?? []
    }

    func searchAlbums(_ query: String, offset: Int) async throws -> [Album] {
        try await request("search3", [
            "query": query, "artistCount": "0", "albumCount": String(Self.searchAlbumLimit),
            "albumOffset": String(offset), "songCount": "0"
        ]).searchResult3?.album ?? []
    }

    func artists() async throws -> [Artist] {
        try await request("getArtists").artists?.index?.flatMap { $0.artist ?? [] } ?? []
    }

    func similarArtists(to id: String) async throws -> [Artist] {
        try await request("getArtistInfo2", ["id": id, "count": "6", "includeNotPresent": "false"])
            .artistInfo2?.similarArtist ?? []
    }

    func artist(id: String) async throws -> Artist {
        guard let artist = try await request("getArtist", ["id": id]).artist else {
            throw PulseError(message: "服务器没有返回该艺人。")
        }
        return artist
    }

    func playlists() async throws -> [MusicPlaylist] {
        try await request("getPlaylists").playlists?.playlist ?? []
    }

    func editablePlaylists() async throws -> [MusicPlaylist] {
        try await playlists().filter { $0.owner == nil || $0.owner == username }
    }

    struct PlaylistMatches: Sendable {
        let playlists: [MusicPlaylist]
        let unreadableCount: Int
    }

    func playlists(containing songID: String, excluding excludedID: String? = nil) async throws -> PlaylistMatches {
        let candidates = try await playlists().filter { $0.songCount != 0 && $0.id != excludedID }
        var matches: [String: MusicPlaylist] = [:]
        var unreadableCount = 0
        for offset in stride(from: 0, to: candidates.count, by: 6) {
            try Task.checkCancellation()
            let batch = candidates[offset..<min(offset + 6, candidates.count)]
            try await withThrowingTaskGroup(of: (id: String, playlist: MusicPlaylist?).self) { group in
                for summary in batch {
                    group.addTask {
                        do {
                            return (summary.id, try await playlist(id: summary.id))
                        } catch {
                            try Task.checkCancellation()
                            return (summary.id, nil)
                        }
                    }
                }
                for try await result in group {
                    if let playlist = result.playlist {
                        if playlist.entry?.contains(where: { $0.id == songID }) == true {
                            matches[result.id] = playlist
                        }
                    } else {
                        unreadableCount += 1
                    }
                }
            }
        }
        return PlaylistMatches(playlists: candidates.compactMap { matches[$0.id] },
                               unreadableCount: unreadableCount)
    }

    func playlist(id: String) async throws -> MusicPlaylist {
        guard let playlist = try await request("getPlaylist", ["id": id]).playlist else {
            throw PulseError(message: "服务器没有返回该播放列表。")
        }
        OfflineAudio.savePlaylistSnapshot(playlist, using: self)
        return playlist
    }

    func favoriteSongs() async throws -> [Song] {
        try await request("getStarred2").starred2?.song ?? []
    }

    func setArtistFavorite(_ id: String, favorite: Bool) async throws {
        _ = try await request(favorite ? "star" : "unstar", ["artistId": id])
    }

    func setSongRating(id: String, rating: Int) async throws {
        _ = try await request("setRating", ["id": id, "rating": String(rating)])
    }

    func setFavorite(_ id: String, favorite: Bool) async throws {
        _ = try await request(favorite ? "star" : "unstar", ["id": id])
    }

    func createPlaylist(name: String, songs: [Song]) async throws -> MusicPlaylist? {
        let items = [URLQueryItem(name: "name", value: name)]
            + songs.map { URLQueryItem(name: "songId", value: $0.id) }
        return try await submitPlaylistForm("createPlaylist", items: items).playlist
    }

    func updatePlaylistInfo(id: String, name: String?, comment: String?, isPublic: Bool?) async throws {
        guard name != nil || comment != nil || isPublic != nil else { return }
        var parameters = ["playlistId": id]
        parameters["name"] = name
        parameters["comment"] = comment
        parameters["public"] = isPublic.map(String.init)
        _ = try await request("updatePlaylist", parameters)
    }

    func uploadPlaylistArtwork(id: String, data: Data, isPNG: Bool) async throws {
        try await changePlaylistArtwork(id: id, data: data, isPNG: isPNG)
    }

    func resetPlaylistArtwork(id: String) async throws {
        try await changePlaylistArtwork(id: id, data: nil, isPNG: false)
    }

    private func changePlaylistArtwork(id: String, data: Data?, isPNG: Bool) async throws {
        struct LoginResponse: Decodable { let token: String }
        let delegate = NativeRequestDelegate()
        var login = URLRequest(url: server.appending(path: "auth/login"), timeoutInterval: 20)
        login.httpMethod = "POST"
        login.setValue("application/json", forHTTPHeaderField: "Content-Type")
        login.httpBody = try JSONEncoder().encode(["username": username, "password": password])
        let (body, loginResponse) = try await URLSession.shared.data(for: login, delegate: delegate)
        guard let status = (loginResponse as? HTTPURLResponse)?.statusCode, (200..<300).contains(status),
              let authorization = try? JSONDecoder().decode(LoginResponse.self, from: body),
              !authorization.token.isEmpty else {
            throw PulseError(message: "无法登录 Navidrome 的封面编辑接口。")
        }

        var request = URLRequest(url: server.appending(path: "api/playlist").appending(component: id).appending(path: "image"),
                                timeoutInterval: 30)
        request.setValue("Bearer \(authorization.token)", forHTTPHeaderField: "X-ND-Authorization")
        let response: URLResponse
        if let data {
            let boundary = UUID().uuidString
            let filename = isPNG ? "cover.png" : "cover.jpg"
            let mimeType = isPNG ? "image/png" : "image/jpeg"
            var form = Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"image\"; filename=\"\(filename)\"\r\nContent-Type: \(mimeType)\r\n\r\n".utf8)
            form.append(data)
            form.append(contentsOf: "\r\n--\(boundary)--\r\n".utf8)
            request.httpMethod = "POST"
            request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
            (_, response) = try await URLSession.shared.upload(for: request, from: form, delegate: delegate)
        } else {
            request.httpMethod = "DELETE"
            (_, response) = try await URLSession.shared.data(for: request, delegate: delegate)
        }
        guard let artworkStatus = (response as? HTTPURLResponse)?.statusCode, (200..<300).contains(artworkStatus) else {
            let status = (response as? HTTPURLResponse)?.statusCode
            let action = data == nil ? "移除" : "上传"
            throw PulseError(message: status == 403 ? "服务器未授权为此播放列表\(action)封面。" :
                "封面\(action)失败（HTTP \(status.map(String.init) ?? "未知")）。")
        }
    }

    func addToPlaylist(id: String, songIDs: [String]) async throws {
        guard !songIDs.isEmpty else { return }
        let items = [URLQueryItem(name: "playlistId", value: id)]
            + songIDs.map { URLQueryItem(name: "songIdToAdd", value: $0) }
        _ = try await submitPlaylistForm("updatePlaylist", items: items)
    }

    func replacePlaylistTracks(id: String, songs: [Song]) async throws {
        let items = [URLQueryItem(name: "playlistId", value: id)]
            + songs.map { URLQueryItem(name: "songId", value: $0.id) }
        _ = try await submitPlaylistForm("createPlaylist", items: items)
    }

    func removePlaylistTracks(id: String, indices: [Int]) async throws {
        guard !indices.isEmpty else { return }
        let items = [URLQueryItem(name: "playlistId", value: id)]
            + indices.map { URLQueryItem(name: "songIndexToRemove", value: String($0)) }
        _ = try await submitPlaylistForm("updatePlaylist", items: items)
    }

    private func submitPlaylistForm(_ method: String, items: [URLQueryItem]) async throws -> Envelope.Response {
        guard let url = endpoint(method, [:]) else { throw credentialsUnavailable }
        var request = URLRequest(url: url, timeoutInterval: 20)
        var form = URLComponents()
        form.queryItems = items
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = form.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B").data(using: .utf8)
        return try await response(for: request)
    }

    func deletePlaylist(id: String) async throws {
        _ = try await request("deletePlaylist", ["id": id])
        let remaining: [MusicPlaylist]
        do {
            guard let catalog = try await request("getPlaylists").playlists else {
                throw PulseError(message: "服务器没有返回播放列表目录。")
            }
            remaining = catalog.playlist ?? []
        } catch {
            throw PulseError(message: "已提交删除，但无法确认服务器上的结果。\(error.localizedDescription)")
        }
        guard !remaining.contains(where: { $0.id == id }) else {
            throw PulseError(message: "服务器仍显示该播放列表，请稍后再试。")
        }
        OfflineAudio.removePlaylistSnapshot(id: id, using: self)
    }

    func radioStations() async throws -> [RadioStation] {
        try await request("getInternetRadioStations").internetRadioStations?.internetRadioStation ?? []
    }

    func discoveryAlbums() async throws -> [Album] {
        try await request("getAlbumList2", ["type": "random", "size": "20"]).albumList2?.album ?? []
    }

    func discoverySongs(offset: Int) async throws -> (songs: [Song], nextOffset: Int?) {
        let limit = 12
        let albumCount = 8
        let newest = try await request("getAlbumList2", [
            "type": "newest", "size": String(albumCount), "offset": String(offset)
        ]).albumList2?.album ?? []
        let page = newest.prefix(albumCount)
        let nextOffset = page.count == albumCount ? offset + page.count : nil
        var seenAlbums = Set<String>()
        let picks = page.filter { seenAlbums.insert($0.id).inserted }
        let (albums, detailError) = await withTaskGroup(of: (Int, Result<[Song], Error>).self) { group in
            for (index, pick) in picks.enumerated() {
                group.addTask {
                    if let songs = pick.song, !songs.isEmpty { return (index, .success(songs)) }
                    do {
                        return (index, .success(try await album(id: pick.id).song ?? []))
                    } catch {
                        return (index, .failure(error))
                    }
                }
            }
            var ordered = Array(repeating: [Song](), count: picks.count)
            var firstError: Error?
            for await (index, result) in group {
                switch result {
                case .success(let songs): ordered[index] = songs
                case .failure(let error): if firstError == nil { firstError = error }
                }
            }
            return (ordered, firstError)
        }
        try Task.checkCancellation()
        var seenSongs = Set<String>()
        var songs: [Song] = []
        for index in 0..<(albums.map(\.count).max() ?? 0) {
            for tracks in albums where tracks.indices.contains(index) {
                let song = tracks[index]
                if seenSongs.insert(song.id).inserted { songs.append(song) }
                if songs.count == limit { return (songs, nextOffset) }
            }
        }
        if songs.isEmpty, let detailError { throw detailError }
        return (songs, nextOffset)
    }

    func submitCompletedPlay(songID: String) async throws {
        _ = try await request("scrobble", ["id": songID, "submission": "true"])
    }

    func song(id: String) async throws -> Song {
        guard let song = try await request("getSong", ["id": id]).song else {
            throw PulseError(message: "服务器没有返回这首歌曲。")
        }
        return song
    }

    func songs(offset: Int, count: Int, query: String = "") async throws -> [Song] {
        try await request("search3", [
            "query": query, "artistCount": "0", "albumCount": "0",
            "songCount": String(count), "songOffset": String(offset)
        ]).searchResult3?.song ?? []
    }

    func randomSongs(count: Int, genre: String? = nil) async throws -> [Song] {
        var parameters = ["size": String(count)]
        parameters["genre"] = genre
        return try await request("getRandomSongs", parameters).randomSongs?.song ?? []
    }

    func autoplaySongs(after song: Song, excluding excluded: Set<String>) async throws -> [Song] {
        let count = "30"
        let related = try? await request("getSimilarSongs2", ["id": song.id, "count": count])
        try Task.checkCancellation()
        var seen = excluded
        var candidates = (related?.similarSongs2?.song ?? []).filter { seen.insert($0.id).inserted }
        if candidates.count < 8, let genre = song.genre, !genre.isEmpty {
            let sameGenre = try? await randomSongs(count: 30, genre: genre)
            try Task.checkCancellation()
            candidates += (sameGenre ?? []).filter { seen.insert($0.id).inserted }
        }
        if candidates.isEmpty {
            let random = try await randomSongs(count: 30)
            candidates = random.filter { seen.insert($0.id).inserted }
        }
        return candidates
    }

    func customLyricsKey(songID: String) -> String {
        let account = Data(username.utf8).base64EncodedString()
        let host = Data(server.absoluteString.utf8).base64EncodedString()
        return "customLyrics.\(host).\(account).\(songID)"
    }

    func customLyrics(songID: String) -> String? {
        UserDefaults.standard.string(forKey: customLyricsKey(songID: songID))
    }

    func displayLyrics(songID: String, offline: Bool) async throws -> Lyrics? {
        if let text = customLyrics(songID: songID) {
            let lines = text.components(separatedBy: "\n").map { Lyrics.Line(start: nil, value: $0) }
            return Lyrics(synced: false, offset: nil, line: lines)
        }
        return try await lyrics(songID: songID, offline: offline)
    }

    func lyrics(songID: String, offline: Bool = false, timeout: TimeInterval = 20) async throws -> Lyrics? {
        let cached = OfflineAudio.savedLyrics(songID: songID, using: self)
        if offline { return cached }
        do {
            let tracks = try await request("getLyricsBySongId", ["id": songID, "enhanced": "true"], timeout: timeout)
                .lyricsList?.structuredLyrics ?? []
            try Task.checkCancellation()
            var selected = Lyrics.preferredTrack(in: tracks)
            selected?.attachSupplementalTracks(from: tracks)
            OfflineAudio.saveLyrics(selected, songID: songID, using: self)
            return selected
        } catch {
            try Task.checkCancellation()
            if let cached { return cached }
            throw error
        }
    }

    func artwork(id: String, size: Int) -> URL? {
        endpoint("getCoverArt", ["id": id, "size": String(size)])
    }

    func stream(_ song: Song, transcoded: Bool, maxBitRate: Int? = nil) -> URL? {
        var parameters = ["id": song.id, "format": transcoded ? "mp3" : "raw"]
        if transcoded, let maxBitRate { parameters["maxBitRate"] = String(maxBitRate) }
        return endpoint("stream", parameters)
    }

    func downloadURL(for song: Song) -> URL? {
        endpoint("download", ["id": song.id])
    }

    private func request(_ method: String, _ parameters: [String: String] = [:],
                         timeout: TimeInterval = 20) async throws -> Envelope.Response {
        guard let url = endpoint(method, parameters) else { throw credentialsUnavailable }
        return try await response(for: URLRequest(url: url, timeoutInterval: timeout))
    }

    private func response(for request: URLRequest) async throws -> Envelope.Response {
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            throw PulseError(message: "服务器请求失败（HTTP \(status)）。")
        }
        let result = try JSONDecoder().decode(Envelope.self, from: data).response
        guard result.status == "ok" else {
            throw PulseError(message: result.error?.message ?? "Navidrome 请求失败。")
        }
        return result
    }

    private var credentialsUnavailable: PulseError {
        PulseError(message: "请重新连接 Navidrome 以使用在线功能。")
    }

    private func endpoint(_ method: String, _ parameters: [String: String]) -> URL? {
        guard let password else { return nil }
        let salt = UUID().uuidString.replacingOccurrences(of: "-", with: "")
        let token = Insecure.MD5.hash(data: Data((password + salt).utf8))
            .map { String(format: "%02x", $0) }.joined()
        let items = [
            URLQueryItem(name: "u", value: username),
            URLQueryItem(name: "t", value: token),
            URLQueryItem(name: "s", value: salt),
            URLQueryItem(name: "v", value: "1.16.1"),
            URLQueryItem(name: "c", value: "Pulse"),
            URLQueryItem(name: "f", value: "json")
        ] + parameters.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        let route = server.appending(path: "rest/\(method).view")
        var components = URLComponents(url: route, resolvingAgainstBaseURL: false)!
        components.queryItems = items
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return components.url!
    }
}

private final class NativeRequestDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? { nil }
}

actor Credentials {
    static let shared = Credentials()
    private let identity: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "top.rmfish.pulse.navidrome",
        kSecAttrAccount as String: "connection"
    ]

    func readWithoutPrompt() throws -> String? {
        // The file-based macOS keychain uses a process-wide interaction setting.
        var interactionAllowed = DarwinBoolean(true)
        try check(SecKeychainGetUserInteractionAllowed(&interactionAllowed))
        try check(SecKeychainSetUserInteractionAllowed(false))
        defer { SecKeychainSetUserInteractionAllowed(interactionAllowed.boolValue) }
        var query = identity
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        if status == errSecInteractionNotAllowed || status == errSecAuthFailed {
            throw PulseError(message: "无法自动读取已保存的密码，请重新连接 Navidrome。")
        }
        try check(status)
        guard let data = result as? Data, let password = String(data: data, encoding: .utf8) else {
            throw PulseError(message: "无法读取钥匙串中的密码。")
        }
        return password
    }

    func save(_ password: String) throws {
        let value = [kSecValueData as String: Data(password.utf8)]
        let status = SecItemAdd(identity.merging(value) { _, new in new } as CFDictionary, nil)
        if status == errSecDuplicateItem {
            try check(SecItemUpdate(identity as CFDictionary, value as CFDictionary))
        } else {
            try check(status)
        }
    }

    func clear() throws {
        let status = SecItemDelete(identity as CFDictionary)
        if status != errSecItemNotFound { try check(status) }
    }

    private func check(_ status: OSStatus) throws {
        guard status == errSecSuccess else {
            throw PulseError(message: "钥匙串访问失败（\(status)）。")
        }
    }
}
