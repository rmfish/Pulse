import SwiftUI

// Use the property wrapper so Command Line Tools can build without SwiftUIMacros.
typealias LocalState<Value> = SwiftUI.State<Value>

enum PlaybackPresentation {
    case immersive, fullScreen
}

@main
struct PulseApp: App {
    static let minimumMainWindowWidth: CGFloat = 970

    @LocalState private var library = Library()
    @LocalState private var playback = Playback(integratesSystemControls: true)
    @LocalState private var pendingSongReveal: SongRevealRequest?
    @LocalState private var songLocation: SongLocationRequest?
    @LocalState private var showsStreamURL = false
    @LocalState private var miniPlayerVisible = false
    @LocalState private var miniPlayerIsKey = false
    @LocalState private var pendingMiniPlayerSwitch = false
    @LocalState private var mainWindowHiddenForMiniPlayer = false
    @LocalState private var playbackPresentation: PlaybackPresentation?
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissWindow) private var dismissWindow

    private var currentEntryForReveal: QueueEntry? {
        guard let client = library.client,
              let entry = playback.currentLibraryQueueEntry(using: client) else { return nil }
        guard !library.restoredOffline || OfflineAudio.file(for: entry.song, using: client) != nil else { return nil }
        return entry
    }

    var body: some Scene {
        Window("Pulse", id: "main") {
            LibraryView(library: library, playback: playback, pendingSongReveal: $pendingSongReveal,
                        externalSongLocation: $songLocation,
                        playbackPresentation: $playbackPresentation)
                .frame(minWidth: Self.minimumMainWindowWidth, minHeight: 540)
                .task { await restorePlayback() }
                .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { note in
                    guard let window = note.object as? NSWindow, window === mainWindow else { return }
                    mainWindowHiddenForMiniPlayer = false
                }
                .sheet(isPresented: $showsStreamURL) {
                    StreamURLSheet(playback: playback)
                }
        }
        .windowStyle(.hiddenTitleBar)
        .windowBackgroundDragBehavior(.disabled)
        .defaultSize(width: 1200, height: 840)
        .windowResizability(.contentMinSize)
        .commands {
            CommandGroup(after: .windowArrangement) {
                Button("打开主窗口") {
                    pendingMiniPlayerSwitch = false
                    openWindow(id: "main")
                }
                    .keyboardShortcut("0", modifiers: .command)
                Button(miniPlayerVisible ? "关闭迷你播放器" : "迷你播放器") {
                    pendingMiniPlayerSwitch = false
                    if miniPlayerVisible { dismissWindow(id: "mini-player") }
                    else { openWindow(id: "mini-player") }
                }
                .keyboardShortcut("m", modifiers: [.command, .option])
                Button("活动") { openWindow(id: "download-activity") }
                    .keyboardShortcut("l", modifiers: [.command, .option])
                Button(switchesBackToMainWindow ? "切换到主窗口" : "切换到迷你播放器",
                       action: switchPlayerWindow)
                    .keyboardShortcut("m", modifiers: [.command, .shift])
                    .disabled(playback.current == nil && !switchesBackToMainWindow)
                ImmersiveWindowCommand(canOpen: canOpenImmersivePlayback) { openPlayback(.immersive) }
            }
            PlaybackPanelMenu(library: library)
            SongInfoMenu()
            TrackSelectionMenu()
            PlaylistCreationMenu(openStream: {
                showsStreamURL = true
                openWindow(id: "main")
            })
            CommandMenu("控制") {
                PlaybackTransportCommands(playback: playback)
                Button("快退 5 秒") { playback.seek(playback.elapsed - 5) }
                    .keyboardShortcut(.leftArrow, modifiers: [.command, .option])
                    .disabled(!playback.canSeek)
                Button("快进 5 秒") { playback.seek(playback.elapsed + 5) }
                    .keyboardShortcut(.rightArrow, modifiers: [.command, .option])
                    .disabled(!playback.canSeek)
                Divider()
                Button("前往当前歌曲") {
                    guard let client = library.client, let entry = currentEntryForReveal else { return }
                    let song = entry.song
                    if library.downloadedMusicOnly, OfflineAudio.file(for: song, using: client) == nil {
                        library.selectMusicScope(downloadedOnly: false)
                    }
                    pendingSongReveal = SongRevealRequest(song: song, albumTrack: entry.albumTrack,
                                                          sessionID: client.sessionID)
                    openWindow(id: "main")
                }
                .keyboardShortcut("l", modifiers: .command)
                .disabled(currentEntryForReveal == nil)
                Divider()
                Button("提高音量") { playback.adjustVolume(by: 0.1) }
                    .keyboardShortcut(.upArrow, modifiers: .command)
                    .disabled(playback.volume >= 1)
                Button("将音量设为最大") { playback.volume = 1 }
                    .keyboardShortcut(.upArrow, modifiers: [.command, .shift])
                    .disabled(playback.volume >= 1)
                Button("降低音量") { playback.adjustVolume(by: -0.1) }
                    .keyboardShortcut(.downArrow, modifiers: .command)
                    .disabled(playback.volume <= 0)
                Button("将音量设为最小") { playback.volume = 0 }
                    .keyboardShortcut(.downArrow, modifiers: [.command, .shift])
                    .disabled(playback.volume <= 0)
                Divider()
                Menu("随机播放") {
                    Picker("状态", selection: Binding(get: { playback.shuffled }, set: { enabled in
                        if enabled != playback.shuffled { playback.toggleShuffle() }
                    })) {
                        Text("打开").tag(true)
                        Text("关闭").tag(false)
                    }
                    .pickerStyle(.inline)
                    Divider()
                    Picker("顺序", selection: Binding(get: { playback.shuffleMode },
                                                      set: { playback.setShuffleMode($0) })) {
                        ForEach(PlaybackShuffleMode.allCases) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                    .pickerStyle(.inline)
                }
                .disabled(!playback.canSetPlaybackOrder)
                Menu("重复播放") {
                    Picker("状态", selection: Binding(get: { playback.repeatMode },
                                                      set: { playback.setRepeatMode($0) })) {
                        ForEach(PlaybackRepeatMode.allCases) { mode in
                            Text(mode.menuTitle).tag(mode)
                        }
                    }
                    .pickerStyle(.inline)
                }
                .disabled(!playback.canSetPlaybackOrder)
                Divider()
                LibraryBackCommand()
            }
        }

        miniPlayerScene

        WindowGroup("播放列表", id: "playlist-detail", for: PlaylistWindowRequest.self) { $request in
            Group {
                if let request, let client = library.client, request.sessionID == client.sessionID {
                    PlaylistDetail(client: client, playback: playback, playlistID: request.playlistID,
                                   reveal: nil, back: nil) {
                        dismissWindow(id: "playlist-detail", value: request)
                    }
                    .environment(library)
                    .environment(\.openCreatedPlaylist, { playlist, _ in
                        guard library.client?.sessionID == request.sessionID else { return }
                        openWindow(id: "playlist-detail", value: PlaylistWindowRequest(
                            sessionID: request.sessionID, playlistID: playlist.id
                        ))
                    })
                    .environment(\.showSongInLibrary, { song, location in
                        songLocation = SongLocationRequest(song: song, location: location)
                        openWindow(id: "main")
                    })
                    .environment(\.showPlaybackSongLocation, { location in
                        guard library.client?.sessionID == request.sessionID else { return }
                        songLocation = location
                        openWindow(id: "main")
                    })
                } else {
                    ContentUnavailableView("播放列表不可用", systemImage: "music.note.list")
                }
            }
            .frame(minWidth: 480, minHeight: 400)
            .tint(.pulse)
        }
        .defaultSize(width: 900, height: 680)

        Window("活动", id: "download-activity") {
            DownloadActivityView(library: library)
        }
        .defaultSize(width: 380, height: 878)
        .windowResizability(.contentSize)

        Settings {
            PulseSettings(library: library, playback: playback)
                .task { await restorePlayback() }
        }
        .windowResizability(.contentSize)

        MenuBarExtra {
            MenuBarPlayer(library: library, playback: playback)
                .task {
                    await restorePlayback()
                    if let client = library.client, library.favorites == nil {
                        await library.loadFavorites(using: client)
                    }
                }
        } label: {
            Image(systemName: playback.playing ? "waveform" : "music.note")
                .accessibilityLabel("Pulse")
        }
        .menuBarExtraStyle(.window)
    }

    private var miniPlayerScene: some Scene {
        let openImmersive: (() -> Void)? = canOpenImmersivePlayback ? { openPlayback(.fullScreen) } : nil
        return Window("迷你播放器", id: "mini-player") {
            CompactPlayerWindow(library: library, playback: playback,
                                openImmersive: openImmersive)
                .modifier(QueueDropTarget(library: library, playback: playback))
                .environment(\.showPlaybackSongLocation, { request in
                    songLocation = request
                    openWindow(id: "main")
                })
                .environment(\.showSongInLibrary, { song, location in
                    songLocation = SongLocationRequest(song: song, location: location)
                    openWindow(id: "main")
                })
                .onAppear {
                    miniPlayerVisible = true
                    DispatchQueue.main.async {
                        miniPlayerIsKey = CompactPlayerWindow.visibleWindow?.isKeyWindow == true
                        completeMiniPlayerSwitch()
                    }
                }
                .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { note in
                    guard let window = note.object as? NSWindow,
                          window === CompactPlayerWindow.visibleWindow else { return }
                    miniPlayerIsKey = true
                    completeMiniPlayerSwitch()
                }
                .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { note in
                    guard let window = note.object as? NSWindow,
                          window === CompactPlayerWindow.nativeWindow else { return }
                    miniPlayerIsKey = false
                }
                .onDisappear {
                    pendingMiniPlayerSwitch = false
                    miniPlayerVisible = false
                    miniPlayerIsKey = false
                    if mainWindowHiddenForMiniPlayer {
                        mainWindowHiddenForMiniPlayer = false
                        if let mainWindow, !mainWindow.isVisible {
                            mainWindow.makeKeyAndOrderFront(nil)
                        }
                    }
                }
                .task { await restorePlayback() }
        }
        .windowStyle(.hiddenTitleBar)
        .windowBackgroundDragBehavior(.disabled)
        .defaultSize(width: 320, height: 154)
        .defaultLaunchBehavior(.suppressed)
        .restorationBehavior(.disabled)
    }

    private var mainWindow: NSWindow? {
        MainWindowChrome.nativeWindow
    }

    private var canOpenImmersivePlayback: Bool {
        library.client != nil && playback.current != nil
    }

    private func openPlayback(_ presentation: PlaybackPresentation) {
        guard canOpenImmersivePlayback else { return }
        pendingMiniPlayerSwitch = false
        playbackPresentation = presentation
        openWindow(id: "main")
        if miniPlayerVisible { dismissWindow(id: "mini-player") }
    }

    private func switchPlayerWindow() {
        if switchesBackToMainWindow {
            pendingMiniPlayerSwitch = false
            if !mainWindowHiddenForMiniPlayer { openWindow(id: "main") }
            dismissWindow(id: "mini-player")
        } else if let mainWindow, mainWindow.isVisible {
            pendingMiniPlayerSwitch = true
            openWindow(id: "mini-player")
            completeMiniPlayerSwitch()
        } else {
            openWindow(id: "mini-player")
        }
    }

    private var switchesBackToMainWindow: Bool {
        mainWindowHiddenForMiniPlayer || miniPlayerIsKey || (miniPlayerVisible && mainWindow?.isVisible != true)
    }

    private func completeMiniPlayerSwitch() {
        guard pendingMiniPlayerSwitch,
              CompactPlayerWindow.visibleWindow?.isKeyWindow == true,
              let mainWindow, mainWindow.isVisible else { return }
        pendingMiniPlayerSwitch = false
        mainWindowHiddenForMiniPlayer = true
        mainWindow.orderOut(nil)
    }

    private func restorePlayback() async {
        library.connectPlayback(playback)
        await library.restore()
        if let client = library.client { playback.restoreQueue(using: client) }
    }
}


private struct ImmersiveWindowCommand: View {
    let canOpen: Bool
    let open: () -> Void
    @FocusedValue(\.playbackPanelActions) private var panels

    var body: some View {
        Button(panels?.immersiveVisible == true ? "退出播放中" : "播放中",
               action: panels?.toggleImmersive ?? open)
            .keyboardShortcut("f", modifiers: [.command, .shift])
            .disabled(!canOpen)
    }
}

private struct LibraryBackCommand: View {
    @FocusedValue(\.libraryBackAction) private var back
    @FocusedValue(\.playbackPanelActions) private var panels

    var body: some View {
        let action = panels?.immersiveVisible == true ? panels?.toggleImmersive : back
        Button("返回") { action?() }
            .keyboardShortcut("[", modifiers: .command)
            .disabled(action == nil)
    }
}

private struct PlaybackPanelMenu: Commands {
    let library: Library
    @FocusedValue(\.playbackPanelActions) private var panels
    @FocusedValue(\.trackViewOptions) private var trackOptions
    @FocusedValue(\.librarySortMenu) private var sortMenu
    @FocusedValue(\.canRefreshHome) private var canRefreshHome
    @FocusedValue(\.libraryFindAction) private var findAction
    @FocusedValue(\.librarySearchAction) private var searchAction
    @FocusedValue(\.trackStatusBarAvailable) private var trackStatusBarAvailable
    @AppStorage("showsTrackStatusBar") private var showsTrackStatusBar = false

    var body: some Commands {
        CommandGroup(after: .toolbar) {
            Picker("音乐范围", selection: Binding(
                get: { library.downloadedMusicOnly },
                set: { library.selectMusicScope(downloadedOnly: $0) }
            )) {
                Text("所有音乐").tag(false)
                Text("仅已下载的音乐").tag(true)
            }
            .pickerStyle(.inline)
            .disabled(library.client == nil)
            Divider()
            if let sortMenu, panels?.immersiveVisible != true {
                Menu("排序方式") {
                    Picker("排序依据", selection: sortMenu.primary) {
                        if sortMenu.offersDefaultOrder { Text("默认顺序").tag("") }
                        ForEach(sortMenu.fields, id: \.self) { Text($0).tag($0) }
                    }
                    .pickerStyle(.inline)
                    if let secondary = sortMenu.secondary {
                        Divider()
                        Picker("次要排序依据", selection: secondary) {
                            ForEach(sortMenu.fields, id: \.self) {
                                Text($0).tag($0).disabled($0 == sortMenu.primary.wrappedValue)
                            }
                        }
                        .pickerStyle(.inline)
                    }
                    Divider()
                    Picker("排序方向", selection: sortMenu.ascending) {
                        Text("升序").tag(true)
                        Text("降序").tag(false)
                    }
                    .pickerStyle(.inline)
                    .disabled(sortMenu.primary.wrappedValue.isEmpty)
                }
            }
            Button("查看显示选项") { trackOptions?.wrappedValue.toggle() }
                .keyboardShortcut("j", modifiers: .command)
                .disabled(trackOptions == nil || panels?.immersiveVisible == true)
            Button(panels?.immersiveVisible == true ? "查找" : findAction?.title ?? "查找") { findAction?.perform() }
                .keyboardShortcut("f", modifiers: [.command, .option])
                .disabled(findAction == nil || panels?.immersiveVisible == true)
            Button("搜索") { searchAction?() }
                .keyboardShortcut("f", modifiers: .command)
                .disabled(searchAction == nil || panels?.immersiveVisible == true)
            Button("刷新音乐库") {
                Task { await library.fetch(reset: true) }
            }
            .keyboardShortcut("r", modifiers: .command)
            .disabled(canRefreshHome != true || library.busy || panels?.immersiveVisible == true)
            Button(showsTrackStatusBar ? "隐藏状态栏" : "显示状态栏") { showsTrackStatusBar.toggle() }
                .keyboardShortcut("/", modifiers: .command)
                .disabled(trackStatusBarAvailable != true || panels?.immersiveVisible == true)
            Divider()

            Button(panels?.visible == .queue ? "隐藏待播清单" : "显示待播清单") {
                panels?.toggle(.queue)
            }
            .keyboardShortcut("u", modifiers: [.command, .option])
            .disabled(panels?.canShowQueue != true)

            Button(panels?.visible == .lyrics ? "隐藏歌词" : "显示歌词") {
                panels?.toggle(.lyrics)
            }
            .keyboardShortcut("u", modifiers: [.command, .control])
            .disabled(panels?.canShowLyrics != true)
        }
    }
}


private struct SongInfoMenu: Commands {
    @FocusedValue(\.playbackPanelActions) private var panels
    @FocusedValue(\.showSongInfo) private var showSongInfo
    @FocusedValue(\.queueSongInfo) private var queueSongInfo
    @FocusedValue(\.songLibrarySelection) private var songLocation
    @FocusedValue(\.removePlaylistTracks) private var removePlaylistTracks
    @FocusedValue(\.addPlaylistTracks) private var addPlaylistTracks
    @FocusedValue(\.playlistDestinations) private var playlistDestinations
    @FocusedValue(\.trackSelectionActions) private var trackSelectionActions

    var body: some Commands {
        CommandMenu("歌曲") {
            if let playlistDestinations, panels?.immersiveVisible != true {
                playlistDestinations
            } else {
                Button(addPlaylistTracks == nil ? "添加到播放列表" : "添加到播放列表…") { addPlaylistTracks?() }
                    .disabled(addPlaylistTracks == nil || panels?.immersiveVisible == true)
            }
            if let song = songLocation?.song, panels?.immersiveVisible != true {
                ShareLink(item: song.shareText) {
                    Label("分享", systemImage: "square.and.arrow.up")
                }
            } else {
                Button("分享") {}.disabled(true)
            }
            Button("插播") { trackSelectionActions?.enqueue(true) }
                .disabled(trackSelectionActions == nil || panels?.immersiveVisible == true)
            Button("添加到队列") { trackSelectionActions?.enqueue(false) }
                .disabled(trackSelectionActions == nil || panels?.immersiveVisible == true)
            Button("创建电台") { trackSelectionActions?.createStation?() }
                .disabled(trackSelectionActions?.createStation == nil || panels?.immersiveVisible == true)
            Divider()
            let infoAction = queueSongInfo ?? (panels?.immersiveVisible == true ? nil : showSongInfo)
            Button("显示简介…") { infoAction?() }
                .keyboardShortcut("i", modifiers: .command)
                .disabled(infoAction == nil)
            Divider()
            SongLibraryLinks(song: songLocation?.song, action: songLocation?.action,
                             albumTrack: songLocation?.albumTrack, playlistTrack: songLocation?.playlistTrack,
                             locationRequest: songLocation?.locationRequest)
                .disabled(panels?.immersiveVisible == true)
            Divider()
            Button("从播放列表移除") { removePlaylistTracks?() }
                .disabled(removePlaylistTracks == nil || panels?.immersiveVisible == true)
            Button("下载") { trackSelectionActions?.download?() }
                .disabled(trackSelectionActions?.download == nil || panels?.immersiveVisible == true)
        }
    }
}


private struct TrackSelectionMenu: Commands {
    @FocusedValue(\.clearTrackSelection) private var clearSelection
    @FocusedValue(\.playbackPanelActions) private var panels

    var body: some Commands {
        CommandGroup(after: .pasteboard) {
            Button("取消全选") { clearSelection?() }
                .keyboardShortcut("a", modifiers: [.command, .shift])
                .disabled(clearSelection == nil || panels?.immersiveVisible == true)
        }
    }
}

private struct PlaylistCreationMenu: Commands {
    let openStream: () -> Void
    @FocusedValue(\.playbackPanelActions) private var panels
    @FocusedValue(\.createPlaylistFromSelection) private var create
    @FocusedValue(\.createEmptyPlaylist) private var createEmpty
    @FocusedValue(\.exportPlaylist) private var exportPlaylist
    @FocusedValue(\.exportLibrary) private var exportLibrary
    @FocusedValue(\.importPlaylist) private var importPlaylist

    var body: some Commands {
        CommandGroup(after: .newItem) {
            Button("新建播放列表…") { createEmpty?() }
                .keyboardShortcut("n", modifiers: .command)
                .disabled(createEmpty == nil)
            Button("包含所选内容的播放列表…") { create?() }
                .keyboardShortcut("n", modifiers: [.command, .shift])
                .disabled(create == nil || panels?.immersiveVisible == true)
            Divider()
            Button("打开流 URL…", action: openStream)
                .keyboardShortcut("u", modifiers: .command)
            Divider()
            Menu("资料库") {
                Button("导出资料库…") { exportLibrary?() }
                    .disabled(exportLibrary == nil)
                Divider()
                Button("导入播放列表…") { importPlaylist?() }
                    .disabled(importPlaylist == nil)
                Button("导出播放列表…") { exportPlaylist?() }
                    .disabled(exportPlaylist == nil || panels?.immersiveVisible == true)
            }
        }
    }
}


private struct PlaybackTransportCommands: View {
    let playback: Playback
    @FocusedValue(\.reservesPlaybackKeys) private var reservesKeys
    @FocusedValue(\.playSelectedTracks) private var playSelectedTracks

    @FocusedValue(\.playbackPanelActions) private var panels

    var body: some View {
        let startSelection = panels?.immersiveVisible == true ? nil : playSelectedTracks
        Button(startSelection == nil && (playback.playing || playback.waiting) ? "暂停" : "播放") {
            if let startSelection { startSelection() }
            else { playback.toggle() }
        }
            .keyboardShortcut(reservesKeys == true ? nil : KeyboardShortcut(.space, modifiers: []))
            .disabled(playback.current == nil && startSelection == nil)
        Button("停止", action: playback.stop)
            .keyboardShortcut(".", modifiers: .command)
            .disabled(playback.current == nil)
        Button("下一首") { playback.next() }
            .keyboardShortcut(reservesKeys == true ? nil : KeyboardShortcut(.rightArrow, modifiers: []))
            .disabled(!playback.canAdvance)
        Button("上一首") { playback.previous() }
            .keyboardShortcut(reservesKeys == true ? nil : KeyboardShortcut(.leftArrow, modifiers: []))
            .disabled(!playback.canSetPlaybackOrder)
        Button("下一张专辑") { playback.skipAlbum(forward: true) }
            .keyboardShortcut(reservesKeys == true ? nil : KeyboardShortcut(.rightArrow, modifiers: .option))
            .disabled(playback.nextAlbumIndex == nil)
        Button("上一张专辑") { playback.skipAlbum(forward: false) }
            .keyboardShortcut(reservesKeys == true ? nil : KeyboardShortcut(.leftArrow, modifiers: .option))
            .disabled(playback.previousAlbumIndex == nil)
    }
}

private struct ReservesPlaybackKeys: FocusedValueKey {
    typealias Value = Bool
}

private struct PlaySelectedTracksKey: FocusedValueKey {
    typealias Value = () -> Void
}

private struct ClearTrackSelectionKey: FocusedValueKey {
    typealias Value = () -> Void
}

extension FocusedValues {
    var playSelectedTracks: (() -> Void)? {
        get { self[PlaySelectedTracksKey.self] }
        set { self[PlaySelectedTracksKey.self] = newValue }
    }

    var clearTrackSelection: (() -> Void)? {
        get { self[ClearTrackSelectionKey.self] }
        set { self[ClearTrackSelectionKey.self] = newValue }
    }

    fileprivate var reservesPlaybackKeys: Bool? {
        get { self[ReservesPlaybackKeys.self] }
        set { self[ReservesPlaybackKeys.self] = newValue }
    }
}

extension View {
    func reservesPlaybackKeys(while editing: Bool) -> some View {
        focusedSceneValue(\.reservesPlaybackKeys, editing ? true : nil)
    }

    func reservesPlaybackKeys() -> some View {
        focusedValue(\.reservesPlaybackKeys, true)
    }
}
