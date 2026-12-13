import AVKit
import SwiftUI

extension Color {
    static let pulse = Color(red: 0.91, green: 0.13, blue: 0.34)
    static let musicRed = Color(.sRGB, red: 250 / 255, green: 36 / 255, blue: 59 / 255)
    fileprivate static let playerGlyph = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? .white : NSColor(white: 39.0 / 255, alpha: 1)
    })
    fileprivate static let playerQuietGlyph = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(white: 0.58, alpha: 1) : NSColor(white: 187.0 / 255, alpha: 1)
    })
}

func clockText(_ seconds: Double) -> String {
    let value = seconds.isFinite && seconds > 0 ? Int(seconds.rounded(.down)) : 0
    return String(format: "%d:%02d", value / 60, value % 60)
}

private func spokenPlaybackPosition(_ position: Double, duration: Double) -> String {
    guard duration.isFinite, duration > 0 else { return "不可调节" }
    let time = Duration.UnitsFormatStyle(allowedUnits: [.hours, .minutes, .seconds], width: .wide)
        .locale(Locale(identifier: "zh_CN"))
    let elapsed = position.isFinite ? min(duration, max(0, position)) : 0
    let current = Duration.seconds(elapsed.rounded(.down)).formatted(time)
    let total = Duration.seconds(duration.rounded(.down)).formatted(time)
    return "\(current)（共\(total)）"
}

struct Artwork: View {
    let client: Navidrome?
    let id: String?
    var size: CGFloat?
    var cornerRadius: CGFloat?
    var showsPlaceholderIcon = true
    var fitsImage = false
    var placeholderSymbol = "music.note"

    private var radius: CGFloat { cornerRadius ?? size.map { min(13, $0 / 6) } ?? 10 }
    @LocalState private var loadedCover: (key: String, image: NSImage, pixels: Int)?
    @Environment(\.displayScale) private var displayScale

    private var artworkIdentity: String? {
        guard let client, let id else { return nil }
        return ArtworkImages.cacheKey(id: id, size: 0, using: client)
    }

    private var cacheKey: String? {
        guard let client, let id else { return nil }
        return ArtworkImages.cacheKey(id: id, size: requestSize, using: client)
    }

    private var requestSize: Int {
        guard let size else { return 448 }
        if size < 65 { return 128 }
        let pixels = size * displayScale
        if pixels <= 448 { return 448 }
        return pixels <= 768 ? 768 : 1024
    }

    var body: some View {
        RoundedRectangle(cornerRadius: radius)
            .fill(Color.pulse.opacity(0.13).gradient)
            .aspectRatio(1, contentMode: .fit)
            .frame(width: size, height: size)
            .overlay {
                GeometryReader { geometry in
                    if let loadedCover, loadedCover.key == artworkIdentity {
                        Image(nsImage: loadedCover.image)
                            .resizable()
                            .aspectRatio(contentMode: fitsImage ? .fit : .fill)
                            .frame(width: geometry.size.width, height: geometry.size.height)
                    } else if showsPlaceholderIcon {
                        Image(systemName: placeholderSymbol)
                            .font(.system(size: geometry.size.width * 0.29, weight: .medium))
                            .foregroundStyle(Color.pulse.opacity(0.76))
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: radius))
            .accessibilityHidden(true)
            .task(id: cacheKey) { [key = artworkIdentity, size = requestSize] in
                guard let key, let client, let id else {
                    loadedCover = nil
                    return
                }
                if let loadedCover, loadedCover.key == key, loadedCover.pixels >= size { return }
                let image = await ArtworkImages.load(id: id, size: size, using: client)
                guard !Task.isCancelled else { return }
                if let image {
                    let pixels = ArtworkImages.pixelEdge(of: image)
                    if let loadedCover, loadedCover.key == key, loadedCover.pixels > pixels { return }
                    loadedCover = (key, image, pixels)
                } else if loadedCover?.key != key {
                    loadedCover = nil
                }
            }
    }
}

struct PlayerBar: View {
    static let maximumWidth: CGFloat = 700
    static let height: CGFloat = 54
    static let bottomSpacing: CGFloat = 18
    static let scrollClearance = height + bottomSpacing + 4

    static func horizontalInset(windowWidth: CGFloat) -> CGFloat {
        min(30, max(20, (windowWidth - 720) / 16))
    }

    let library: Library
    let playback: Playback
    let showNowPlaying: () -> Void
    let showLyrics: () -> Void
    let showQueue: () -> Void
    var activePanel: PlaybackPanelKind?
    var availableWidth: CGFloat = Self.maximumWidth

    private var narrow: Bool { availableWidth < 500 }
    private var veryNarrow: Bool { availableWidth < 400 }

    @LocalState private var showsVolume = false
    @State private var hoveringVolume = false
    @State private var dismissVolumeAfterDrag = false
    @State private var draggingVolume = false
    @LocalState private var showsTimeline = false
    @LocalState private var hoveringBar = false
    @LocalState private var infoSong: Song?
    @LocalState private var newPlaylistRequest: NewPlaylistRequest?
    @LocalState private var playlistMenu: PlaylistMenuSnapshot?
    @LocalState private var playlistMenuRetry = 0
    @LocalState private var addingToPlaylist = false
    @LocalState private var playlistIssue: String?
    @LocalState private var favoriteIssue: String?
    @Environment(\.openWindow) private var openWindow
    @Environment(\.showSongInLibrary) private var showSongInLibrary
    @Environment(\.showPlaybackSongLocation) private var showPlaybackSongLocation
    @Environment(\.songPinActions) private var songPinActions
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private struct PlaylistMenuRequest: Equatable {
        let session: UUID
        let revision: Int
        let retry: Int
    }

    private struct PlaylistMenuSnapshot {
        let request: PlaylistMenuRequest
        let playlists: Result<[MusicPlaylist], Error>
    }

    private var playlistMenuRequest: PlaylistMenuRequest? {
        guard !library.restoredOffline, !playback.isRadio,
              playback.current != nil, let client = library.client else { return nil }
        return PlaylistMenuRequest(session: client.sessionID, revision: library.playlistRevision,
                                   retry: playlistMenuRetry)
    }

    var body: some View {
        HStack(spacing: veryNarrow ? 5 : narrow ? 7 : 12) {
            HStack(spacing: narrow ? 3 : 5) {
                if !veryNarrow {
                    icon("shuffle", "随机播放", active: playback.shuffled, quiet: true, action: playback.toggleShuffle)
                        .disabled(playback.current == nil || playback.isRadio)
                }
                Transport(playback: playback, filled: false, spacing: narrow ? 3 : 6, compact: true)
                if !veryNarrow { RepeatPlaybackButton(playback: playback, compact: true) }
            }
            .offset(y: -1)
            if playback.current == nil {
                Spacer(minLength: 0)
            } else {
                PlayerProgress(playback: playback, itemID: playback.itemID, showsTimeline: $showsTimeline,
                               volumeExpanded: $showsVolume, hoveringBar: hoveringBar) {
                    trackMetadata
                }
            }
            if showsVolume {
                HStack(spacing: 8) {
                    PlayerVolumeSlider(playback: playback, showsFocusEffect: false) { dragging in
                        draggingVolume = dragging
                        if !dragging && dismissVolumeAfterDrag { showsVolume = false }
                    }
                        .frame(width: veryNarrow ? 54 : narrow ? 74 : 91)
                    volumeButton
                }
                .padding(.leading, 17)
                .padding(.trailing, 8)
                .frame(height: 40)
                .contentShape(Capsule())
                .onHover { inside in
                    if inside {
                        hoveringVolume = true
                        dismissVolumeAfterDrag = false
                    } else if hoveringVolume {
                        hoveringVolume = false
                        if draggingVolume { dismissVolumeAfterDrag = true }
                        else { showsVolume = false }
                    }
                }
                .onDisappear {
                    hoveringVolume = false
                    draggingVolume = false
                    dismissVolumeAfterDrag = false
                }
                .glassEffect(.regular, in: Capsule())
                .background {
                    PlayerControlDismissRegion { showsVolume = false }
                }
                .transition(.opacity)
            } else {
                HStack(spacing: veryNarrow ? 3 : narrow ? 5 : 11) {
                    icon("quote.bubble", "歌词", active: activePanel == .lyrics, action: showLyrics)
                        .disabled(library.client == nil || !playback.canSetPlaybackOrder)
                    icon("list.bullet", "待播清单", active: activePanel == .queue, action: showQueue)
                        .disabled(library.client == nil)
                    PlaybackRoutePicker(playback: playback, normalOpacity: 1)
                        .frame(width: 26, height: 28)
                        .help("隔空播放")
                    volumeButton
                }
                .transition(.opacity)
            }
        }
        .padding(.leading, narrow ? 10 : 14)
        .padding(.trailing, showsVolume ? 7 : narrow ? 10 : 14)
        .frame(height: Self.height)
        .glassEffect(.regular, in: Capsule())
        .onHover { hoveringBar = $0 }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.16), value: showsVolume)
        .overlay {
            if playback.current == nil {
                Button(action: showNowPlaying) {
                    Label("暂无播放", systemImage: "waveform")
                        .labelStyle(.iconOnly)
                        .font(.system(size: 22, weight: .semibold))
                        .foregroundStyle(.tertiary)
                        .frame(width: 44, height: 36)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(library.client == nil)
                .help("打开正在播放")
            }
        }
        .modifier(QueueDropTarget(library: library, playback: playback))
        .onChange(of: playback.itemID) { showsTimeline = false }
        .onChange(of: playback.canSeek) { if !playback.canSeek { showsTimeline = false } }
        .sheet(item: $infoSong) { song in
            if let client = library.client { SongInfoView(song: song, client: client) }
        }
        .sheet(item: $newPlaylistRequest) { request in
            PlaylistCreationSheet(client: request.client, songs: request.songs)
        }
        .task(id: playlistMenuRequest) {
            guard let request = playlistMenuRequest, let client = library.client else { return }
            do {
                let playlists = try await client.editablePlaylists()
                try Task.checkCancellation()
                playlistMenu = PlaylistMenuSnapshot(request: request, playlists: .success(playlists))
            } catch {
                guard !Task.isCancelled else { return }
                playlistMenu = PlaylistMenuSnapshot(request: request, playlists: .failure(error))
            }
        }
        .alert("无法添加到播放列表", isPresented: Binding(
            get: { playlistIssue != nil },
            set: { if !$0 { playlistIssue = nil } }
        )) {
            Button("好", role: .cancel) {}
        } message: {
            Text(playlistIssue ?? "")
        }
        .alert("无法更新喜爱歌曲", isPresented: Binding(
            get: { favoriteIssue != nil },
            set: { if !$0 { favoriteIssue = nil } }
        )) {
            Button("好", role: .cancel) {}
        } message: {
            Text(favoriteIssue ?? "")
        }
    }

    private var trackMetadata: AnyView {
        let artworkSize: CGFloat = veryNarrow ? 26 : (narrow ? 30 : 34)
        let favorite: ((Song) -> Void)?
        if !veryNarrow, let client = library.client, playback.currentLibraryQueueEntry(using: client) != nil {
            favorite = { song in toggleFavorite(song, using: client) }
        } else {
            favorite = nil
        }
        return AnyView(HStack(spacing: 6) {
            TrackLabel(library: library, playback: playback, size: artworkSize,
                       textSpacing: 1, artworkSpacing: veryNarrow ? 6 : 8, showsAlbum: !veryNarrow,
                       open: library.client == nil ? nil : showNowPlaying,
                       openMiniPlayer: playback.current == nil ? nil : { openWindow(id: "mini-player") },
                       showsArtworkHover: true, showsFavoriteOnHover: hoveringBar,
                       showsLiveStatus: true,
                       favorite: favorite)
                .frame(maxWidth: .infinity, alignment: .leading)
            moreMenu
                .padding(.trailing, showsVolume || narrow ? 0 : 7)
        })
    }

    private var volumeButton: some View {
        let muted = playback.volume == 0
        let expandedMute = showsVolume && muted
        let symbolSize: CGFloat = showsVolume ? (muted ? 17 : 16.5) : 16
        let actionLabel = showsVolume ? (muted ? "取消静音" : "静音") : "音量"
        return Button {
            if showsVolume { playback.toggleMute() }
            else {
                showsTimeline = false
                showsVolume = true
            }
        } label: {
            Image(systemName: playback.volumeSymbol)
                .font(.system(size: symbolSize, weight: .semibold))
                .scaleEffect(x: 1, y: expandedMute ? -1 : 1)
                .foregroundStyle(Color.playerGlyph.opacity(0.86))
                .offset(x: showsVolume ? (muted ? 1.5 : 1) : 0, y: showsVolume ? -0.5 : 0)
                .frame(width: 26, height: 30)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(actionLabel)
        .accessibilityLabel(actionLabel)
    }

    private var moreMenu: some View {
        PlayerMoreMenuButton(enabled: playback.current != nil) { anchor in
            let menu = NSMenu()
            menu.autoenablesItems = false

            if let client = library.client, playback.canResumeMusic(using: client) {
                menu.addItem(PlayerMenuAction("继续播放原队列") { playback.resumeMusic(using: client) })
                menu.addItem(.separator())
            }
            if !playback.isRadio, let song = playback.current, let client = library.client {
                let queueEntry = playback.currentLibraryQueueEntry(using: client)
                if queueEntry?.song.id == song.id {
                    let downloaded = OfflineAudio.file(for: song, using: client) != nil
                    menu.addItem(PlayerMenuAction(downloaded ? "已下载" : "下载",
                                                  enabled: library.canDownload(song, using: client)) {
                        guard library.canDownload(song, using: client) else { return }
                        library.startDownloads([song], using: client)
                    })
                }
                if library.restoredOffline {
                    menu.addItem(PlayerMenuAction("添加到播放列表", enabled: false) {})
                } else {
                    menu.addItem(playlistSubmenu(for: song, client: client))
                }
                menu.addItem(.separator())
                let itemID = playback.itemID
                menu.addItem(PlayerMenuAction("创建电台", enabled: playback.canStartStationForCurrentItem(itemID, using: client)) {
                    guard library.client?.sessionID == client.sessionID else { return }
                    playback.startStationForCurrentItem(itemID, using: client)
                })
                menu.addItem(.separator())
                menu.addItem(PlayerMenuAction("显示简介") { infoSong = song })
                let isFavorite = library.isSongFavorite(song)
                if queueEntry?.song.id == song.id {
                    menu.addItem(PlayerMenuAction(isFavorite ? "取消喜爱" : "喜爱", enabled: library.canEditFavorites) {
                        toggleFavorite(song, using: client)
                    })
                }
                let recommendsLess = playback.recommendsLess(song, using: client)
                menu.addItem(PlayerMenuAction(recommendsLess ? "撤销减少推荐" : "减少推荐") {
                    playback.toggleRecommendLess(song, using: client)
                })
                if let songPinActions {
                    menu.addItem(PlayerMenuAction(songPinActions.title(for: song)) {
                        songPinActions.toggle(song)
                    })
                }
                menu.addItem(.separator())
                for location in [SongLibraryLocation.album, .artist, .playlist] {
                    let title = location == .playlist ? "在播放列表中显示…" : "前往\(location.rawValue)"
                    menu.addItem(PlayerMenuAction(title, enabled: showSongInLibrary != nil && location.isAvailable(for: song)) {
                        guard library.client?.sessionID == client.sessionID else { return }
                        if let showPlaybackSongLocation, let queueEntry {
                            showPlaybackSongLocation(SongLocationRequest(song: song, location: location,
                                albumTrack: queueEntry.albumTrack, playlistTrack: queueEntry.playlistTrack))
                        } else {
                            showSongInLibrary?(song, location)
                        }
                    })
                }
                menu.addItem(.separator())
                menu.addItem(PlayerMenuAction("分享…") { [weak anchor] in
                    guard let anchor, anchor.window != nil else { return }
                    NSSharingServicePicker(items: [song.shareText])
                        .show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .minY)
                })
                menu.addItem(.separator())
            }
            if veryNarrow, playback.canSetPlaybackOrder {
                let shuffle = PlayerMenuAction("随机播放", invoke: playback.toggleShuffle)
                shuffle.state = playback.shuffled ? .on : .off
                menu.addItem(shuffle)
                let repeatItem = NSMenuItem(title: "重复播放", action: nil, keyEquivalent: "")
                let repeatMenu = NSMenu()
                repeatMenu.autoenablesItems = false
                for mode in PlaybackRepeatMode.allCases {
                    let option = PlayerMenuAction(mode.menuTitle) { playback.setRepeatMode(mode) }
                    option.state = playback.repeatMode == mode ? .on : .off
                    repeatMenu.addItem(option)
                }
                repeatItem.submenu = repeatMenu
                menu.addItem(repeatItem)
                menu.addItem(.separator())
            }
            menu.addItem(PlayerMenuAction("播放进度…", enabled: playback.canSeek) {
                showsVolume = false
                showsTimeline = true
            })
            return menu
        }
        .frame(width: 26, height: 30)
    }

    private func toggleFavorite(_ song: Song, using client: Navidrome) {
        guard library.client?.sessionID == client.sessionID, library.canEditFavorites else { return }
        Task {
            do { try await library.toggleFavorite(song, using: client) }
            catch {
                if library.client?.sessionID == client.sessionID { favoriteIssue = error.localizedDescription }
            }
        }
    }

    private func playlistSubmenu(for song: Song, client: Navidrome) -> NSMenuItem {
        let parent = NSMenuItem(title: "添加到播放列表", action: nil, keyEquivalent: "")
        let submenu = NSMenu(title: parent.title)
        submenu.autoenablesItems = false
        submenu.addItem(PlayerMenuAction("新建播放列表…", enabled: !addingToPlaylist) {
            createPlaylist(for: song, using: client)
        })
        submenu.addItem(.separator())

        if let snapshot = playlistMenu, snapshot.request == playlistMenuRequest {
            switch snapshot.playlists {
            case .success(let playlists) where playlists.isEmpty:
                submenu.addItem(PlayerMenuAction("没有可编辑的播放列表", enabled: false) {})
            case .success(let playlists):
                for playlist in playlists {
                    submenu.addItem(PlayerMenuAction(playlist.name, enabled: !addingToPlaylist) {
                        Task { await add(song, to: playlist, client: client) }
                    })
                }
            case .failure:
                submenu.addItem(PlayerMenuAction("重新加载播放列表") { playlistMenuRetry += 1 })
            }
        } else {
            submenu.addItem(PlayerMenuAction("正在加载播放列表…", enabled: false) {})
        }
        parent.submenu = submenu
        return parent
    }

    private func add(_ song: Song, to playlist: MusicPlaylist, client: Navidrome) async {
        guard !addingToPlaylist, !library.restoredOffline, library.client?.sessionID == client.sessionID else { return }
        addingToPlaylist = true
        defer { addingToPlaylist = false }
        do {
            try await client.addToPlaylist(id: playlist.id, songIDs: [song.id])
            if library.client?.sessionID == client.sessionID { library.playlistRevision += 1 }
        } catch {
            if library.client?.sessionID == client.sessionID { playlistIssue = error.localizedDescription }
        }
    }

    private func createPlaylist(for song: Song, using client: Navidrome) {
        guard !addingToPlaylist, !library.restoredOffline, library.client?.sessionID == client.sessionID else { return }
        newPlaylistRequest = NewPlaylistRequest(client: client, songs: [song])
    }

    private func icon(_ symbol: String, _ label: String, active: Bool = false, quiet: Bool = false,
                      action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: quiet ? 11.5 : 16, weight: .semibold))
                .foregroundStyle(active ? Color.pulse : (quiet ? .playerQuietGlyph : .primary))
                .frame(width: quiet ? 19 : 26, height: 30)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(label)
        .accessibilityAddTraits(active ? .isSelected : [])
    }
}

private struct PlayerMoreMenuButton: NSViewRepresentable {
    let enabled: Bool
    let makeMenu: (NSView) -> NSMenu

    func makeNSView(context: Context) -> MenuButton {
        let button = MenuButton()
        button.image = NSImage(systemSymbolName: "ellipsis", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 16, weight: .semibold))
        button.isBordered = false
        button.imagePosition = .imageOnly
        button.toolTip = "更多"
        button.setAccessibilityLabel("更多")
        button.target = button
        button.action = #selector(MenuButton.showMenu)
        return button
    }

    func updateNSView(_ button: MenuButton, context: Context) {
        button.isEnabled = enabled
        button.contentTintColor = context.environment.colorScheme == .dark ? .white : .black
        button.makeMenu = makeMenu
    }

    final class MenuButton: NSButton {
        var makeMenu: ((NSView) -> NSMenu)?

        @objc func showMenu() {
            guard isEnabled, let menu = makeMenu?(self) else { return }
            let edge = userInterfaceLayoutDirection == .rightToLeft ? bounds.maxX : bounds.minX
            let clearance = menu.size.height + 16
            let top = isFlipped ? bounds.minY - clearance : bounds.maxY + clearance
            menu.popUp(positioning: nil, at: NSPoint(x: edge, y: top), in: self)
        }
    }
}

private final class PlayerMenuAction: NSMenuItem {
    private let invoke: () -> Void

    init(_ title: String, enabled: Bool = true, invoke: @escaping () -> Void) {
        self.invoke = invoke
        super.init(title: title, action: #selector(performAction), keyEquivalent: "")
        target = self
        isEnabled = enabled
    }

    required init(coder: NSCoder) {
        fatalError("PlayerMenuAction is created programmatically")
    }

    @MainActor @objc private func performAction() {
        DispatchQueue.main.async { self.invoke() }
    }
}

private struct PlayerVolumeSlider: View {
    @Bindable var playback: Playback
    var showsFocusEffect = true
    var onDragChanged: (Bool) -> Void = { _ in }
    @LocalState private var dragStartingVolume: Double?
    @GestureState private var isDragging = false
    @Environment(\.colorScheme) private var colorScheme

    private var ink: Color { colorScheme == .dark ? .white : .black }

    var body: some View {
        GeometryReader { geometry in
            PlayerLevelTrack(fraction: playback.volume, ink: ink, height: 8,
                             trackOpacity: colorScheme == .dark ? 0.22 : 0.20)
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .updating($isDragging) { _, isDragging, _ in isDragging = true }
                    .onChanged { event in
                        guard geometry.size.width > 0 else { return }
                        if dragStartingVolume == nil {
                            dragStartingVolume = playback.volume
                            onDragChanged(true)
                        }
                        playback.volume = min(1, max(0, event.location.x / geometry.size.width))
                    }
                    .onEnded { event in
                        defer { finishDrag() }
                        guard geometry.size.width > 0 else { return }
                        playback.volume = min(1, max(0, event.location.x / geometry.size.width))
                    }
            )
        }
        .frame(height: 30)
        .onChange(of: isDragging) {
            if !isDragging { finishDrag() }
        }
        .onDisappear(perform: finishDrag)
        .focusable()
        .focusEffectDisabled(!showsFocusEffect)
        .reservesPlaybackKeys()
        .onKeyPress(keys: [.leftArrow, .rightArrow], phases: [.down, .repeat]) { press in
            guard press.modifiers.isEmpty else { return .ignored }
            playback.adjustVolume(by: press.key == .leftArrow ? -0.05 : 0.05)
            return .handled
        }
        .accessibilityRepresentation {
            Slider(value: $playback.volume, in: 0...1, step: 0.05) { Text("音量") }
                .accessibilityValue(playback.volume.formatted(.percent.precision(.fractionLength(0))))
        }
    }

    private func finishDrag() {
        guard let dragStartingVolume else { return }
        playback.finishVolumeDrag(from: dragStartingVolume)
        self.dragStartingVolume = nil
        onDragChanged(false)
    }
}

private struct PlayerControlDismissRegion: NSViewRepresentable {
    let dismiss: () -> Void

    func makeNSView(context: Context) -> Anchor { Anchor() }

    func updateNSView(_ view: Anchor, context: Context) {
        view.dismiss = dismiss
    }

    static func dismantleNSView(_ view: Anchor, coordinator: ()) {
        view.stopMonitoring()
    }

    final class Anchor: NSView {
        var dismiss: (() -> Void)?
        private var monitor: Any?
        private var resignationObserver: NSObjectProtocol?
        private var outsideMouseDowns: Set<NSEvent.EventType> = []

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stopMonitoring()
            guard let window else { return }
            resignationObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.didResignKeyNotification, object: window, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.outsideMouseDowns.removeAll()
                    self?.dismiss?()
                }
            }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [
                .leftMouseDown, .rightMouseDown, .leftMouseUp, .rightMouseUp, .keyDown
            ]) { [weak self] event in
                guard let self else { return event }
                return self.handle(event)
            }
        }

        private func handle(_ event: NSEvent) -> NSEvent? {
            switch event.type {
            case .keyDown:
                if event.keyCode == 53, event.window === window,
                   event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty {
                    dismiss?()
                    return nil
                }
            case .leftMouseDown, .rightMouseDown:
                let inside = event.window === window && bounds.contains(convert(event.locationInWindow, from: nil))
                if inside { outsideMouseDowns.remove(event.type) }
                else { outsideMouseDowns.insert(event.type) }
            case .leftMouseUp, .rightMouseUp:
                let downType: NSEvent.EventType = event.type == .leftMouseUp ? .leftMouseDown : .rightMouseDown
                if outsideMouseDowns.remove(downType) != nil {
                    // Deliver the release to the original control before changing the bar layout.
                    DispatchQueue.main.async { [weak self] in
                        guard let self, self.monitor != nil else { return }
                        self.dismiss?()
                    }
                }
            default:
                break
            }
            return event
        }

        func stopMonitoring() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            if let resignationObserver { NotificationCenter.default.removeObserver(resignationObserver) }
            monitor = nil
            resignationObserver = nil
            outsideMouseDowns.removeAll()
        }
    }
}

struct PlaybackRoutePicker: NSViewRepresentable {
    let playback: Playback
    var normalOpacity: Double?

    func makeNSView(context: Context) -> AVRoutePickerView {
        let picker = AVRoutePickerView()
        picker.isRoutePickerButtonBordered = false
        return picker
    }

    func updateNSView(_ picker: AVRoutePickerView, context: Context) {
        picker.player = playback.player
        let normalColor = normalOpacity.map {
            (context.environment.colorScheme == .dark ? NSColor.white : .black).withAlphaComponent($0)
        }
        picker.setRoutePickerButtonColor(normalColor, for: .normal)
    }
}

private struct PlayerLevelTrack: View {
    let fraction: Double
    let ink: Color
    let height: CGFloat
    var fillOpacity: Double = 1
    var trackOpacity: Double = 0.22

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule().fill(ink.opacity(trackOpacity))
                Rectangle().fill(ink.opacity(fillOpacity))
                    .frame(width: geometry.size.width * min(1, max(0, fraction)))
            }
            .clipShape(Capsule())
        }
        .frame(height: height)
    }
}

private struct PlayerProgress<Metadata: View>: View {
    let playback: Playback
    let itemID: UUID
    @Binding var showsTimeline: Bool
    @Binding var volumeExpanded: Bool
    let hoveringBar: Bool
    @ViewBuilder let metadata: Metadata
    @GestureState private var preview: SeekPreview?
    @LocalState private var hoveredItemID: UUID?
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private struct SeekPreview {
        let itemID: UUID
        let position: Double
    }

    private var seekable: Bool { playback.canSeek }
    private var previewPosition: Double? { preview?.itemID == itemID ? preview?.position : nil }
    private var expanded: Bool {
        seekable && !volumeExpanded && (previewPosition != nil || showsTimeline || hoveredItemID == itemID)
    }
    private let compactTrackLaneHeight: CGFloat = 8
    private let trackTrailingInset: CGFloat = 2
    private let metadataEffectInset: CGFloat = 12
    private var position: Double { previewPosition ?? playback.elapsed }
    private var range: ClosedRange<Double> { seekable ? playback.seekRange : 0...1 }
    private var ink: Color { colorScheme == .dark ? .white : .black }
    private var seekAnimation: Animation? { reduceMotion ? nil : .easeOut(duration: 0.16) }

    var body: some View {
        VStack(spacing: 0) {
            metadata
                .blur(radius: expanded ? 4 : 0)
                .padding(metadataEffectInset)
                .mask {
                    VStack(spacing: 0) {
                        Color.white.opacity(expanded ? 0.24 : 1).frame(height: metadataEffectInset)
                        LinearGradient(stops: [
                            .init(color: .white.opacity(expanded ? 0.24 : 1), location: 0),
                            .init(color: .white.opacity(expanded ? 0.14 : 1), location: 0.32),
                            .init(color: .white.opacity(expanded ? 0.05 : 1), location: 0.60),
                            .init(color: .white.opacity(expanded ? 0 : 1), location: 1)
                        ], startPoint: .top, endPoint: .bottom)
                        Color.white.opacity(expanded ? 0 : 1).frame(height: metadataEffectInset)
                    }
                }
                .padding(-metadataEffectInset)
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.16), value: expanded)
                .allowsHitTesting(!expanded)
                .accessibilityHidden(expanded)
            Color.clear.frame(height: compactTrackLaneHeight)
        }
        .overlay(alignment: .bottom) {
            let fraction = seekable ? position / playback.duration : 0
            if expanded {
                VStack(spacing: 3) {
                    HStack {
                        timelineTime(position, remaining: false)
                        Spacer()
                        timelineTime(max(0, playback.duration - position), remaining: true)
                    }
                    .font(.system(size: 13, weight: .medium).monospacedDigit())
                    PlayerLevelTrack(fraction: fraction, ink: ink, height: 8,
                                     trackOpacity: colorScheme == .dark ? 0.22 : 0.20)
                        .animation(seekAnimation, value: fraction)
                }
                .padding(.bottom, 3)
                .background {
                    if showsTimeline {
                        PlayerControlDismissRegion { showsTimeline = false }
                    }
                }
                .padding(.trailing, trackTrailingInset)
                .transition(.opacity)
                .allowsHitTesting(false)
            } else if playback.liveStreamStatus == nil {
                let emphasized = hoveringBar && seekable
                let dark = colorScheme == .dark
                PlayerLevelTrack(fraction: fraction, ink: ink, height: 2,
                                 fillOpacity: dark ? (emphasized ? 0.62 : 0.50) : (emphasized ? 0.51 : 0.40),
                                 trackOpacity: dark ? 0.22 : 0.23)
                    .padding(.bottom, 2)
                    .frame(height: compactTrackLaneHeight, alignment: .bottom)
                    .padding(.trailing, trackTrailingInset)
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.15), value: hoveringBar)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                    .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.16), value: expanded)
        .overlay(alignment: .bottom) {
            if playback.liveStreamStatus == nil {
                scrubTarget.id(itemID)
            }
        }
    }

    private func timelineTime(_ seconds: Double, remaining: Bool) -> some View {
        let time = clockText(seconds)
        return Text(remaining ? "−\(time)" : time)
            .contentTransition(reduceMotion ? .identity : .numericText(value: seconds.rounded(.down)))
            .animation(seekAnimation, value: time)
            .accessibilityLabel(remaining ? "剩余 \(time)" : "已播放 \(time)")
    }

    private var scrubTarget: some View {
        GeometryReader { geometry in
            Color.clear
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .updating($preview) { value, preview, _ in
                            preview = time(at: value.location.x, width: geometry.size.width)
                                .map { SeekPreview(itemID: itemID, position: $0) }
                        }
                        .onEnded { value in
                            if let time = time(at: value.location.x, width: geometry.size.width) {
                                commitSeek(time)
                            }
                        }
                )
        }
        // Keep the collapsed scrub target below the artwork and metadata buttons.
        .frame(height: expanded ? 22 : compactTrackLaneHeight)
        .onHover { hoveredItemID = $0 ? itemID : nil }
        .padding(.trailing, trackTrailingInset)
        .focusable(seekable)
        .focusEffectDisabled()
        .reservesPlaybackKeys()
        .onKeyPress(keys: [.leftArrow, .rightArrow], phases: [.down, .repeat]) { press in
            guard press.modifiers.isEmpty, seekable else { return .ignored }
            let offset: Double = press.key == .leftArrow ? -5 : 5
            commitSeek(playback.elapsed + offset)
            return .handled
        }
        .disabled(!seekable)
        .accessibilityRepresentation {
            Slider(value: Binding(
                get: { min(max(position, range.lowerBound), range.upperBound) },
                set: commitSeek
            ), in: range) {
                Text("音轨位置")
            }
            .accessibilityValue(spokenPlaybackPosition(position, duration: playback.duration))
            .disabled(!seekable)
        }
    }

    private func time(at x: CGFloat, width: CGFloat) -> Double? {
        guard seekable, playback.itemID == itemID, width > 0 else { return nil }
        return playback.clampedSeekPosition(playback.duration * min(1, max(0, x / width)))
    }

    private func commitSeek(_ time: Double) {
        guard seekable, playback.itemID == itemID else { return }
        playback.seek(time, precisely: true)
        volumeExpanded = false
        showsTimeline = true
    }
}

struct MenuBarPlayer: View {
    let library: Library
    let playback: Playback
    @Environment(\.openWindow) private var openWindow
    @LocalState private var favoriteIssue: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                TrackLabel(library: library, playback: playback, size: 48, showsAlbum: true)
                Spacer(minLength: 8)
                if let song = playback.current, !playback.isRadio, let client = library.client {
                    favoriteButton(song, client: client)
                }
                LibraryToolbarMenu(title: "更多", symbol: "ellipsis") {
                    Button("打开主窗口", systemImage: "arrow.up.right") { open("main") }
                    Button("打开迷你播放器", systemImage: "music.note") { open("mini-player") }
                    SettingsLink { Label("设置…", systemImage: "gearshape") }
                    Divider()
                    Button("退出 Pulse") { NSApp.terminate(nil) }
                }
            }

            if library.client == nil, playback.current == nil {
                Button("连接音乐库", systemImage: "arrow.up.right") { open("main") }
                    .buttonStyle(.glass)
            } else {
                Timeline(playback: playback)
                    .id(playback.itemID)
                HStack(spacing: 16) {
                    Button(action: playback.toggleShuffle) {
                        Label("随机播放", systemImage: "shuffle")
                            .labelStyle(.iconOnly)
                            .foregroundStyle(playback.shuffled ? Color.pulse : .secondary)
                            .frame(width: 22, height: 32)
                    }
                    .buttonStyle(.plain)
                    .disabled(!playback.canSetPlaybackOrder)
                    .accessibilityAddTraits(playback.shuffled ? .isSelected : [])
                    Transport(playback: playback, filled: false, spacing: 12, compact: true)
                    RepeatPlaybackButton(playback: playback, compact: true)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 3)
                .glassEffect(.regular, in: Capsule())

                HStack(spacing: 10) {
                    let muted = playback.volume == 0
                    Button(muted ? "取消静音" : "静音",
                           systemImage: playback.volumeSymbol,
                           action: playback.toggleMute)
                        .labelStyle(.iconOnly)
                        .buttonStyle(.plain)
                        .frame(width: 26)
                    PlayerVolumeSlider(playback: playback)
                    PlaybackRoutePicker(playback: playback)
                        .frame(width: 26, height: 28)
                        .help("隔空播放")
                }
            }
            if let favoriteIssue {
                Text(favoriteIssue).font(MusicTypography.metadata).foregroundStyle(Color.pulse)
            }
        }
        .padding(16)
        .frame(width: 320)
        .tint(.pulse)
    }

    private func favoriteButton(_ song: Song, client: Navidrome) -> some View {
        let favorite = library.isSongFavorite(song)
        return LibraryToolbarButton(title: favorite ? "取消喜爱" : "喜爱",
                                    symbol: favorite ? "star.fill" : "star") {
            favoriteIssue = nil
            Task {
                do { try await library.toggleFavorite(song, using: client) }
                catch { favoriteIssue = error.localizedDescription }
            }
        }
        .disabled(!library.canEditFavorites)
        .accessibilityAddTraits(favorite ? .isSelected : [])
    }

    private func open(_ id: String) {
        openWindow(id: id)
        NSApp.activate(ignoringOtherApps: true)
    }
}

struct CompactPlayerWindow: View {
    static fileprivate(set) weak var nativeWindow: NSWindow?

    static var visibleWindow: NSWindow? {
        guard let nativeWindow, nativeWindow.isVisible else { return nil }
        return nativeWindow
    }
    let library: Library
    let playback: Playback
    var openImmersive: (() -> Void)? = nil
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissWindow) private var dismissWindow
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("miniPlayerShowsLargeArtwork") private var showsLargeArtwork = false
    @AppStorage("miniPlayerIsWide") private var isWide = false
    @AppStorage("miniPlayerStaysOnTop") private var staysOnTop = false
    @LocalState private var hovering = false
    @LocalState private var showsVolume = false
    @LocalState private var panel: PlaybackPanelKind?
    @LocalState private var showsSearch = false
    @State private var searchFieldFocused = false
    @LocalState private var hoveredPanel: PlaybackPanelKind?

    private var controlsVisible: Bool { hovering || showsVolume }
    private var displaysLargeArtwork: Bool { showsLargeArtwork && panel == nil && !showsSearch }
    private var showsCompactControls: Bool { controlsVisible && !displaysLargeArtwork && !showsSearch }
    private var windowWidth: CGFloat { isWide && !displaysLargeArtwork ? 600 : 320 }

    private var playerHeight: CGFloat { displaysLargeArtwork ? 320 : 154 }
    private var windowHeight: CGFloat { playerHeight + (showsSearch ? 300 : panel == nil ? 0 : 600) }

    var body: some View {
        Color.clear
            .frame(minWidth: 320, minHeight: 154)
            .overlay(alignment: .topLeading) {
                if showsSearch || panel != nil {
                    panelContent
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .padding(.top, playerHeight)
                }
            }
            .overlay(alignment: .topLeading) {
                Group {
                    if displaysLargeArtwork { expanded }
                    else { compact }
                }
                .frame(maxWidth: .infinity)
                .frame(height: playerHeight)
                .background { WindowDragRegion() }
                .overlay(alignment: .topTrailing) {
                    if !showsSearch { windowControls }
                }
            }
        .clipped()
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 17))
        .clipShape(RoundedRectangle(cornerRadius: 17))
        .background {
            MiniPlayerWindowSize(
                size: CGSize(width: windowWidth, height: windowHeight),
                minimumHeight: playerHeight + (showsSearch || panel != nil ? 180 : 0),
                animated: !reduceMotion,
                focusesSearch: showsSearch,
                showsWindowButtons: controlsVisible && !showsSearch,
                staysOnTop: staysOnTop,
                openImmersive: openImmersive
            )
        }
        .ignoresSafeArea()
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onExitCommand(perform: dismissTopLayer)
        .onChange(of: library.client?.sessionID) {
            showsVolume = false
            panel = nil
            showsSearch = false
        }
        .onChange(of: playback.canSetPlaybackOrder) { _, hasSong in
            if !hasSong && panel == .lyrics { panel = nil }
        }
        .focusedSceneValue(\.playbackPanelActions, PlaybackPanelActions(
            visible: showsSearch ? nil : panel,
            canShowQueue: library.client != nil,
            canShowLyrics: library.client != nil && playback.canSetPlaybackOrder,
            toggle: togglePanel
        ))
        .focusedSceneValue(\.librarySearchAction, librarySearchAction)
    }

    @ViewBuilder
    private var panelContent: some View {
        if let client = library.client {
            ZStack(alignment: .topLeading) {
                if let panel {
                    PlaybackPanel(kind: panel, client: client, playback: playback, miniPlayer: true)
                        .environment(library)
                        .id(panel)
                        .opacity(showsSearch ? 0 : 1)
                        .disabled(showsSearch)
                        .allowsHitTesting(!showsSearch)
                        .accessibilityHidden(showsSearch)
                }
                if showsSearch {
                    MiniPlayerSearch(client: client, library: library, playback: playback,
                                     close: { showsSearch = false }, fieldFocused: $searchFieldFocused)
                }
            }
        }
    }

    private func togglePanel(_ destination: PlaybackPanelKind) {
        guard library.client != nil, destination != .lyrics || playback.canSetPlaybackOrder else { return }
        showsVolume = false
        panel = !showsSearch && panel == destination ? nil : destination
        showsSearch = false
    }

    private var librarySearchAction: (() -> Void)? {
        guard library.client != nil else { return nil }
        return openSearch
    }

    private func openSearch() {
        showsVolume = false
        showsSearch = true
        searchFieldFocused = true
    }

    private func dismissTopLayer() {
        if showsVolume { showsVolume = false }
        else if showsSearch { showsSearch = false }
        else if panel != nil { panel = nil }
        else { dismissWindow(id: "mini-player") }
    }

    private var compact: some View {
        VStack(alignment: .leading, spacing: 0) {
            TrackLabel(library: library, playback: playback, size: 42, textSize: 16, textSpacing: 2, showsAlbum: true)
                .gesture(WindowDragGesture())
                .opacity(showsCompactControls ? 0 : 1)
                .allowsHitTesting(!showsCompactControls)
                .accessibilityHidden(showsCompactControls)
                .overlay {
                    if showsCompactControls { WindowDragRegion() }
                }
            Spacer(minLength: 8)
                .frame(maxWidth: .infinity)
                .background { WindowDragRegion() }
            playbackControls
        }
        .padding(.horizontal, 16)
        .padding(.top, 16)
        .padding(.bottom, 12)
    }

    private var expanded: some View {
        ZStack(alignment: .bottom) {
            Artwork(client: library.client, id: playback.current?.coverArt, size: 320, cornerRadius: 0,
                    placeholderSymbol: playback.isRadio ? "dot.radiowaves.left.and.right" : "music.note")
                .gesture(WindowDragGesture())
            VStack(alignment: .leading, spacing: 20) {
                TrackLabel(library: library, playback: playback, size: 0, textSize: 17,
                           textSpacing: 2, showsAlbum: true, showsArtwork: false)
                playbackControls
            }
            .padding(.horizontal, 16)
            .padding(.top, 46)
            .padding(.bottom, 13)
            .frame(maxWidth: .infinity)
            .background {
                LinearGradient(colors: [.clear, .black.opacity(0.64), .black.opacity(0.80)],
                               startPoint: .top, endPoint: .bottom)
            }
            .foregroundStyle(.white)
            .environment(\.colorScheme, .dark)
            .opacity(controlsVisible ? 1 : 0)
            .allowsHitTesting(controlsVisible)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: controlsVisible)
        }
    }

    private var playbackControls: some View {
        VStack(spacing: 0) {
            Timeline(playback: playback, stacked: true, miniPlayer: true)
                .id(playback.itemID)
            HStack {
                Button("随机播放", systemImage: "shuffle", action: playback.toggleShuffle)
                    .labelStyle(.iconOnly)
                    .buttonStyle(.plain)
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(playback.shuffled ? Color.pulse : Color.secondary)
                    .disabled(!playback.canSetPlaybackOrder)
                Spacer(minLength: 0)
                    .frame(height: 30)
                    .background { WindowDragRegion() }
                Transport(playback: playback, filled: false, spacing: 24 + (windowWidth - 320) * 0.15)
                Spacer(minLength: 0)
                    .frame(height: 30)
                    .background { WindowDragRegion() }
                RepeatPlaybackButton(playback: playback)
            }
        }
    }

    private var windowControls: some View {
        HStack(spacing: 8) {
            Menu {
                Button("搜索歌曲", systemImage: "magnifyingglass", action: openSearch)
                .disabled(library.client == nil)
                Button(displaysLargeArtwork ? "隐藏大插图" : "显示大插图") {
                    showsLargeArtwork = !displaysLargeArtwork
                    panel = nil
                }
                if !displaysLargeArtwork {
                    Button(isWide ? "缩窄迷你播放器" : "加宽迷你播放器") {
                        isWide.toggle()
                    }
                }
                Divider()
                Button("打开主窗口", systemImage: "arrow.up.right") { openWindow(id: "main") }
                Button("关闭迷你播放器", systemImage: "xmark") { dismissWindow(id: "mini-player") }
            } label: {
                Label("更多", systemImage: "ellipsis")
                    .frame(width: 36, height: 36)
                    .contentShape(Circle())
            }
            .menuIndicator(.hidden)
            .menuStyle(.borderlessButton)
            .fixedSize()
            .frame(width: 36, height: 36)
            .glassEffect(.regular, in: Circle())

            HStack(spacing: 0) {
                panelButton(.lyrics, symbol: "quote.bubble")
                    .disabled(library.client == nil || !playback.canSetPlaybackOrder)
                panelButton(.queue, symbol: "list.bullet")
                    .disabled(library.client == nil)
                PlaybackRoutePicker(playback: playback, normalOpacity: 0.78)
                    .frame(width: 27, height: 27)
                    .frame(width: 36, height: 28)
                    .help("隔空播放")
                Button("音量", systemImage: playback.volumeSymbol) {
                    showsVolume.toggle()
                }
                .frame(width: 36, height: 28)
                .popover(isPresented: $showsVolume, arrowEdge: .bottom) {
                    HStack(spacing: 8) {
                        PlayerVolumeSlider(playback: playback)
                            .frame(width: 91)
                        Button(playback.volume == 0 ? "取消静音" : "静音",
                               systemImage: playback.volumeSymbol, action: playback.toggleMute)
                            .labelStyle(.iconOnly)
                            .buttonStyle(.plain)
                            .font(.system(size: 16, weight: .semibold))
                            .frame(width: 26, height: 30)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                }
            }
            .padding(.leading, 3)
            .padding(.trailing, 6)
            .frame(height: 36)
            .glassEffect(.regular, in: Capsule())
        }
        .font(.system(size: 17, weight: .medium))
        .labelStyle(.iconOnly)
        .buttonStyle(.plain)
        .padding(8)
        .opacity(controlsVisible ? 1 : 0)
        .allowsHitTesting(controlsVisible)
    }

    private func panelButton(_ kind: PlaybackPanelKind, symbol: String) -> some View {
        let selected = panel == kind
        return Button {
            togglePanel(kind)
        } label: {
            Label(kind.title, systemImage: symbol)
                .foregroundStyle(selected ? Color.white : Color.primary)
                .frame(width: 32, height: 28)
                .background {
                    if selected {
                        Capsule().fill(Color(red: 1, green: 0.12, blue: 0.30))
                    } else if hoveredPanel == kind {
                        Capsule().fill(.primary.opacity(0.07))
                    }
                }
                .contentShape(Capsule())
                .frame(width: 36)
        }
        .onHover { hovering in
            if hovering { hoveredPanel = kind }
            else if hoveredPanel == kind { hoveredPanel = nil }
        }
        .accessibilityAddTraits(selected ? .isSelected : [])
        .disabled(library.client == nil || (kind == .lyrics && !playback.canSetPlaybackOrder))
    }
}

private struct MiniPlayerSearch: View {
    let client: Navidrome
    let library: Library
    let playback: Playback
    let close: () -> Void
    @LocalState private var draft = ""
    @LocalState private var response: SearchResponse?
    @LocalState private var attempt = 0
    @LocalState private var nextOffset: Int?
    @LocalState private var pageRequest: PageRequest?
    @LocalState private var pageIssue: String?
    @LocalState private var selectedSongID: String?
    @LocalState private var advanceAfterPage: String?
    @Binding var fieldFocused: Bool
    private let pageSize = 30

    private struct SearchRequest: Equatable {
        let query: String
        let downloadedRevision: Int?
        let attempt: Int
    }

    private struct SearchResponse {
        let request: SearchRequest
        let result: Result<[Song], Error>
    }

    private struct PageRequest: Equatable {
        let id = UUID()
        let search: SearchRequest
        let offset: Int
    }

    private var query: String { draft.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var request: SearchRequest {
        SearchRequest(query: query, downloadedRevision: library.downloadedMusicOnly ? library.downloadRevision : nil,
                      attempt: attempt)
    }

    var body: some View {
        let requested = request
        let result = response?.request == requested ? response?.result : nil
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                HStack(spacing: 7) {
                    Button("查找", systemImage: "magnifyingglass") { fieldFocused = true }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                    NativeLibrarySearchField(
                        prompt: requested.downloadedRevision == nil ? "搜索歌曲" : "搜索已下载歌曲",
                        text: $draft, focused: $fieldFocused,
                        onSubmit: { playResult(selectedSongID, for: requested) },
                        onMove: { moveSelection(for: requested, by: $0) == .handled },
                        onCancel: close
                    )
                    .frame(height: 20)
                    .reservesPlaybackKeys(while: fieldFocused)
                    if !draft.isEmpty {
                        LibraryFindClearButton {
                            draft = ""
                            fieldFocused = true
                        }
                    }
                }
                .font(MusicTypography.body)
                .padding(.horizontal, 10)
                .frame(height: 36)
                .glassEffect(.regular, in: Capsule())
                LibraryToolbarButton(title: "收起搜索", symbol: "xmark", action: close)
            }
            if case .failure(let error)? = result {
                Text(error.localizedDescription).font(.caption).foregroundStyle(.secondary)
                Button("重试") { attempt += 1 }
            } else if !requested.query.isEmpty && result == nil {
                ProgressView().controlSize(.small)
            } else if case .success(let songs)? = result {
                if songs.isEmpty {
                    Text("未找到歌曲").font(.caption).foregroundStyle(.secondary)
                }
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(spacing: 0) {
                            LazyVStack(alignment: .leading, spacing: 0) {
                                ForEach(songs) { song in
                                    Button {
                                        playResult(song.id, for: requested)
                                    } label: {
                                        HStack(spacing: 8) {
                                            Artwork(client: client, id: song.coverArt, size: 30)
                                            VStack(alignment: .leading, spacing: 2) {
                                                Text(song.title).font(MusicTypography.itemTitle).lineLimit(1)
                                                Text(song.artist ?? "").font(MusicTypography.metadata)
                                                    .foregroundStyle(.secondary).lineLimit(1)
                                            }
                                            Spacer(minLength: 0)
                                        }
                                        .padding(.vertical, 5)
                                        .padding(.horizontal, 6)
                                        .background(selectedSongID == song.id ? Color.primary.opacity(0.10) : Color.clear,
                                                    in: RoundedRectangle(cornerRadius: 7))
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityAddTraits(selectedSongID == song.id ? .isSelected : [])
                                }
                            }
                            if pageIssue != nil || pageRequest != nil {
                                ZStack {
                                    if let pageIssue {
                                        Button("重试加载更多", systemImage: "arrow.clockwise") { requestMore(requested) }
                                            .buttonStyle(.glass)
                                            .help(pageIssue)
                                            .accessibilityHint(pageIssue)
                                    } else {
                                        ProgressView()
                                            .controlSize(.small)
                                            .accessibilityLabel("正在加载更多歌曲")
                                    }
                                }
                                .frame(maxWidth: .infinity)
                                .frame(height: 36)
                            }
                        }
                    }
                    .modifier(ScrollPageTrigger(page: nextOffset ?? 0,
                                                enabled: nextOffset != nil && pageRequest == nil && pageIssue == nil) {
                        requestMore(requested)
                    })
                    .onChange(of: selectedSongID) {
                        if let selectedSongID { proxy.scrollTo(selectedSongID) }
                    }
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onAppear { fieldFocused = true }
        .task(id: pageRequest) { [pageRequest] in
            if let pageRequest { await loadMore(pageRequest) }
        }
        .task(id: requested) {
            guard !Task.isCancelled, request == requested else { return }
            response = nil
            selectedSongID = nil
            advanceAfterPage = nil
            nextOffset = nil
            pageRequest = nil
            pageIssue = nil
            guard !requested.query.isEmpty else { return }
            do {
                try await Task.sleep(for: .milliseconds(220))
                let results: [Song]
                if requested.downloadedRevision != nil {
                    results = OfflineAudio.search(requested.query, using: client).song ?? []
                } else {
                    results = try await client.songs(offset: 0, count: pageSize, query: requested.query)
                }
                try Task.checkCancellation()
                guard request == requested else { return }
                var seen = Set<String>()
                response = SearchResponse(request: requested, result: .success(results.filter { seen.insert($0.id).inserted }))
                if requested.downloadedRevision == nil, results.count == pageSize { nextOffset = results.count }
            } catch {
                guard !Task.isCancelled, request == requested else { return }
                response = SearchResponse(request: requested, result: .failure(error))
            }
        }
    }

    private func currentSongs(for search: SearchRequest) -> [Song]? {
        guard request == search, response?.request == search,
              library.client?.sessionID == client.sessionID,
              case .success(let songs)? = response?.result else { return nil }
        return songs
    }

    private func playResult(_ songID: String?, for search: SearchRequest) {
        guard let songs = currentSongs(for: search), !songs.isEmpty else { return }
        let index: Int
        if let songID {
            guard let match = songs.firstIndex(where: { $0.id == songID }) else { return }
            index = match
        } else {
            index = songs.startIndex
        }
        advanceAfterPage = nil
        selectedSongID = songs[index].id
        playback.play(songs, at: index, using: client)
    }

    private func moveSelection(for search: SearchRequest, by offset: Int) -> KeyPress.Result {
        guard let songs = currentSongs(for: search), !songs.isEmpty else { return .ignored }
        let current = songs.firstIndex { $0.id == selectedSongID }
        if offset > 0, current == songs.count - 1, nextOffset != nil, pageIssue == nil {
            advanceAfterPage = selectedSongID
            requestMore(search)
            return .handled
        }
        advanceAfterPage = nil
        let index = current.map { min(songs.count - 1, max(0, $0 + offset)) }
            ?? (offset > 0 ? 0 : songs.count - 1)
        selectedSongID = songs[index].id
        return .handled
    }

    private func requestMore(_ search: SearchRequest) {
        guard search == request, search.downloadedRevision == nil,
              pageRequest == nil, let nextOffset else { return }
        pageIssue = nil
        pageRequest = PageRequest(search: search, offset: nextOffset)
    }

    private func loadMore(_ page: PageRequest) async {
        defer {
            if pageRequest == page {
                pageRequest = nil
                advanceAfterPage = nil
            }
        }
        var offset = page.offset
        do {
            for _ in 0..<3 {
                let results = try await client.songs(offset: offset, count: pageSize, query: page.search.query)
                try Task.checkCancellation()
                guard pageRequest == page, let songs = currentSongs(for: page.search) else { return }
                var seen = Set(songs.map(\.id))
                let additions = results.filter { seen.insert($0.id).inserted }
                offset += results.count
                nextOffset = results.count == pageSize ? offset : nil
                if !additions.isEmpty {
                    response = SearchResponse(request: page.search, result: .success(songs + additions))
                    if let anchor = advanceAfterPage, anchor == selectedSongID {
                        selectedSongID = additions.first?.id
                    }
                    return
                }
                if nextOffset == nil { return }
            }
            pageIssue = "连续几页没有新歌曲。可重试以继续加载。"
        } catch {
            if !Task.isCancelled, request == page.search, pageRequest == page {
                pageIssue = error.localizedDescription
            }
        }
    }
}

private struct MiniPlayerWindowSize: NSViewRepresentable {
    let size: CGSize
    let minimumHeight: CGFloat
    let animated: Bool
    let focusesSearch: Bool
    let showsWindowButtons: Bool
    let staysOnTop: Bool
    let openImmersive: (() -> Void)?

    func makeNSView(context: Context) -> Anchor { Anchor() }

    func updateNSView(_ view: Anchor, context: Context) {
        view.configure(size: size, minimumHeight: minimumHeight, animated: animated, focusesSearch: focusesSearch)
        view.showsWindowButtons = showsWindowButtons
        view.staysOnTop = staysOnTop
        view.openImmersive = openImmersive
    }

    static func targetFrame(size: CGSize, minimumHeight: CGFloat, topLeading: CGPoint,
                            visibleFrame: CGRect?) -> CGRect {
        var frame = CGRect(x: topLeading.x, y: topLeading.y - size.height,
                           width: size.width, height: size.height)
        if let visibleFrame, !visibleFrame.isEmpty {
            frame.size.width = min(frame.width, visibleFrame.width)
            frame.origin.x = max(visibleFrame.minX, min(frame.minX, visibleFrame.maxX - frame.width))
            let visibleTop = min(topLeading.y, visibleFrame.maxY)
            let availableBelow = visibleTop - visibleFrame.minY
            frame.size.height = min(frame.height, max(minimumHeight, availableBelow), visibleFrame.height)
            frame.origin.y = max(visibleFrame.minY, visibleTop - frame.height)
        }
        return frame
    }

    final class Anchor: NSView {
        private var size: CGSize = .zero
        private weak var attachedMiniWindow: NSWindow?
        private var animated = false
        private var minimumHeight: CGFloat = 154
        private var focusesSearch = false
        private var needsSearchFocus = false
        private var appliedSize: CGSize?
        private var appliedMinimumHeight: CGFloat?
        private var appliedVisibleFrame: CGRect?
        private var appliedDisplayID: NSNumber?
        private var lastTarget: CGRect?
        private var preferredTopLeading: CGPoint?
        var openImmersive: (() -> Void)? {
            didSet { updateWindowButtons() }
        }
        var staysOnTop = false {
            didSet {
                if staysOnTop != oldValue { updateWindowLevel() }
            }
        }
        var showsWindowButtons = false {
            didSet {
                if showsWindowButtons != oldValue { updateWindowButtons() }
            }
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            appliedSize = nil
            appliedMinimumHeight = nil
            appliedVisibleFrame = nil
            appliedDisplayID = nil
            let center = NotificationCenter.default
            center.removeObserver(self, name: NSWindow.didChangeScreenNotification, object: nil)
            center.removeObserver(self, name: NSApplication.didChangeScreenParametersNotification, object: nil)
            lastTarget = nil
            preferredTopLeading = nil
            if CompactPlayerWindow.nativeWindow === attachedMiniWindow {
                CompactPlayerWindow.nativeWindow = nil
            }
            attachedMiniWindow = window
            if let window {
                CompactPlayerWindow.nativeWindow = window
                center.addObserver(self, selector: #selector(screenGeometryDidChange(_:)),
                                   name: NSWindow.didChangeScreenNotification, object: window)
                center.addObserver(self, selector: #selector(screenGeometryDidChange(_:)),
                                   name: NSApplication.didChangeScreenParametersNotification, object: nil)
                window.titleVisibility = .hidden
                window.titlebarAppearsTransparent = true
                window.titlebarSeparatorStyle = .none
                updateWindowButtons()
                updateWindowLevel()
                window.isOpaque = false
                window.backgroundColor = .clear
                needsSearchFocus = focusesSearch
            }
            scheduleResize()
        }

        private func updateWindowButtons() {
            window?.standardWindowButton(.closeButton)?.isHidden = !showsWindowButtons
            window?.standardWindowButton(.miniaturizeButton)?.isHidden = !showsWindowButtons
            if let zoom = window?.standardWindowButton(.zoomButton) {
                zoom.isHidden = !showsWindowButtons
                zoom.target = self
                zoom.action = #selector(showImmersivePlayback)
                zoom.isEnabled = openImmersive != nil
            }
        }

        @objc private func showImmersivePlayback() {
            openImmersive?()
        }

        private func updateWindowLevel() {
            window?.level = staysOnTop ? .floating : .normal
        }

        func configure(size: CGSize, minimumHeight: CGFloat, animated: Bool, focusesSearch: Bool) {
            guard self.size != size || self.minimumHeight != minimumHeight || self.animated != animated ||
                    self.focusesSearch != focusesSearch else { return }
            if self.focusesSearch != focusesSearch { needsSearchFocus = focusesSearch }
            self.focusesSearch = focusesSearch
            self.size = size
            self.minimumHeight = minimumHeight
            self.animated = animated
            scheduleResize()
        }

        @objc private func screenGeometryDidChange(_ notification: Notification) {
            scheduleResize()
        }

        private func scheduleResize() {
            DispatchQueue.main.async { [weak self] in self?.resize() }
        }

        private func resize() {
            guard let window, size != .zero else { return }
            if needsSearchFocus {
                needsSearchFocus = false
                window.makeKey()
            }
            let screen = window.screen
            let visibleFrame = screen?.visibleFrame
            let displayID = screen?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
            let sameDisplayAreaChanged = appliedSize != nil && appliedDisplayID == displayID &&
                appliedVisibleFrame != visibleFrame
            guard appliedSize != size || appliedMinimumHeight != minimumHeight ||
                    appliedVisibleFrame != visibleFrame || appliedDisplayID != displayID else { return }
            let animate = animated && appliedSize != nil
            appliedSize = size
            appliedMinimumHeight = minimumHeight
            appliedVisibleFrame = visibleFrame
            appliedDisplayID = displayID
            let oldFrame = window.frame
            let currentTopLeading = CGPoint(x: oldFrame.minX, y: oldFrame.maxY)
            // A screen-edge clamp can temporarily move the top of the window.
            // A changed usable area on the same display can also move the window.
            if !sameDisplayAreaChanged, let lastTarget,
               abs(currentTopLeading.x - lastTarget.minX) > 1 ||
               abs(currentTopLeading.y - lastTarget.maxY) > 1 {
                preferredTopLeading = currentTopLeading
            }
            let topLeading = preferredTopLeading ?? currentTopLeading
            preferredTopLeading = topLeading
            let target = MiniPlayerWindowSize.targetFrame(size: size, minimumHeight: minimumHeight,
                                                         topLeading: topLeading, visibleFrame: visibleFrame)
            lastTarget = target
            if target != oldFrame {
                window.setFrame(target, display: true, animate: animate)
            }
        }
    }
}

private struct TrackLabel: View {
    let library: Library
    let playback: Playback
    let size: CGFloat
    var textSize: CGFloat = 13
    var textSpacing: CGFloat = 3
    var artworkSpacing: CGFloat = 10
    var showsAlbum = false
    var showsArtwork = true
    var open: (() -> Void)? = nil
    var openMiniPlayer: (() -> Void)? = nil
    var showsArtworkHover = false
    var showsFavoriteOnHover = false
    var showsLiveStatus = false
    var favorite: ((Song) -> Void)? = nil
    @LocalState private var hoveringArtwork = false
    @LocalState private var artworkModifiers: EventModifiers = []
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var favoriteFocused: Bool

    private var artworkHoverSymbol: String {
        if artworkModifiers.contains(.option) { return "pip.enter" }
        if artworkModifiers.contains(.command) { return "arrow.up.right.square" }
        return "arrow.down.left.and.arrow.up.right"
    }

    private var subtitle: String {
        if let issue = playback.issue { return issue }
        if showsLiveStatus, let status = playback.liveStreamStatus {
            if playback.radioProgramTitle != nil, let station = playback.displayArtist {
                return "\(station) · \(status)"
            }
            return status
        }
        if playback.radioProgramTitle != nil { return playback.displayArtist ?? "直播电台" }
        guard let song = playback.current else { return "Pulse" }
        if showsAlbum, let artist = song.artist, let album = song.album, !album.isEmpty {
            return "\(artist) — \(album)"
        }
        return song.artist ?? song.album ?? "Pulse"
    }

    var body: some View {
        let title = playback.displayTitle ?? "暂无播放"
        HStack(spacing: artworkSpacing) {
            if showsArtwork {
                let highlighted = showsArtworkHover && hoveringArtwork && open != nil
                trackLink(accessibilityLabel: "打开正在播放") {
                    Artwork(client: library.client, id: playback.current?.coverArt, size: size,
                            placeholderSymbol: playback.isRadio ? "dot.radiowaves.left.and.right" : "music.note")
                        .overlay {
                            if highlighted {
                                RoundedRectangle(cornerRadius: size / 6)
                                    .fill(.black.opacity(0.18))
                                Image(systemName: artworkHoverSymbol)
                                    .font(.system(size: size * 0.5, weight: .regular))
                                    .foregroundStyle(.white)
                                    .accessibilityHidden(true)
                            }
                        }
                        .scaleEffect(highlighted && !reduceMotion ? 1.08 : 1)
                        .shadow(color: .black.opacity(highlighted ? 0.28 : 0), radius: 3, y: 3)
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: highlighted)
                }
                .onHover { hoveringArtwork = $0 }
                .onModifierKeysChanged(mask: [.command, .option]) { _, new in
                    artworkModifiers = new
                }
                .contextMenu {
                    if let openMiniPlayer {
                        Button("迷你播放器", action: openMiniPlayer)
                        if let open { Button("沉浸播放", action: open) }
                    }
                }
            }
            VStack(alignment: .leading, spacing: textSpacing) {
                HStack(spacing: showsArtworkHover ? 2 : 4) {
                    trackLink {
                        Text(title)
                            .font(.system(size: textSize, weight: .semibold))
                            .lineLimit(1)
                            .offset(y: showsArtworkHover ? 1 : 0)
                    }
                    .help(title)
                    if let favorite, let song = playback.current, !playback.isRadio, library.client != nil {
                        favoriteButton(song, action: favorite)
                    }
                }
                trackLink {
                    Text(subtitle)
                        .font(.system(size: textSize - 1))
                        .foregroundStyle(playback.issue == nil ? (showsAlbum ? Color.primary : .secondary) : Color.pulse)
                        .lineLimit(1)
                        .help(subtitle)
                }
            }
        }
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private func trackLink<Content: View>(accessibilityLabel: String? = nil, @ViewBuilder content: () -> Content) -> some View {
        if let open {
            if let accessibilityLabel {
                Button(action: open, label: content)
                    .buttonStyle(.plain)
                    .accessibilityLabel(accessibilityLabel)
            } else {
                Button(action: open, label: content)
                    .buttonStyle(.plain)
            }
        } else {
            content()
        }
    }

    private func favoriteButton(_ song: Song, action: @escaping (Song) -> Void) -> some View {
        let selected = library.isSongFavorite(song)
        let visible = selected || showsFavoriteOnHover || hoveringArtwork || favoriteFocused
        let label = selected ? "取消喜爱" : "喜爱"
        return Button {
            action(song)
        } label: {
            Image(systemName: selected ? "star.fill" : "star")
                .font(.system(size: showsArtworkHover ? 9 : 10, weight: .medium))
                .foregroundStyle(selected ? Color.pulse : .playerQuietGlyph)
                .offset(x: showsArtworkHover ? -1.5 : 0, y: showsArtworkHover ? 0.5 : 0)
                .frame(width: 15, height: 15)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focused($favoriteFocused)
        .opacity(visible ? 1 : 0)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: visible)
        .allowsHitTesting(visible)
        .disabled(!library.canEditFavorites)
        .accessibilityLabel(label)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .help(label)
    }
}

struct RepeatPlaybackButton: View {
    let playback: Playback
    var compact = false
    var symbolSize: CGFloat? = nil

    var body: some View {
        let mode = playback.repeatMode
        Button(action: playback.cycleRepeatMode) {
            Image(systemName: mode == .one ? "repeat.1" : "repeat")
                .font(.system(size: symbolSize ?? (compact ? 11.5 : 13), weight: .semibold))
                .foregroundStyle(mode == .off ? (compact ? Color.playerQuietGlyph : .secondary) : .pulse)
                .frame(width: compact ? 21 : 19, height: 30)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!playback.canSetPlaybackOrder)
        .help(mode.controlTitle)
        .accessibilityLabel("重复播放")
        .accessibilityValue(mode.menuTitle)
    }
}

struct Transport: View {
    let playback: Playback
    var filled = true
    var spacing: CGFloat = 12
    var enlarged = false
    var compact = false

    var body: some View {
        HStack(spacing: spacing) {
            control(filled ? "backward.end.fill" : "backward.fill", "上一首", action: playback.previous)
                .disabled(playback.current == nil || playback.isRadio)
            control(playback.playing || playback.waiting ? "pause.fill" : "play.fill",
                    playback.playing || playback.waiting ? "暂停" : "播放", prominent: true, action: playback.toggle)
                .disabled(playback.current == nil)
            control(filled ? "forward.end.fill" : "forward.fill", "下一首", action: playback.next)
                .disabled(!playback.canAdvance)
        }
    }

    private func control(_ icon: String, _ label: String, prominent: Bool = false, action: @escaping () -> Void) -> some View {
        let standardSize: CGFloat = prominent ? (filled ? 15 : enlarged ? 44 : 31) : (filled ? 12 : enlarged ? 30 : 23)
        let compactSize: CGFloat = prominent ? (icon == "pause.fill" ? 24.5 : 22) : 14
        return Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: compact ? compactSize : standardSize, weight: .semibold))
                .foregroundStyle(prominent && filled ? Color.white : (compact ? .playerGlyph : .primary))
                .frame(width: compact ? 26 : enlarged ? 48 : filled && !prominent ? 23 : 34,
                       height: compact ? 32 : enlarged ? 56 : filled && !prominent ? 23 : 40)
                .background(prominent && filled ? Color.pulse : .clear, in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(label)
    }
}

private extension Playback {
    var liveStreamStatus: String? {
        guard isRadio, !isDirectStream || duration <= 0 else { return nil }
        if !isDirectStream, let station {
            return RadioStationPresentation(station, playback: self).status
        }
        if issue != nil { return "连接失败" }
        if waiting { return "正在连接" }
        return playing ? "正在直播" : "已暂停"
    }
}

struct Timeline: View {
    let playback: Playback
    var stacked = false
    var miniPlayer = false
    @LocalState private var scrub: Double?
    @LocalState private var dragging = false
    @GestureState private var immersivePreview: Double?
    @AppStorage("immersiveShowsTotalTime") private var immersiveShowsTotalTime = false
    @AppStorage("miniPlayerShowsTotalTime") private var miniPlayerShowsTotalTime = true

    private var showsTotalTime: Bool { miniPlayer ? miniPlayerShowsTotalTime : immersiveShowsTotalTime }

    private var position: Double { immersivePreview ?? scrub ?? playback.elapsed }

    var body: some View {
        Group {
            if let liveStatus = playback.liveStreamStatus {
                Label(liveStatus, systemImage: "dot.radiowaves.left.and.right")
                    .frame(maxWidth: .infinity, minHeight: stacked ? 29 : nil, alignment: .leading)
            } else if stacked {
                VStack(spacing: 2) {
                    immersiveSlider
                        .offset(y: miniPlayer ? 0.5 : 0)
                    HStack {
                        Text(clockText(position))
                        Spacer()
                        Button {
                            if miniPlayer { miniPlayerShowsTotalTime.toggle() }
                            else { immersiveShowsTotalTime.toggle() }
                        } label: {
                            Text(showsTotalTime ? clockText(playback.duration)
                                 : "−" + clockText(max(0, playback.duration - position)))
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(showsTotalTime ? "总时长" : "剩余时间")
                        .accessibilityValue(clockText(showsTotalTime ? playback.duration
                                                      : max(0, playback.duration - position)))
                        .help(showsTotalTime ? "显示剩余时间" : "显示总时长")
                        .disabled(playback.duration <= 0)
                    }
                    .offset(y: miniPlayer ? 4 : 0)
                }
            } else {
                HStack(spacing: 7) {
                    Text(clockText(position))
                    slider
                    Text(clockText(playback.duration))
                }
            }
        }
        .font(.caption2.monospacedDigit())
        .foregroundStyle(.secondary)
        .onChange(of: playback.itemID) {
            scrub = nil
            dragging = false
        }
    }

    private var immersiveSlider: some View {
        let itemID = playback.itemID
        return GeometryReader { geometry in
            PlayerLevelTrack(fraction: playback.canSeek ? position / playback.duration : 0,
                             ink: miniPlayer ? .playerGlyph : .white,
                             height: immersivePreview == nil ? (miniPlayer ? 5 : 6) : 8,
                             fillOpacity: miniPlayer ? 0.65 : 0.62,
                             trackOpacity: miniPlayer ? 0.12 : 0.22)
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .updating($immersivePreview) { value, preview, _ in
                            preview = scrubTime(at: value.location.x, width: geometry.size.width, itemID: itemID)
                        }
                        .onEnded { value in
                            if let time = scrubTime(at: value.location.x, width: geometry.size.width, itemID: itemID) {
                                playback.seek(time, precisely: true)
                            }
                        }
                )
        }
        .frame(height: 14)
        .focusable(playback.canSeek)
        .focusEffectDisabled(miniPlayer)
        .reservesPlaybackKeys()
        .onKeyPress(keys: [.leftArrow, .rightArrow], phases: [.down, .repeat]) { press in
            guard press.modifiers.isEmpty, playback.canSeek, playback.itemID == itemID else { return .ignored }
            let offset: Double = press.key == .leftArrow ? -5 : 5
            playback.seek(playback.elapsed + offset, precisely: true)
            return .handled
        }
        .disabled(!playback.canSeek)
        .accessibilityRepresentation {
            Slider(value: Binding(
                get: { min(max(position, range.lowerBound), range.upperBound) },
                set: { if playback.itemID == itemID { playback.seek($0, precisely: true) } }
            ), in: range) {
                Text("播放进度")
            }
            .accessibilityValue(spokenPlaybackPosition(position, duration: playback.duration))
            .disabled(!playback.canSeek)
        }
    }

    private func scrubTime(at x: CGFloat, width: CGFloat, itemID: UUID) -> Double? {
        guard playback.canSeek, playback.itemID == itemID, width > 0 else { return nil }
        return playback.clampedSeekPosition(playback.duration * min(1, max(0, x / width)))
    }

    private var slider: some View {
        let itemID = playback.itemID
        return Slider(
            value: Binding(
                get: { min(max(scrub ?? playback.elapsed, range.lowerBound), range.upperBound) },
                set: { value in
                    guard playback.itemID == itemID else { return }
                    if dragging { scrub = value } else { playback.seek(value) }
                }
            ),
            in: range,
            onEditingChanged: { editing in
                guard playback.itemID == itemID else { return }
                dragging = editing
                if !editing, let scrub {
                    playback.seek(scrub)
                    self.scrub = nil
                }
            }
        ) {
            Text("播放进度")
        }
        .labelsHidden()
        .accessibilityValue(spokenPlaybackPosition(position, duration: playback.duration))
        .reservesPlaybackKeys()
        .disabled(!playback.canSeek)
    }

    private var range: ClosedRange<Double> { playback.canSeek ? playback.seekRange : 0...1 }
}

struct ConnectionForm: View {
    let library: Library
    let playback: Playback
    @Environment(\.dismiss) private var dismiss
    @LocalState private var address = ""
    @LocalState private var username = ""
    @LocalState private var password = ""
    @LocalState private var rememberPassword = true
    @LocalState private var issue: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("连接 Navidrome").font(.title2.bold())
            Text("输入服务器地址和你的 Navidrome 账号。")
                .foregroundStyle(.secondary)
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 12) {
                GridRow {
                    Text("服务器")
                    TextField("服务器", text: $address).labelsHidden()
                        .reservesPlaybackKeys()
                }
                GridRow {
                    Text("用户名")
                    TextField("用户名", text: $username).labelsHidden()
                        .reservesPlaybackKeys()
                }
                GridRow {
                    Text("密码")
                    SecureField("密码", text: $password).labelsHidden()
                        .reservesPlaybackKeys()
                }
            }
            .textFieldStyle(.roundedBorder)
            .disabled(library.busy)
            VStack(alignment: .leading, spacing: 5) {
                Toggle("在钥匙串中记住密码", isOn: $rememberPassword)
                    .toggleStyle(.checkbox)
                if !rememberPassword {
                    Text("仅在本次运行中使用此密码。")
                        .font(MusicTypography.metadata)
                        .foregroundStyle(.secondary)
                }
            }
            .disabled(library.busy)
            if let issue {
                Text(issue).font(.callout).foregroundStyle(Color.pulse)
                    .textSelection(.enabled)
            }
            HStack {
                if library.client != nil {
                    Button("断开连接", role: .destructive, action: disconnect)
                        .disabled(library.busy)
                }
                Spacer()
                if library.busy { ProgressView().controlSize(.small) }
                Button("取消") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .disabled(library.busy)
                Button("连接", action: connect)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(library.busy || username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || password.isEmpty)
            }
        }
        .padding(24)
        .frame(width: 450)
        .interactiveDismissDisabled(library.busy)
        .onAppear {
            address = library.address
            username = library.username
            rememberPassword = !library.sessionOnlyConnection
        }
    }

    private func connect() {
        Task {
            guard !library.busy else { return }
            issue = nil
            do {
                try await library.connect(address: address,
                                          username: username.trimmingCharacters(in: .whitespacesAndNewlines),
                                          password: password,
                                          rememberPassword: rememberPassword)
                playback.resetForConnection(sessionOnly: library.sessionOnlyConnection)
                dismiss()
            } catch {
                issue = error.localizedDescription
            }
        }
    }

    private func disconnect() {
        Task {
            guard !library.busy else { return }
            issue = nil
            do {
                try await library.disconnect()
                playback.resetForConnection(sessionOnly: false)
                dismiss()
            } catch {
                issue = error.localizedDescription
            }
        }
    }
}
