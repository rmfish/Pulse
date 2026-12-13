import SwiftUI
import UniformTypeIdentifiers

private struct ExportLibraryKey: FocusedValueKey {
    typealias Value = () -> Void
}

private struct ExportPlaylistKey: FocusedValueKey {
    typealias Value = () -> Void
}

extension FocusedValues {
    var exportLibrary: (() -> Void)? {
        get { self[ExportLibraryKey.self] }
        set { self[ExportLibraryKey.self] = newValue }
    }

    var exportPlaylist: (() -> Void)? {
        get { self[ExportPlaylistKey.self] }
        set { self[ExportPlaylistKey.self] = newValue }
    }
}

struct PlaylistExport: FileDocument {
    static var readableContentTypes: [UTType] { [.xml] }
    let data: Data

    init(playlist: MusicPlaylist) throws {
        try self.init(librarySongs: nil, playlists: [playlist])
    }

    init(librarySongs: [Song]?, playlists: [MusicPlaylist]) throws {
        var tracks: [String: [String: Any]] = [:]
        var trackIDs: [String: Int] = [:]
        func addTrack(_ song: Song) -> [String: Int] {
            if let trackID = trackIDs[song.id] { return ["Track ID": trackID] }
            let trackID = trackIDs.count + 1
            trackIDs[song.id] = trackID
            var track: [String: Any] = [
                "Track ID": trackID, "Name": song.title, "Navidrome ID": song.id
            ]
            track["Artist"] = song.artist
            track["Album"] = song.album
            track["Genre"] = song.genre
            track["Track Number"] = song.track
            track["Disc Number"] = song.discNumber
            track["Year"] = song.year
            track["Total Time"] = song.duration.flatMap { duration in
                guard duration >= 0, duration <= Int.max / 1000 else { return nil }
                return duration * 1000
            }
            tracks[String(trackID)] = track
            return ["Track ID": trackID]
        }
        var lists: [[String: Any]] = []
        if let librarySongs {
            lists.append([
                "Name": "资料库", "Playlist ID": 1, "Master": true,
                "Playlist Items": librarySongs.map(addTrack)
            ])
        }
        for playlist in playlists {
            var list: [String: Any] = [
                "Name": playlist.name, "Playlist ID": lists.count + 1,
                "Playlist Items": (playlist.entry ?? []).map(addTrack)
            ]
            list["Description"] = playlist.comment
            lists.append(list)
        }
        let document: [String: Any] = [
            "Major Version": 1, "Minor Version": 1,
            "Tracks": tracks, "Playlists": lists
        ]
        data = try PropertyListSerialization.data(fromPropertyList: document, format: .xml, options: 0)
    }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else {
            throw CocoaError(.fileReadCorruptFile)
        }
        self.data = data
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

extension Navidrome {
    func libraryExport() async throws -> PlaylistExport {
        async let librarySongs = exportSongs()
        async let playlists = exportPlaylists()
        let (songs, lists) = try await (librarySongs, playlists)
        try Task.checkCancellation()
        return try PlaylistExport(librarySongs: songs, playlists: lists)
    }

    private func exportSongs() async throws -> [Song] {
        let pageSize = 250
        var offset = 0
        var result: [Song] = []
        var seen = Set<String>()
        while true {
            let page = try await songs(offset: offset, count: pageSize)
            try Task.checkCancellation()
            let added = page.filter { seen.insert($0.id).inserted }
            result += added
            if page.count < pageSize { return result }
            guard !added.isEmpty else {
                throw PulseError(message: "服务器重复返回同一批歌曲，无法完整导出资料库。")
            }
            offset += page.count
        }
    }

    private func exportPlaylists() async throws -> [MusicPlaylist] {
        let summaries = try await playlists()
        var result: [MusicPlaylist] = []
        for summary in summaries {
            try Task.checkCancellation()
            result.append(try await playlist(id: summary.id))
        }
        return result
    }
}
