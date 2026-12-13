import AppKit
import AVFoundation
import SwiftUI

struct NowPlayingView: View {
    let song: Song
    let client: Navidrome
    let playback: Playback
    @Binding var panel: PlaybackPanelKind?
    let close: () -> Void
    @Environment(Library.self) private var library
    @Environment(\.openWindow) private var openWindow
    @Environment(\.showSongInLibrary) private var showSongInLibrary
    @Environment(\.showPlaybackSongLocation) private var showPlaybackSongLocation
    @LocalState private var infoSong: Song?
    @LocalState private var favoriteIssue: String?
    @LocalState private var playlists: Result<[MusicPlaylist], Error>?
    @LocalState private var playlistRetry = 0
    @LocalState private var newPlaylistRequest: NewPlaylistRequest?
    @LocalState private var addingToPlaylist = false
    @LocalState private var playlistIssue: String?
    @LocalState private var volumeAtDragStart: Double?
    @LocalState private var panelTint = CoverBackdrop.base
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @LocalState private var lyricsResponse: (request: LyricsRequest, state: LyricsState)?
    @LocalState private var attempt = 0


    private struct LyricsRequest: Equatable {
        let session: UUID
        let songID: String
        let itemID: UUID
        let attempt: Int
        let offline: Bool
        let customRevision: Int
    }

    private enum LyricsState {
        case loading
        case ready(Lyrics)
        case unavailable
        case failed(String)
    }

    private var currentLyricsRequest: LyricsRequest? {
        panel == .lyrics && !playback.isRadio
            ? LyricsRequest(session: client.sessionID, songID: song.id, itemID: playback.itemID,
                            attempt: attempt, offline: library.restoredOffline,
                            customRevision: library.customLyricsRevision)
            : nil
    }

    private var artworkID: String? {
        let cover = song.coverArt.flatMap { $0.isEmpty ? nil : $0 }
        return playback.isRadio ? cover : cover ?? song.id
    }

    var body: some View {
        let lyricsRequest = currentLyricsRequest
        GeometryReader { geometry in
            let hasPanel = panel != nil
            let width = geometry.size.width
            let controlsWidth = hasPanel ? width / 2 : width
            let panelWidth = width - controlsWidth
            let height = geometry.size.height
            let wideProgress = min(1, max(0, (width - PulseApp.minimumMainWindowWidth) / 513))
            let coverSize = Self.coverDimension(windowWidth: width, windowHeight: height,
                                                controlsWidth: controlsWidth)
            let panelTopInset = panel == .queue
                ? min(81, max(48, height * 0.10))
                : min(85, max(48, height * 0.102))
            let panelBottomInset = min(64, max(40, height * 0.077))
            HStack(spacing: 0) {
                trackControls(coverSize: coverSize, transportOffset: hasPanel ? 2 + 4 * wideProgress : 0)
                    .offset(x: hasPanel ? -(2.5 + 2.5 * wideProgress) : 0)
                    .frame(width: controlsWidth)
                    .frame(maxHeight: .infinity)
                if hasPanel {
                    Group {
                        if panel == .queue {
                            PlaybackPanel(kind: .queue, client: client, playback: playback, immersive: true)
                        } else {
                            lyricsPanel(for: lyricsRequest)
                        }
                    }
                    .padding(.leading, panel == .queue ? 0 : 18)
                    .padding(.trailing, 54)
                    .padding(.top, panelTopInset)
                    .padding(.bottom, panelBottomInset)
                    .frame(width: panelWidth)
                }
            }
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: hasPanel)
        }
        .overlay(alignment: .topLeading) {
            HStack(spacing: 0) {
                Button(action: close) {
                    Label("返回曲库", systemImage: "xmark")
                        .frame(width: 36, height: 36)
                        .contentShape(Rectangle())
                }
                .keyboardShortcut(.cancelAction)
                Button {
                    close()
                    openWindow(id: "mini-player")
                } label: {
                    Label("打开迷你播放器", systemImage: "pip.enter")
                        .frame(width: 36, height: 36)
                        .contentShape(Rectangle())
                }
            }
            .font(.system(size: 15, weight: .medium))
            .labelStyle(.iconOnly)
            .buttonStyle(.plain)
            .glassEffect(.regular.interactive(), in: Capsule())
            .padding(.leading, 102)
            .padding(.top, 8)
        }
        .overlay(alignment: .topTrailing) {
            HStack(spacing: 8) {
                PlaybackRoutePicker(playback: playback)
                    .frame(width: 28, height: 24)
                    .help("隔空播放")
                Rectangle()
                    .fill(.white.opacity(0.18))
                    .frame(width: 1, height: 20)
                    .accessibilityHidden(true)
                Slider(value: Binding(get: { playback.volume }, set: { playback.volume = $0 }), in: 0...1,
                       onEditingChanged: volumeEditingChanged) {
                    Text("音量")
                }
                .labelsHidden()
                .reservesPlaybackKeys()
                .tint(.white)
                .frame(width: 115)
                .onDisappear { volumeEditingChanged(false) }
                let muted = playback.volume == 0
                Button(action: playback.toggleMute) {
                    Label(muted ? "取消静音" : "静音", systemImage: playback.volumeSymbol)
                        .labelStyle(.iconOnly)
                        .font(.system(size: 16, weight: .medium))
                        .frame(width: 30, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(muted ? "取消静音" : "静音")
            }
            .padding(.leading, 6)
            .padding(.trailing, 12)
            .frame(height: 36)
            .glassEffect(.regular, in: Capsule())
            .padding(8)
        }
        .overlay(alignment: .bottomTrailing) {
            HStack(spacing: 6) {
                panelButton("歌词", symbol: panel == .lyrics ? "quote.bubble.fill" : "quote.bubble",
                            selected: panel == .lyrics) {
                    panel = panel == .lyrics ? nil : .lyrics
                }
                .disabled(!playback.canSetPlaybackOrder)
                panelButton("待播清单", symbol: "list.bullet", selected: panel == .queue) {
                    panel = panel == .queue ? nil : .queue
                }
            }
            .padding(4)
            .glassEffect(.regular, in: Capsule())
            .padding(10)
        }
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
        .background {
            CoverBackdrop(client: client, id: artworkID, playback: playback) { panelTint = $0 }
        }
        .sheet(item: $infoSong) { SongInfoView(song: $0, client: client) }
        .sheet(item: $newPlaylistRequest) { request in
            PlaylistCreationSheet(client: request.client, songs: request.songs)
        }
        .alert("无法添加到播放列表", isPresented: Binding(
            get: { playlistIssue != nil }, set: { if !$0 { playlistIssue = nil } }
        )) {
            Button("好", role: .cancel) {}
        } message: {
            Text(playlistIssue ?? "")
        }
        .task(id: "\(client.sessionID)/\(library.playlistRevision)/\(playlistRetry)/\(library.restoredOffline)/\(playback.isRadio)") {
            playlists = nil
            guard !library.restoredOffline, !playback.isRadio else { return }
            do {
                let items = try await client.editablePlaylists()
                try Task.checkCancellation()
                playlists = .success(items)
            } catch {
                if !Task.isCancelled { playlists = .failure(error) }
            }
        }
        .alert("无法更新喜爱歌曲", isPresented: Binding(
            get: { favoriteIssue != nil }, set: { if !$0 { favoriteIssue = nil } }
        )) {
            Button("好", role: .cancel) {}
        } message: {
            Text(favoriteIssue ?? "")
        }
        .task(id: lyricsRequest) {
            guard let lyricsRequest, !Task.isCancelled, lyricsRequest == currentLyricsRequest else { return }
            do {
                let lyrics = try await client.displayLyrics(songID: lyricsRequest.songID, offline: lyricsRequest.offline)
                try Task.checkCancellation()
                guard lyricsRequest == currentLyricsRequest, library.client?.sessionID == lyricsRequest.session else { return }
                lyricsResponse = (lyricsRequest, lyrics.map(LyricsState.ready) ?? .unavailable)
            } catch {
                if !Task.isCancelled, lyricsRequest == currentLyricsRequest, library.client?.sessionID == lyricsRequest.session {
                    lyricsResponse = (lyricsRequest, .failed(error.localizedDescription))
                }
            }
        }
    }

    private func volumeEditingChanged(_ editing: Bool) {
        if editing {
            volumeAtDragStart = playback.volume
        } else if let volumeAtDragStart {
            playback.finishVolumeDrag(from: volumeAtDragStart)
            self.volumeAtDragStart = nil
        }
    }
    static func coverDimension(windowWidth: CGFloat, windowHeight: CGFloat,
                               controlsWidth: CGFloat) -> CGFloat {
        let widthGrowth = min(60, max(0, windowWidth - PulseApp.minimumMainWindowWidth) * 0.117)
        let cap = 360 + widthGrowth
        let heightLimit = windowHeight * 0.44 + widthGrowth
        return max(0, min(cap, heightLimit, windowWidth * 0.44, controlsWidth - 40, windowHeight - 210))
    }

    private func trackControls(coverSize: CGFloat, transportOffset: CGFloat) -> some View {
        let favorite = library.isSongFavorite(song)
        let artworkExpanded = playback.playing || playback.waiting
        return VStack(spacing: 14) {
            Artwork(client: client, id: artworkID, size: coverSize, cornerRadius: 9, fitsImage: true,
                    placeholderSymbol: playback.isRadio ? "dot.radiowaves.left.and.right" : "music.note")
                .shadow(color: .black.opacity(0.22), radius: 18, y: 10)
                .scaleEffect(artworkExpanded ? 1 : 0.73)
                .animation(reduceMotion ? nil : .smooth(duration: 0.48), value: artworkExpanded)
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(playback.displayTitle ?? song.title)
                        .font(.system(size: 16, weight: .semibold)).lineLimit(1)
                    Text(playback.issue ?? [playback.displayArtist, song.album].compactMap { $0 }.joined(separator: " — "))
                        .font(MusicTypography.body).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 4)
                if !playback.isRadio {
                    Button(action: toggleFavorite) {
                        metadataControl(favorite ? "取消喜爱" : "喜爱", symbol: favorite ? "star.fill" : "star")
                    }
                    .buttonStyle(.plain)
                    .disabled(!library.canEditFavorites)
                    .accessibilityAddTraits(favorite ? .isSelected : [])
                    Menu {
                        songMenu(favorite: favorite)
                    } label: {
                        metadataControl("更多", symbol: "ellipsis")
                    }
                    .menuIndicator(.hidden)
                    .menuStyle(.borderlessButton)
                    .tint(nil as Color?)
                    .fixedSize()
                }
            }
            Timeline(playback: playback, stacked: true).id(playback.itemID)
            HStack(spacing: 0) {
                Button(action: playback.toggleShuffle) {
                    Label("随机播放", systemImage: "shuffle")
                        .labelStyle(.iconOnly)
                        .font(.system(size: 16.5, weight: .semibold))
                        .frame(width: 30, height: 36)
                        .contentShape(Rectangle())
                }
                    .buttonStyle(.plain)
                    .foregroundStyle(playback.shuffled ? Color.pulse : .white.opacity(0.62))
                    .disabled(!playback.canSetPlaybackOrder)
                Spacer(minLength: 0)
                Transport(playback: playback, filled: false, spacing: max(0, min(360, coverSize) * 0.24 - 34))
                Spacer(minLength: 0)
                RepeatPlaybackButton(playback: playback, symbolSize: 16.5)
                    .frame(width: 30, height: 36)
            }
            .offset(y: transportOffset)
        }
        .frame(width: coverSize)
    }

    @ViewBuilder private func songMenu(favorite: Bool) -> some View {
        SongPinButton(song: song)
        let queueEntry = playback.currentLibraryQueueEntry(using: client)
        if queueEntry?.song.id == song.id {
            let downloaded = OfflineAudio.file(for: song, using: client) != nil
            Button(downloaded ? "已下载" : "下载") {
                guard library.canDownload(song, using: client) else { return }
                library.startDownloads([song], using: client)
            }
            .disabled(!library.canDownload(song, using: client))
        }
        PlaylistDestinationMenu(playlists: playlists, create: createPlaylist,
                                add: { id in Task { await addToPlaylist(id) } },
                                retry: { playlistRetry += 1 }, isAvailable: canEditPlaylist)
        let itemID = playback.itemID
        Button("创建电台") {
            guard library.client?.sessionID == client.sessionID else { return }
            playback.startStationForCurrentItem(itemID, using: client)
        }
        .disabled(library.client?.sessionID != client.sessionID || !playback.canStartStationForCurrentItem(itemID, using: client))
        Button("显示简介") { infoSong = song }
        Button(favorite ? "取消喜爱" : "喜爱", action: toggleFavorite)
            .disabled(!library.canEditFavorites)
        let recommendsLess = playback.recommendsLess(song, using: client)
        Button(recommendsLess ? "撤销减少推荐" : "减少推荐") {
            playback.toggleRecommendLess(song, using: client)
        }
        ForEach([SongLibraryLocation.album, .artist], id: \.self) { location in
            Button("前往\(location.rawValue)") {
                guard library.client?.sessionID == client.sessionID else { return }
                if let showPlaybackSongLocation, let queueEntry, queueEntry.song.id == song.id {
                    showPlaybackSongLocation(SongLocationRequest(song: song, location: location,
                                                                 albumTrack: queueEntry.albumTrack))
                } else {
                    showSongInLibrary?(song, location)
                }
            }
                .disabled(showSongInLibrary == nil || !location.isAvailable(for: song))
        }
        ShareLink(item: song.shareText) { Label("分享", systemImage: "square.and.arrow.up") }
        Button("拷贝") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(song.shareText, forType: .string)
        }
    }

    private func toggleFavorite() {
        Task {
            do { try await library.toggleFavorite(song, using: client) }
            catch {
                if library.client?.sessionID == client.sessionID { favoriteIssue = error.localizedDescription }
            }
        }
    }

    private var canEditPlaylist: Bool {
        !addingToPlaylist && !library.restoredOffline && library.client?.sessionID == client.sessionID
    }

    private func createPlaylist() {
        guard canEditPlaylist else { return }
        newPlaylistRequest = NewPlaylistRequest(client: client, songs: [song])
    }

    private func addToPlaylist(_ id: String) async {
        guard canEditPlaylist else { return }
        addingToPlaylist = true
        defer { addingToPlaylist = false }
        do {
            try await client.addToPlaylist(id: id, songIDs: [song.id])
            if library.client?.sessionID == client.sessionID { library.playlistRevision += 1 }
        } catch {
            if library.client?.sessionID == client.sessionID { playlistIssue = error.localizedDescription }
        }
    }

    private func metadataControl(_ title: String, symbol: String) -> some View {
        Label(title, systemImage: symbol)
            .labelStyle(.iconOnly)
            .font(.system(size: 14, weight: .medium))
            .foregroundStyle(.white)
            .frame(width: 26, height: 26)
            .contentShape(Circle())
            .glassEffect(.regular.interactive(), in: Circle())
            .help(title)
    }

    private func panelButton(_ label: String, symbol: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(label, systemImage: symbol)
                .labelStyle(.iconOnly)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(selected ? panelTint : .white)
                .frame(width: 30, height: 30)
                .background(selected ? .white.opacity(0.80) : .clear, in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func lyricsPanel(for request: LyricsRequest?) -> some View {
        let state: LyricsState = if let request {
            lyricsResponse?.request == request ? lyricsResponse?.state ?? .loading : .loading
        } else {
            .unavailable
        }
        return Group {
            switch state {
            case .loading:
                ProgressView("正在加载歌词…")
            case .ready(let lyrics):
                LyricsView(lyrics: lyrics, playback: playback, credits: song.lyricCredits, textSize: 36, immersive: true)
                    .id(playback.itemID)
            case .unavailable:
                Text("这首歌暂无歌词。")
            case .failed(let issue):
                VStack(alignment: .leading, spacing: 10) {
                    Text("歌词加载失败。")
                    Text(issue).foregroundStyle(.secondary)
                    Button("重试") { attempt += 1 }.buttonStyle(.glass)
                }
            }
        }
        .frame(maxWidth: 680)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

}

private struct CoverBackdrop: View {
    let client: Navidrome
    let id: String?
    let playback: Playback
    let updatePanelTint: (Color) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @LocalState private var palette: BackdropPalette?

    private struct BackdropPalette: Identifiable {
        let id: String
        let colors: [Color]
    }

    static let base = Color(red: 0.16, green: 0.12, blue: 0.16)

    var body: some View {
        let request = "\(client.sessionID)/\(id ?? "")"
        ZStack {
            Self.base
            if let palette {
                TimelineView(.animation(minimumInterval: 1.0 / 16, paused: reduceMotion || !playback.playing)) { _ in
                    let time = playback.player.currentTime().seconds
                    let phase = reduceMotion || !time.isFinite ? 0 : time / 11
                    let points: [SIMD2<Float>] = [
                        SIMD2(0, 0), SIMD2(0.5, 0), SIMD2(1, 0),
                        SIMD2(0, 0.5), SIMD2(0.5 + Float(sin(phase)) * 0.11,
                                              0.5 + Float(sin(phase * 0.71)) * 0.09), SIMD2(1, 0.5),
                        SIMD2(0, 1), SIMD2(0.5, 1), SIMD2(1, 1)
                    ]
                    MeshGradient(width: 3, height: 3, points: points, colors: palette.colors)
                }
                .id(palette.id)
                .transition(.opacity)
            }
        }
        .task(id: request) {
            let image: NSImage? = if let id {
                await ArtworkImages.load(id: id, size: 448, using: client)
            } else {
                nil
            }
            guard !Task.isCancelled else { return }
            let colors = image.flatMap(Self.sampleColors)
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.32)) {
                palette = colors.map { BackdropPalette(id: request, colors: $0) }
                updatePanelTint(colors?.last ?? Self.base)
            }
        }
        .accessibilityHidden(true)
    }

    private static func sampleColors(_ image: NSImage) -> [Color]? {
        guard let source = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let bounds = CGRect(x: 0, y: 0, width: source.width, height: source.height)
        let interior = bounds.insetBy(dx: bounds.width * 0.05, dy: bounds.height * 0.05).integral
        let artwork = source.cropping(to: interior) ?? source
        let side = 3
        var bytes = [UInt8](repeating: 0, count: side * side * 4)
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let didDraw = bytes.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: side, height: side,
                                          bitsPerComponent: 8, bytesPerRow: side * 4, space: colorSpace,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.interpolationQuality = .high
            context.draw(artwork, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        guard didDraw else { return nil }
        let samples: [SIMD3<Double>] = stride(from: 0, to: bytes.count, by: 4).map { index -> SIMD3<Double> in
            let red = Double(bytes[index])
            let green = Double(bytes[index + 1])
            let blue = Double(bytes[index + 2])
            return SIMD3<Double>(red, green, blue) / 255
        }
        let average: SIMD3<Double> = samples.reduce(SIMD3<Double>.zero, +) / Double(samples.count)
        let peak = max(average.x, average.y, average.z)
        let saturation = (peak - min(average.x, average.y, average.z)) / max(0.01, peak)
        let scale = (0.43 + saturation * 0.17) / max(0.24, peak)
        let lift = 0.045 * (1 - saturation * 0.8)
        let neutralMix = saturation * saturation * 0.027
        return samples.map { sample -> Color in
            let base: SIMD3<Double> = sample * 0.18 + average * 0.82
            let color: SIMD3<Double> = base * scale + SIMD3<Double>(repeating: lift)
            let neutral: SIMD3<Double> = SIMD3<Double>(repeating: max(color.x, color.y, color.z))
            let softened: SIMD3<Double> = color + (neutral - color) * neutralMix
            return Color(red: min(1, softened.x), green: min(1, softened.y), blue: min(1, softened.z))
        }
    }
}

struct LyricsView: View {
    let lyrics: Lyrics
    let playback: Playback
    var credits: String? = nil
    var foreground: Color = .white
    var textSize: CGFloat = 25
    var immersive = false
    var sidebar = false
    var miniPlayer = false
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @LocalState private var followsPlayback = true
    @AppStorage("lyricsDisplaySize") private var lyricsSize = MusicDisplaySize.medium
    @AppStorage("showsLyricTranslations") private var showsLyricTranslations = true
    @AppStorage("showsLyricPronunciations") private var showsLyricPronunciations = false

    private var effectiveTextSize: CGFloat { textSize * lyricsSize.lyricScale }

    private static let introRow = -1

    private var introEnd: Double? {
        guard immersive, lyrics.synced,
              let first = lyrics.line.lazy.compactMap({ lyrics.time(for: $0) }).min(),
              first >= 4 else { return nil }
        return first
    }

    private func activeLine(introEnd: Double?) -> Int? {
        if let introEnd, playback.elapsed < introEnd { return Self.introRow }
        return lyrics.activeLine(at: playback.elapsed, skipsBlankLines: sidebar, coalescesBlankLines: immersive)
    }

    private struct FollowLayout: Equatable {
        let viewport: CGSize
        let textSize: CGFloat
        let showsTranslations: Bool
        let showsPronunciations: Bool
    }

    var body: some View {
        let itemID = playback.itemID
        GeometryReader { geometry in
            let introEnd = introEnd
            let active = activeLine(introEnd: introEnd)
            let anchor = UnitPoint(x: 0.5, y: immersive ? 0.45 : sidebar ? 0.09 : 0.5)
            let usesAnchoredInsets = (immersive || sidebar) && lyrics.synced
            ScrollViewReader { proxy in
                ScrollView {
                    lyricsStack {
                        if let introEnd {
                            instrumentalButton(0..<introEnd, label: "前奏", itemID: itemID)
                                .opacity(active == Self.introRow && followsPlayback ? 1 : 0)
                                .allowsHitTesting(active == Self.introRow && followsPlayback)
                                .accessibilityHidden(active != Self.introRow || !followsPlayback)
                                .id(Self.introRow)
                        }
                        ForEach(visibleLineIndices, id: \.self) { index in
                            Group {
                                if immersive, followsPlayback, index == active,
                                   let range = lyrics.instrumentalRange(after: index),
                                   range.contains(playback.elapsed) {
                                    instrumentalButton(range, label: "乐器间奏", itemID: itemID)
                                } else {
                                    row(index, distanceFromActive: active.map { abs($0 - index) }) { time in
                                        guard playback.itemID == itemID else { return }
                                        followsPlayback = true
                                        playback.seek(max(0, time), precisely: true)
                                        if active == activeLine(introEnd: introEnd) {
                                            scroll(to: active, using: proxy, anchor: anchor)
                                        }
                                    }
                                }
                            }
                            .id(index)
                        }
                        if let credits {
                            Text("创作者：\(credits)")
                                .font(.system(size: immersive ? 15 : 11, weight: .medium))
                                .foregroundStyle(foreground.opacity(0.68))
                                .padding(.bottom, 8)
                        }
                    }
                    .padding(.top, usesAnchoredInsets ? max(14, geometry.size.height * anchor.y - effectiveTextSize / 2) : 14)
                    .padding(.bottom, usesAnchoredInsets ? max(14, geometry.size.height * (1 - anchor.y) - effectiveTextSize / 2) : 14)
                    .padding(.leading, sidebar ? 20 : 0)
                    .padding(.trailing, 8)
                }
                .mask {
                    if (immersive || sidebar), lyrics.synced, followsPlayback, !reduceTransparency {
                        LinearGradient(stops: [
                            .init(color: .clear, location: 0),
                            .init(color: .white, location: immersive ? 0.14 : 0.09),
                            .init(color: .white, location: immersive ? 0.77 : 0.70),
                            .init(color: .clear, location: 1)
                        ], startPoint: .top, endPoint: .bottom)
                        .overlay(alignment: .trailing) {
                            if sidebar {
                                // Keep the native scroller out of the lyrics edge fade.
                                Rectangle().frame(width: NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy))
                            }
                        }
                    } else {
                        Rectangle()
                    }
                }
                .background {
                    if isEnabled, lyrics.synced, followsPlayback {
                        LyricsWheelRegion { followsPlayback = false }
                            .allowsHitTesting(false)
                    }
                }
                .onScrollPhaseChange { _, phase in
                    if isEnabled, lyrics.synced, phase == .interacting {
                        followsPlayback = false
                    }
                }
                .onChange(of: active, initial: true) { old, new in
                    guard lyrics.synced, followsPlayback else { return }
                    scroll(to: new, using: proxy, anchor: anchor, animated: old != new && playback.playing)
                }
                .task(id: followsPlayback ? active : nil) {
                    guard immersive, lyrics.synced, followsPlayback, playback.playing,
                          !reduceMotion, let active else { return }
                    // Re-align after the animated scroll and any lazy row layout have settled.
                    try? await Task.sleep(for: .milliseconds(330))
                    guard !Task.isCancelled, followsPlayback, playback.itemID == itemID,
                          active == activeLine(introEnd: introEnd) else { return }
                    scroll(to: active, using: proxy, anchor: anchor, animated: false)
                }
                .onChange(of: FollowLayout(viewport: geometry.size, textSize: effectiveTextSize,
                                           showsTranslations: showsLyricTranslations,
                                           showsPronunciations: showsLyricPronunciations)) {
                    guard lyrics.synced, followsPlayback, let active, geometry.size.height > 0 else { return }
                    scroll(to: active, using: proxy, anchor: anchor, animated: false)
                }
                .overlay(alignment: .bottomTrailing) {
                    if lyrics.synced, !followsPlayback {
                        Button("返回当前歌词", systemImage: "location") {
                            followsPlayback = true
                            scroll(to: activeLine(introEnd: introEnd), using: proxy, anchor: anchor)
                        }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.glass)
                        .buttonBorderShape(.circle)
                        .help("返回当前歌词")
                        .padding(8)
                    }
                }
            }
        }
    }

    private var visibleLineIndices: [Int] {
        lyrics.line.indices.filter { index in
            !sidebar || !lyrics.line[index].value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    @ViewBuilder
    private func lyricsStack<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        if sidebar {
            // Wrapped lines have variable heights. Measure them before seeking to an offscreen line.
            VStack(alignment: .leading, spacing: 38, content: content)
        } else {
            LazyVStack(alignment: .leading, spacing: immersive ? 50 : 14, content: content)
        }
    }

    private func instrumentalButton(_ range: Range<Double>, label: String, itemID: UUID) -> some View {
        let progress = min(1, max(0, (playback.elapsed - range.lowerBound) / (range.upperBound - range.lowerBound)))
        return Button {
            guard playback.itemID == itemID else { return }
            playback.seek(range.lowerBound, precisely: true)
        } label: {
            instrumentalDots(progress)
        }
        .buttonStyle(.plain)
        .disabled(!playback.canSeek)
        .accessibilityLabel(label)
        .accessibilityHint("跳到这一段")
    }

    private func instrumentalDots(_ progress: Double) -> some View {
        HStack(spacing: effectiveTextSize * 0.31) {
            ForEach(0..<3) { index in
                Circle()
                    .fill(foreground.opacity(reduceMotion || progress >= Double(index) / 3 ? 1 : 0.42))
                    .frame(width: effectiveTextSize * 0.55, height: effectiveTextSize * 0.55)
            }
        }
        .frame(maxWidth: .infinity, minHeight: effectiveTextSize, alignment: .leading)
        .contentShape(Rectangle())
    }

    private func scroll(to index: Int?, using proxy: ScrollViewProxy, anchor: UnitPoint, animated: Bool = true) {
        guard let target = index ?? visibleLineIndices.first else { return }
        withAnimation(reduceMotion || !animated ? nil : .easeInOut(duration: 0.3)) {
            proxy.scrollTo(target, anchor: index == nil ? .top : anchor)
        }
    }

    @ViewBuilder private func row(_ index: Int, distanceFromActive: Int?,
                                  seek: @escaping (Double) -> Void) -> some View {
        let line = lyrics.line[index]
        let label = VStack(alignment: .leading, spacing: 4) {
            lyricLabel(line.value, index: index, distanceFromActive: distanceFromActive)
            if showsLyricPronunciations, let pronunciation = lyrics.pronunciations?[index] {
                supplementalLyric(pronunciation, isCurrent: distanceFromActive == 0)
            }
            if showsLyricTranslations, let translation = lyrics.translations?[index] {
                supplementalLyric(translation, isCurrent: distanceFromActive == 0)
            }
        }
        let text = line.value.trimmingCharacters(in: .whitespacesAndNewlines)
        Group {
            if let time = lyrics.time(for: line), !text.isEmpty {
                Button {
                    seek(time)
                } label: {
                    label
                }
                .buttonStyle(.plain)
                .disabled(!playback.canSeek)
                .accessibilityHint("跳到这一句")
                .accessibilityAddTraits(distanceFromActive == 0 ? .isSelected : [])
            } else {
                label.accessibilityHidden(text.isEmpty)
            }
        }
        .contextMenu {
            if !text.isEmpty {
                Button("复制歌词", systemImage: "document.on.document") { copyLyric(text) }
                ShareLink(item: text) {
                    Label("分享歌词", systemImage: "square.and.arrow.up")
                }
            }
        }
        .accessibilityActions {
            if !text.isEmpty {
                Button("复制歌词") { copyLyric(text) }
            }
        }
    }

    private func copyLyric(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    private func supplementalLyric(_ lines: [String], isCurrent: Bool) -> some View {
        Text(lines.joined(separator: "\n"))
            .font(.system(size: effectiveTextSize * 0.6, weight: .semibold))
            .foregroundStyle(foreground.opacity(isCurrent ? 0.8 : 0.52))
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private func lyricLabel(_ text: String, index: Int, distanceFromActive: Int?) -> some View {
        let segments = distanceFromActive == 0 && followsPlayback && !reduceMotion && !reduceTransparency
            ? lyrics.timedSegments(at: index) : []
        if segments.isEmpty {
            lineText(text, distanceFromActive: distanceFromActive)
        } else {
            TimelineView(.animation(minimumInterval: 1.0 / 24, paused: !playback.playing)) { _ in
                let position = playback.playing ? playback.player.currentTime().seconds : playback.elapsed
                Text(highlightedLyrics(text, segments: segments, at: position.isFinite ? position : playback.elapsed))
                    .font(.system(size: effectiveTextSize, weight: .bold))
                    .foregroundStyle(foreground)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
        }
    }

    private func highlightedLyrics(_ text: String, segments: [Lyrics.TimedSegment], at position: Double) -> AttributedString {
        var result = AttributedString()
        var cursor = text.startIndex
        for segment in segments {
            result += AttributedString(text[cursor..<segment.range.lowerBound])
            let progress = segment.end > segment.start
                ? min(1, max(0, (position - segment.start) / (segment.end - segment.start)))
                : position >= segment.start ? 1 : 0
            var run = AttributedString(text[segment.range])
            run.foregroundColor = foreground.opacity(0.42 + 0.58 * progress)
            result += run
            cursor = segment.range.upperBound
        }
        result += AttributedString(text[cursor...])
        return result
    }

    private func lineText(_ text: String, distanceFromActive: Int?) -> some View {
        let distance = distanceFromActive ?? 0
        let inactiveOpacity: Double
        let blur: CGFloat
        if reduceTransparency || !followsPlayback {
            inactiveOpacity = 0.76
            blur = 0
        } else if immersive {
            inactiveOpacity = max(0.22, 0.54 - 0.08 * Double(distance))
            blur = min(3.2, 1.2 + 0.5 * CGFloat(distance))
        } else {
            inactiveOpacity = miniPlayer ? 0.18 : 0.45
            blur = miniPlayer ? 0.8 : 0
        }
        return Text(text.isEmpty ? " " : text)
            .font(.system(size: effectiveTextSize, weight: .bold))
            .foregroundStyle(foreground.opacity(distance == 0 ? 1 : inactiveOpacity))
            .blur(radius: distance == 0 ? 0 : blur)
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
    }
}


private struct LyricsWheelRegion: NSViewRepresentable {
    let onWheel: () -> Void

    func makeNSView(context: Context) -> Anchor { Anchor() }

    func updateNSView(_ view: Anchor, context: Context) {
        view.onWheel = onWheel
    }

    static func dismantleNSView(_ view: Anchor, coordinator: ()) {
        view.stopMonitoring()
    }

    final class Anchor: NSView {
        var onWheel: (() -> Void)?
        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stopMonitoring()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                guard let self, event.window === window, event.scrollingDeltaY != 0,
                      event.momentumPhase.isEmpty,
                      bounds.contains(convert(event.locationInWindow, from: nil)) else { return event }
                onWheel?()
                return event
            }
        }

        func stopMonitoring() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }
    }
}
