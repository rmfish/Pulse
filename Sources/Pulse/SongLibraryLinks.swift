import SwiftUI

enum SongLibraryLocation: String, CaseIterable {
    case artist = "艺人"
    case album = "专辑"
    case playlist = "播放列表"

    func id(in song: Song) -> String? {
        let value: String?
        switch self {
        case .artist: value = song.artistId
        case .album: value = song.albumId
        case .playlist: return nil
        }
        return value.flatMap { $0.isEmpty ? nil : $0 }
    }

    func isAvailable(for song: Song) -> Bool {
        if self == .playlist { return true }
        let name = self == .artist ? song.artist : song.album
        return id(in: song) != nil || name?.isEmpty == false
    }
}

struct SongLocationRequest: Identifiable {
    let id = UUID()
    let song: Song
    let location: SongLibraryLocation
    var albumTrack: QueueEntry.AlbumTrack? = nil
    var playlistTrack: QueueEntry.PlaylistTrack? = nil
}

struct SongLibraryLinks: View {
    @Environment(\.showPlaybackSongLocation) private var showLocationRequest
    let song: Song?
    let action: ((Song, SongLibraryLocation) -> Void)?
    var albumTrack: QueueEntry.AlbumTrack? = nil
    var playlistTrack: QueueEntry.PlaylistTrack? = nil
    var locationRequest: ((SongLocationRequest) -> Void)? = nil

    var body: some View {
        ForEach(SongLibraryLocation.allCases, id: \.self) { location in
            let hasOrigin = location == .album && albumTrack != nil || location == .playlist && playlistTrack != nil
            let originAction = hasOrigin ? locationRequest ?? showLocationRequest : nil
            Button(location == .playlist ? "在播放列表中显示…" : "在资料库中显示\(location.rawValue)") {
                guard let song else { return }
                if let originAction {
                    originAction(SongLocationRequest(song: song, location: location,
                                                     albumTrack: albumTrack, playlistTrack: playlistTrack))
                } else {
                    action?(song, location)
                }
            }
            .disabled(song == nil || (originAction == nil &&
                (action == nil || song.map { location.isAvailable(for: $0) } != true)))
        }
    }
}

struct SongLibrarySelection {
    let song: Song
    let action: ((Song, SongLibraryLocation) -> Void)?
    var albumTrack: QueueEntry.AlbumTrack? = nil
    var playlistTrack: QueueEntry.PlaylistTrack? = nil
    var locationRequest: ((SongLocationRequest) -> Void)? = nil
}

private struct SongLibrarySelectionKey: FocusedValueKey {
    typealias Value = SongLibrarySelection
}

extension FocusedValues {
    var songLibrarySelection: SongLibrarySelection? {
        get { self[SongLibrarySelectionKey.self] }
        set { self[SongLibrarySelectionKey.self] = newValue }
    }
}

private struct SongLibraryActionKey: EnvironmentKey {
    static var defaultValue: ((Song, SongLibraryLocation) -> Void)? { nil }
}

private struct PlaybackSongLocationKey: EnvironmentKey {
    static var defaultValue: ((SongLocationRequest) -> Void)? { nil }
}

extension EnvironmentValues {
    var showSongInLibrary: ((Song, SongLibraryLocation) -> Void)? {
        get { self[SongLibraryActionKey.self] }
        set { self[SongLibraryActionKey.self] = newValue }
    }

    var showPlaybackSongLocation: ((SongLocationRequest) -> Void)? {
        get { self[PlaybackSongLocationKey.self] }
        set { self[PlaybackSongLocationKey.self] = newValue }
    }
}

struct SongPinActions {
    let isPinned: (Song) -> Bool
    let toggle: (Song) -> Void

    func title(for song: Song) -> String {
        isPinned(song) ? "取消置顶歌曲" : "置顶歌曲"
    }
}

struct SongPinButton: View {
    let song: Song
    @Environment(\.songPinActions) private var actions

    var body: some View {
        if let actions {
            Button(actions.title(for: song), systemImage: actions.isPinned(song) ? "pin.slash" : "pin") {
                actions.toggle(song)
            }
        }
    }
}

private struct SongPinActionsKey: EnvironmentKey {
    static var defaultValue: SongPinActions? { nil }
}

extension EnvironmentValues {
    var songPinActions: SongPinActions? {
        get { self[SongPinActionsKey.self] }
        set { self[SongPinActionsKey.self] = newValue }
    }
}
