import AppKit
import Foundation
import MediaPlayer
import Observation

@MainActor
final class SystemPlaybackControls {
    private enum Action: Sendable {
        case play, pause, toggle, next, previous, seek(Double)
    }

    private struct State: Equatable {
        let itemID: UUID
        let title: String
        let artist: String?
        let album: String?
        let duration: Double?
        let live: Bool
        let rate: Double
        let next: Bool
        let previous: Bool
    }

    private weak var playback: Playback?
    private let center = MPRemoteCommandCenter.shared()
    private var lastState: State?
    private var publishedPosition = 0.0
    private var publishedAt = ProcessInfo.processInfo.systemUptime
    private var artworkKey: String?
    private var artwork: MPMediaItemArtwork?
    private var artworkTask: Task<Void, Never>?

    init(playback: Playback) {
        self.playback = playback
        center.playCommand.addTarget(handler: handler(.play))
        center.pauseCommand.addTarget(handler: handler(.pause))
        center.togglePlayPauseCommand.addTarget(handler: handler(.toggle))
        center.nextTrackCommand.addTarget(handler: handler(.next))
        center.previousTrackCommand.addTarget(handler: handler(.previous))
        center.changePlaybackPositionCommand.addTarget(handler: seekHandler())
        observePlayback()
    }

    private nonisolated func handler(_ action: Action) -> (MPRemoteCommandEvent) -> MPRemoteCommandHandlerStatus {
        { [weak self] _ in
            guard let self else { return .noSuchContent }
            Task { @MainActor in self.perform(action) }
            return .success
        }
    }

    private nonisolated func seekHandler() -> (MPRemoteCommandEvent) -> MPRemoteCommandHandlerStatus {
        { [weak self] event in
            guard let self, let event = event as? MPChangePlaybackPositionCommandEvent,
                  event.positionTime.isFinite else { return .commandFailed }
            let time = event.positionTime
            Task { @MainActor in self.perform(.seek(time)) }
            return .success
        }
    }

    private func perform(_ action: Action) {
        guard let playback, playback.current != nil else { return }
        switch action {
        case .play:
            if !playback.playing && !playback.waiting { playback.toggle() }
        case .pause:
            if playback.playing || playback.waiting { playback.toggle() }
        case .toggle:
            playback.toggle()
        case .next:
            if playback.canAdvance { playback.next() }
        case .previous:
            if !playback.isRadio { playback.previous() }
        case .seek(let time):
            playback.seek(time)
        }
    }

    private func observePlayback() {
        withObservationTracking {
            publish()
        } onChange: { [weak self] in
            Task { @MainActor in self?.observePlayback() }
        }
    }

    private func publish(force: Bool = false) {
        guard let playback else { return }
        let song = playback.current
        updateArtwork(id: song?.coverArt, client: playback.client)
        let isActive = playback.playing || playback.waiting
        let duration = playback.canSeek ? playback.duration : nil
        let position = playback.elapsed
        let state = song.map {
            State(itemID: playback.itemID, title: playback.displayTitle ?? $0.title,
                  artist: playback.displayArtist, album: $0.album,
                  duration: duration, live: playback.isRadio && duration == nil,
                  rate: playback.playing ? 1 : 0, next: playback.canAdvance, previous: !playback.isRadio)
        }

        if lastState != state || center.playCommand.isEnabled != (song != nil && !isActive) {
            center.playCommand.isEnabled = song != nil && !isActive
            center.pauseCommand.isEnabled = song != nil && isActive
            center.togglePlayPauseCommand.isEnabled = song != nil
            center.nextTrackCommand.isEnabled = state?.next == true
            center.previousTrackCommand.isEnabled = state?.previous == true
            center.changePlaybackPositionCommand.isEnabled = state?.duration != nil
        }

        let infoCenter = MPNowPlayingInfoCenter.default()
        guard let state else {
            if lastState != nil {
                infoCenter.nowPlayingInfo = nil
                infoCenter.playbackState = .stopped
            }
            lastState = nil
            return
        }
        let now = ProcessInfo.processInfo.systemUptime
        let projected = publishedPosition + (now - publishedAt) * state.rate
        guard force || state != lastState || abs(projected - position) > 1.5 else { return }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: state.title,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
            MPNowPlayingInfoPropertyPlaybackRate: state.rate,
            MPNowPlayingInfoPropertyIsLiveStream: state.live
        ]
        info[MPMediaItemPropertyArtist] = state.artist
        info[MPMediaItemPropertyAlbumTitle] = state.album
        info[MPMediaItemPropertyArtwork] = artwork
        if let duration = state.duration {
            info[MPMediaItemPropertyPlaybackDuration] = duration
            info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = position
        }
        infoCenter.nowPlayingInfo = info
        infoCenter.playbackState = state.rate > 0 ? .playing : .paused
        lastState = state
        publishedPosition = position
        publishedAt = now
    }

    private func updateArtwork(id: String?, client: Navidrome?) {
        let key = client.flatMap { client in id.map { "\(client.sessionID)/\($0)" } }
        guard key != artworkKey else { return }
        artworkKey = key
        artworkTask?.cancel()
        artworkTask = nil
        artwork = nil
        guard let key, let client, let id else { return }
        artworkTask = Task { [weak self] in
            let image = await ArtworkImages.load(id: id, size: 448, using: client)
            guard let self, self.artworkKey == key, !Task.isCancelled,
                  let pixels = image?.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return }
            self.artwork = Self.makeArtwork(from: pixels)
            self.publish(force: true)
        }
    }

    private nonisolated static func makeArtwork(from image: CGImage) -> MPMediaItemArtwork {
        MPMediaItemArtwork(boundsSize: CGSize(width: image.width, height: image.height)) { size in
            NSImage(cgImage: image, size: size)
        }
    }
}
