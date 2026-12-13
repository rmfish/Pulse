import SwiftUI
import UniformTypeIdentifiers

struct QueueDrop: Codable, Transferable, Sendable {
    enum Item: Codable, Sendable {
        case song(Song)
        case songs([Song])
        case album(String)
    }

    let session: UUID
    let item: Item
    var playlistTracks: [QueueEntry.PlaylistTrack]? = nil
    var albumTrack: QueueEntry.AlbumTrack? = nil

    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: UTType(exportedAs: "top.rmfish.pulse.queue-item"))
    }

    static func song(_ song: Song, using client: Navidrome, albumTrack: QueueEntry.AlbumTrack? = nil) -> Self {
        Self(session: client.sessionID, item: .song(song), albumTrack: albumTrack)
    }

    static func songs(_ songs: [Song], using client: Navidrome,
                      playlistTracks: [QueueEntry.PlaylistTrack]? = nil) -> Self {
        Self(session: client.sessionID, item: .songs(songs), playlistTracks: playlistTracks)
    }

    static func album(_ album: Album, using client: Navidrome) -> Self {
        Self(session: client.sessionID, item: .album(album.id))
    }

    func songs(using client: Navidrome, downloadedOnly: Bool) async throws -> [Song] {
        guard session == client.sessionID else { return [] }
        switch item {
        case .song(let song):
            if downloadedOnly, OfflineAudio.file(for: song, using: client) == nil { return [] }
            return [song]
        case .songs(let songs):
            return downloadedOnly ? songs.filter { OfflineAudio.file(for: $0, using: client) != nil } : songs
        case .album(let id):
            if downloadedOnly {
                let albums = OfflineAudio.albums(from: OfflineAudio.downloadedSongs(using: client))
                return albums.first { $0.id == id }?.song ?? []
            }
            return try await client.album(id: id).song ?? []
        }
    }
}

struct QueueDropTarget: ViewModifier {
    let library: Library
    let playback: Playback
    @LocalState private var request: Request?
    @LocalState private var targeted = false
    @LocalState private var issue: String?

    private struct Request: Identifiable {
        let id = UUID()
        let items: [QueueDrop]
        let client: Navidrome
    }

    func body(content: Content) -> some View {
        content
            .overlay {
                if targeted, library.client != nil {
                    Capsule().strokeBorder(Color.pulse.opacity(0.8), lineWidth: 2)
                        .allowsHitTesting(false)
                }
            }
            .dropDestination(for: QueueDrop.self) { items, _ in
                guard request == nil, let client = library.client else { return false }
                let matching = items.filter { $0.session == client.sessionID }
                guard !matching.isEmpty else { return false }
                request = Request(items: matching, client: client)
                return true
            } isTargeted: {
                targeted = $0
            }
            .task(id: request?.id) {
                guard let request else { return }
                defer { self.request = nil }
                do {
                    let downloadsOnly = library.downloadedMusicOnly
                    var songs: [Song] = []
                    var origins: [QueueEntry.AlbumTrack?] = []
                    var playlistOrigins: [QueueEntry.PlaylistTrack?] = []
                    for item in request.items {
                        // Filter playlist songs after pairing them with their original occurrences.
                        let entries = try await item.songs(using: request.client,
                                                           downloadedOnly: downloadsOnly && item.playlistTracks == nil)
                        songs.append(contentsOf: entries)
                        if case .song = item.item, entries.count == 1 {
                            origins.append(item.albumTrack)
                        } else if !downloadsOnly, case .album(let id) = item.item {
                            origins.append(contentsOf: QueueEntry.AlbumTrack.origins(albumID: id, songs: entries))
                        } else {
                            origins.append(contentsOf: repeatElement(nil, count: entries.count))
                        }
                        if let tracks = item.playlistTracks, tracks.count == entries.count {
                            playlistOrigins.append(contentsOf: tracks.map(Optional.some))
                        } else {
                            playlistOrigins.append(contentsOf: repeatElement(nil, count: entries.count))
                        }
                    }
                    try Task.checkCancellation()
                    guard library.client?.sessionID == request.client.sessionID,
                          library.downloadedMusicOnly == downloadsOnly else { return }
                    let indices = library.scopedSongIndices(songs, using: request.client)
                    guard !indices.isEmpty else {
                        issue = library.downloadedMusicOnly ? "没有可加入的已下载曲目。" : "没有可加入的曲目。"
                        return
                    }
                    playback.enqueue(indices.map { songs[$0] }, next: false, using: request.client,
                                     albumTracks: indices.map { origins[$0] },
                                     playlistTracks: indices.map { playlistOrigins[$0] })
                } catch {
                    if !Task.isCancelled { issue = error.localizedDescription }
                }
            }
            .alert("无法加入待播清单", isPresented: Binding(get: { issue != nil }, set: { if !$0 { issue = nil } })) {
                Button("好", role: .cancel) {}
            } message: {
                Text(issue ?? "")
            }
    }
}
